# frozen_string_literal: true

module Relaton
  module Fetch
    module Pacing
      #
      # A shared, thread-safe request pacer: the whole worker pool between
      # them starts **at most one request per `gap` seconds**.
      #
      # It reserves a *slot* on a shared timeline instead of sleeping before
      # each request, so the upstream's own latency counts toward the gap
      # rather than being added on top of it, and the rate the host sees is
      # exactly `1 / gap` however many workers are running — workers exist to
      # hide latency, never to raise the rate.
      #
      # The mutex is held for the reservation and **never across the sleep**,
      # so a waiting worker cannot stop another from reserving. Idle time does
      # not bank up slots: a reservation never starts earlier than "now", so a
      # stall elsewhere in the crawl (a governor cooldown, a slow write) cannot
      # be repaid afterwards as a burst — which is exactly the burst that would
      # re-trip the limiter that caused the stall.
      #
      # A per-crawl object (it lives in the {Context}), not a process global:
      # two crawls in one process keep two timelines.
      #
      # `clock:` and `sleeper:` are injectable so the specs exercise the
      # arithmetic without wall-clock waits.
      #
      class Pacer
        # How the gap is spent.
        #
        #   :slot   (default) the gap is the minimum interval between request
        #           *starts*, shared by the pool. Peak rate 1/gap regardless
        #           of worker count.
        #   :fixed  sleep the whole gap before every request, whatever else is
        #           happening — what a plain `sleep delay` loop did, kept as a
        #           rollback knob: with one worker it reproduces that request
        #           pattern exactly (one request per gap + latency).
        DEFAULT_MODE = :slot

        # @param gap [Numeric] minimum seconds between request *starts*. Zero
        #   disables pacing (used by specs and by fixture replay).
        # @param mode [Symbol] :slot or :fixed, see DEFAULT_MODE
        # @param clock [#call, nil] returns monotonic seconds
        # @param sleeper [#call, nil] receives seconds to sleep
        def initialize(gap:, mode: DEFAULT_MODE, clock: nil, sleeper: nil)
          @clock = clock || -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) }
          @sleeper = sleeper || ->(secs) { sleep secs }
          @mutex = Mutex.new
          @gap = coerce_gap(gap)
          @mode = mode == :fixed ? :fixed : DEFAULT_MODE
          @next = nil
          @requests = 0
          @slept = 0.0
        end

        attr_reader :gap, :mode

        # @return [Integer] requests paced so far, for the run report
        def requests
          @mutex.synchronize { @requests }
        end

        # @return [Float] total seconds spent waiting, for the run report
        def slept
          @mutex.synchronize { @slept }
        end

        # @param secs [Numeric] the new minimum gap; takes effect on the next
        #   reservation. A negative value is clamped to zero.
        def gap=(secs)
          @mutex.synchronize { @gap = coerce_gap(secs) }
        end

        # Clear the timeline and the counters, so the next caller goes out
        # immediately: for specs, and for a crawl starting a fresh phase.
        def reset!
          @mutex.synchronize do
            @next = nil
            @requests = 0
            @slept = 0.0
          end
        end

        #
        # Reserve the next slot and block until it arrives.
        #
        # @return [Float] seconds actually slept (0.0 when the slot was
        #   already due, the common case once the host is slower than the gap)
        #
        def wait
          delay = @mode == :fixed ? @mutex.synchronize { @gap } : (reserve - @clock.call)
          @mutex.synchronize { @requests += 1 }
          return 0.0 unless delay.positive?

          @sleeper.call delay
          @mutex.synchronize { @slept += delay }
          delay
        end

        private

        # Claim the next instant on the shared timeline and advance it. Held
        # under the lock; the waiting happens outside.
        #
        # @return [Float] the instant this caller may start its request
        def reserve
          @mutex.synchronize do
            now = @clock.call
            # `max(now)` is what stops an idle stretch from banking up slots:
            # the timeline catches up to the present rather than paying out a
            # burst.
            @next = @next.nil? || @next < now ? now : @next
            reserved = @next
            @next += @gap
            reserved
          end
        end

        def coerce_gap(secs)
          [secs.to_f, 0.0].max
        end
      end
    end
  end
end

# frozen_string_literal: true

require "time" # Time.parse, for an HTTP-date Retry-After

module Relaton
  module Fetch
    module Pacing
      #
      # One shared, thread-safe cooldown for a whole crawl.
      #
      # The problem it solves, as first met on api.w3.org: a host behind
      # Cloudflare rate-limits bimodally — a run either never trips it or
      # trips it and stays banned for hours. Workers reacting to their own 429s
      # in isolation back off for seconds, which cannot outlast the ban, and
      # the retries themselves keep the limiter engaged. The governor gives the
      # pool one cooldown: any thread that sees a 429 opens (or extends) it,
      # every other thread observes it in `#wait`, cooldowns escalate per
      # *round* — 60s, 120s, … to a 15-minute cap — and after GIVE_UP_AFTER
      # consecutive rounds without a single success the crawl is declared
      # rate-limited and gives up, so CI fails in ~15 minutes instead of
      # grinding for hours and then discarding the corpus.
      #
      # A per-crawl object (it lives in the {Context}); the ladder, the
      # jitter, the latch and the Retry-After parsing are shared by every
      # adapter. `clock:` and `sleeper:` are injectable so the specs exercise
      # the real arithmetic without wall-clock waits.
      #
      class Governor
        # First cooldown, in seconds. Deliberately minute-scale: a ban window
        # outlasts any second-scale backoff.
        BASE_COOLDOWN = 60

        # Ceiling for a single cooldown, including a server-supplied
        # Retry-After (which must not be able to park a worker for an hour).
        MAX_COOLDOWN = 900

        # Consecutive throttle rounds with no intervening success before the
        # crawl is considered banned: ~15 min of cooldown (60+120+240+480 s;
        # the fifth round latches before its own wait).
        GIVE_UP_AFTER = 5

        # Fraction of the cooldown added as random jitter, so the workers do
        # not all resume on the same instant and immediately re-trip the
        # limiter.
        JITTER_FRACTION = 0.1

        # Which errors mean "you are being rate-limited", as opposed to "this
        # resource is broken". Getting this wrong in either direction is
        # expensive: a broken resource routed here opens a pool-wide cooldown
        # for one bad record, and a throttle routed the other way gets
        # recorded as permanent data loss.
        THROTTLE_ERRORS = [Errors::Throttled].freeze

        # Prefix for the three duration knobs, so two datasets crawling in one
        # process cannot share a cooldown ladder by accident. The suffixes are
        # fixed: _BASE, _MAX, _GIVEUP.
        ENV_PREFIX = "RELATON_FETCH"

        # Whether this error means the server is rate-limiting us. An adapter
        # whose server signals throttling some other way (a 503 on one
        # endpoint, an empty page) subclasses and overrides this.
        #
        # @param error [StandardError]
        # @return [Boolean]
        def self.throttle?(error)
          self::THROTTLE_ERRORS.any? { |klass| error.is_a? klass }
        end

        # Seconds requested by a rate-limited response's Retry-After header.
        #
        # @param value [String, Numeric, nil] delta-seconds or an HTTP-date
        # @return [Integer, nil]
        def self.retry_after(value)
          seconds_from(value)
        end

        #
        # Retry-After is either delta-seconds or an HTTP-date (RFC 9110). The
        # date form is parsed properly rather than by scanning digits, which
        # would pick up the day-of-month and back off for a wildly wrong
        # duration; a date already in the past yields 0, i.e. "no extra
        # floor". An HTTP error carries the header in `#retry_after`.
        #
        def self.seconds_from(value)
          str = value.to_s.strip
          return nil if str.empty?
          return str.to_i if str.match?(/\A\d+\z/)

          begin
            [(Time.parse(str) - Time.now).ceil, 0].max
          rescue ArgumentError
            nil
          end
        end

        # A blank or non-positive override is treated as unset.
        def self.env_int(name, default)
          value = ENV[name].to_s.strip
          return default if value.empty?

          parsed = value.to_i
          parsed.positive? ? parsed : default
        end

        attr_reader :base, :max, :give_up_after, :env_prefix

        def initialize(base: nil, max: nil, give_up_after: nil,
                       clock: nil, sleeper: nil, jitter: nil, env_prefix: nil)
          @env_prefix = env_prefix || self.class::ENV_PREFIX
          # Remembered so #reset! can re-read the env knobs for the next crawl
          # without discarding values a caller passed explicitly.
          @overrides = { base: base, max: max, give_up_after: give_up_after }
          load_limits
          @clock = clock || -> { Time.now }
          @sleeper = sleeper || ->(secs) { sleep secs }
          @jitter = jitter || ->(secs) { Kernel.rand * secs * self.class::JITTER_FRACTION }
          @mutex = Mutex.new
          @cooldown_until = nil
          @penalty = nil
          @rounds = 0
          @events = 0
          @abandoned = false
          @abandoned_rounds = nil
        end

        #
        # Block until the shared cooldown expires. Called before every request.
        #
        # The mutex is never held across the sleep — the deadline is read
        # under the lock and the sleeping happens outside it, so a cooling-down
        # worker cannot block another thread from recording its own throttle.
        #
        # @return [Numeric] seconds actually slept (0.0 when there was nothing
        #   to wait for, including once the crawl has given up)
        #
        def wait
          slept = 0.0
          waited_for = nil
          loop do
            # Once we have given up there is nothing left to wait for, and
            # stalling here would delay the shutdown by up to a full cooldown.
            deadline, remaining = @mutex.synchronize do
              gave_up? ? [nil, 0.0] : [@cooldown_until, cooldown_remaining]
            end
            break unless remaining.positive?
            # Re-check after sleeping so a cooldown *extended* mid-round (a
            # later Retry-After asking for longer) also holds back the workers
            # already sleeping — they would otherwise wake on the stale
            # deadline and re-trip the limiter.
            break if waited_for && deadline && deadline <= waited_for

            waited_for = deadline
            delay = remaining + @jitter.call(remaining)
            @sleeper.call(delay)
            slept += delay
          end
          slept
        end

        #
        # Record a throttle and open/extend the shared cooldown.
        #
        # @param retry_after [Numeric, nil] seconds the server asked for
        # @return [Boolean] true when the crawl should give up
        #
        def throttled!(retry_after: nil)
          @mutex.synchronize do
            now = @clock.call
            @events += 1
            if @cooldown_until.nil? || now >= @cooldown_until
              open_round(now, retry_after)
            elsif retry_after
              # Mid-round, the server may still ask for longer than we planned.
              extend_round(now + capped(retry_after))
            end
            # Giving up latches. Otherwise a straggler worker succeeding after
            # the producer already stopped would clear @rounds and let the
            # crawl save the truncated corpus it just decided to abandon.
            #
            # @rounds is snapshotted at the same moment, because #succeeded!
            # resets it: read afterwards it names whatever has re-accumulated
            # since, not the threshold that was crossed.
            unless @abandoned
              @abandoned = @rounds >= @give_up_after
              @abandoned_rounds = @rounds if @abandoned
            end
            @abandoned
          end
        end

        #
        # Record a successful request: the limiter has released us.
        #
        def succeeded!
          @mutex.synchronize do
            @rounds = 0
            @cooldown_until = nil
            # Decay rather than reset, so a limiter that keeps flapping still
            # climbs the ladder instead of restarting at `base` every time.
            @penalty = @penalty && @penalty > @base ? [@penalty / 2.0, @base].max : nil
          end
        end

        # @return [Boolean] give_up_after consecutive rounds passed with no
        #   success — the crawl must stop
        def exhausted?
          @mutex.synchronize { gave_up? }
        end

        # Clear all state for a fresh crawl. Resets in place rather than
        # handing back a new object, so callers (and specs) holding this
        # instance keep observing the live governor.
        def reset!
          @mutex.synchronize do
            load_limits
            @cooldown_until = nil
            @penalty = nil
            @rounds = 0
            @events = 0
            @abandoned = false
            @abandoned_rounds = nil
          end
        end

        # @return [Integer] consecutive throttle rounds since the last success
        def throttle_rounds
          @mutex.synchronize { @rounds }
        end

        # The consecutive-round count as it stood when the give-up latched, for
        # the abort message. Distinct from #throttle_rounds, which stays live
        # because #succeeded! resets it.
        #
        # @return [Integer, nil] nil while the crawl is still running
        def give_up_rounds
          @mutex.synchronize { @abandoned_rounds }
        end

        # @return [Integer] every throttle observed, for the run report
        def throttle_count
          @mutex.synchronize { @events }
        end

        private

        # "<PREFIX>_THROTTLE_<SUFFIX>", the one thing ENV_PREFIX exists for.
        def env_name(suffix)
          "#{@env_prefix}_THROTTLE_#{suffix}"
        end

        # Read the duration knobs, letting explicit constructor args win over
        # the environment. Re-read on #reset! so the env vars behave like the
        # fleet's other knobs.
        def load_limits
          @base = @overrides[:base] || self.class.env_int(env_name("BASE"), self.class::BASE_COOLDOWN)
          @max = @overrides[:max] || self.class.env_int(env_name("MAX"), self.class::MAX_COOLDOWN)
          @give_up_after = @overrides[:give_up_after] ||
                            self.class.env_int(env_name("GIVEUP"), self.class::GIVE_UP_AFTER)
        end

        # Start a new escalation step. Retry-After raises the floor but never
        # lowers our own ladder — the server's hint is a minimum, not a
        # discount.
        def open_round(now, retry_after)
          @rounds += 1
          ladder = @penalty ? [@penalty * 2, @max].min : @base
          hint = retry_after ? capped(retry_after) : 0
          @penalty = [ladder, hint].max
          @cooldown_until = now + @penalty
        end

        def extend_round(deadline)
          @cooldown_until = deadline if deadline > @cooldown_until
        end

        def cooldown_remaining
          return 0.0 unless @cooldown_until

          [@cooldown_until - @clock.call, 0.0].max
        end

        def capped(seconds)
          [seconds, @max].min
        end

        # Callers must already hold the mutex. Latched by #throttled! — never
        # recomputed from @rounds, which #succeeded! resets.
        def gave_up?
          @abandoned
        end
      end
    end
  end
end

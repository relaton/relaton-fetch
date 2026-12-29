# frozen_string_literal: true

module Relaton
  module Fetch
    module Workers
      #
      # A streaming map over N threads.
      #
      #   pool.map(records) { |record| fetch_it(record) }.each do |result|
      #     write_it(result)
      #   end
      #
      # The block runs on a worker (the network leg); the caller's `each` runs
      # on the calling thread — validation and the store writes, which are
      # therefore serialized and need no lock. Results are yielded **as they
      # arrive**, and both queues are bounded, so a crawl of 200k records never
      # holds 200k built items in memory: one item is in flight per worker, plus
      # the queue depth.
      #
      # The consumer is expected to drain the enumerator: the pipeline applies
      # `--limit` to the record list before the map, never to the results, so
      # nothing is abandoned mid-flight.
      #
      # Exceptions: an error the block raises is the caller's business — the
      # pipeline rescues it per record and counts the failure. An error that
      # escapes the block, or that breaks the enumeration itself, stops the
      # pool: workers drain the queue without calling the block again (so the
      # producer cannot deadlock on a full queue) and the first error is
      # re-raised on the consumer thread, because a broken crawl must never
      # look like a short one.
      #
      class Pool
        # Items buffered ahead of the workers, per worker. Bounded so a fast
        # producer cannot outrun the network by the whole corpus.
        QUEUE_DEPTH_PER_WORKER = 4

        # @param size [Integer] worker count; values below 1 are clamped to 1
        def initialize(size)
          @size = [Integer(size), 1].max
          @stop = false
          @mutex = Mutex.new
        end

        # @return [Integer] the worker count
        attr_reader :size

        #
        # Map `items` over the pool and stream the results.
        #
        # @param items [Enumerable]
        # @yieldparam item the element to work on (on a worker thread)
        # @return [Enumerator] the block's answers, in arrival order
        #
        def map(items, &block)
          return enum_for(:map, items) unless block

          Enumerator.new { |out| run(items, block, out) }
        end

        private

        def run(items, block, out)
          queue = SizedQueue.new(@size * QUEUE_DEPTH_PER_WORKER)
          results = Queue.new
          producer = Thread.new { produce(items, queue, results) }
          workers = Array.new(@size) { Thread.new { consume(queue, results, block) } }

          failure = begin
            drain(results, out)
          rescue Exception # rubocop:disable Lint/RescueException
            # The consumer raised (`out << value`): stop the workers from
            # calling the block again and let them drain the queue, so the
            # producer's pending push completes and the threads join. Left
            # alone, the producer stays blocked on the full SizedQueue and
            # the process hangs in thread termination at exit
            # (relaton-fetch#45).
            stop!
            producer.join
            workers.each(&:join)
            raise
          end
          producer.join
          workers.each(&:join)
          raise failure if failure
        end

        # One :done per worker, so this loop ends exactly when the last worker
        # is finished — no sentinel counting on the caller's side.
        def drain(results, out)
          failure = nil
          done = 0
          loop do
            type, value = results.pop
            case type
            when :result then out << value
            when :error then failure ||= value
            when :done
              done += 1
              break if done >= @size
            end
          end
          failure
        end

        def produce(items, queue, results)
          items.each do |item|
            break if stopped?
            queue << [:item, item]
          end
        rescue StandardError => e
          results << [:error, e]
        ensure
          @size.times { queue << [:done, nil] }
        end

        def consume(queue, results, block)
          while (message = queue.pop)
            type, value = message
            if type == :done
              results << [:done, nil]
              break
            elsif stopped?
              # Drain: the block is not called again, but the queue keeps
              # moving so a stopped pool's producer can finish.
              next
            end

            begin
              results << [:result, block.call(value)]
            rescue StandardError => e
              stop!
              results << [:error, e]
            end
          end
        end

        def stop!
          @mutex.synchronize { @stop = true }
        end

        def stopped?
          @mutex.synchronize { @stop }
        end
      end
    end
  end
end

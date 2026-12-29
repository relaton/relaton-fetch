# frozen_string_literal: true

require "json"
require "time"

module Relaton
  module Fetch
    #
    # One crawl's scoreboard: counts, timings, upstream errors by kind, and the
    # lists an operator needs to act on (which records failed, which ids could
    # not be indexed, which files were pruned).
    #
    # It exists so the pipeline can honour its central promise — *one bad
    # record never stops a crawl* — without losing the record. Nothing raises
    # out of a fetch; everything is counted here, and the run's outcome is
    # readable from {#snapshot}.
    #
    # Thread-safe: workers count from their own threads, and every mutation is
    # behind one mutex. One instance per crawl (it lives in the {Context}); the
    # gem keeps no counters at module level.
    #
    # The run writes two things: `crawl-report.json` in the output repository
    # ({#write_report}) and, on a GitHub Actions runner, `::warning` /
    # `::error` annotation lines so a failed record shows up on the run
    # summary rather than only in a log.
    #
    class Telemetry
      # Every counter the report carries. A counter that stays at zero is
      # still reported: an absent key and a zero mean different things to
      # whoever reads a crawl's report at 3 a.m.
      COUNTERS = %i[
        records_seen records_enumerated records_skipped records_fetched
        records_unchanged records_written records_failed records_unindexed
        records_pruned prune_refused collisions
        sources_fetched files_written
      ].freeze

      # The lists the report carries, and the counter each one explains.
      LISTS = {
        failed: :records_failed,
        unindexed: :records_unindexed,
        pruned: :records_pruned,
        collisions: :collisions,
      }.freeze

      # A report is read by a human in a browser tab; a corpus-wide failure
      # (every record unindexed) would otherwise dump 200k lines into it.
      LIST_MAX = 500

      # @return [String] the report's file name in the output repository
      REPORT_FILE = "crawl-report.json"
      # @return [Integer] the report schema version
      REPORT_VERSION = 1

      # @param logger [Logger, nil] the crawl's structured log
      # @param io [IO] where GitHub annotation lines are written
      # @param annotations [Boolean] emit `::warning` / `::error` lines
      # @param clock [#call] returns monotonic seconds
      def initialize(logger: nil, io: $stdout, annotations: ENV.key?("GITHUB_ACTIONS"),
                     clock: nil, masker: nil)
        @logger = logger
        @io = io
        @annotations = annotations
        @clock = clock || -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) }
        @mutex = Mutex.new
        @counts = COUNTERS.each_with_object({}) { |name, h| h[name] = 0 }
        @lists = LISTS.keys.each_with_object({}) { |name, h| h[name] = [] }
        @truncated = {}
        @errors = Hash.new(0)
        @timings = {}
        @started_at = nil
        @finished_at = nil
        @masker = masker
      end

      #
      # Set what replaces a declared secret in everything this telemetry writes.
      # The {Context} installs its own {Context#mask} here, so no line a crawl
      # emits — log, annotation, report entry — can carry a token.
      #
      # @param callable [#call, nil]
      # @return [self]
      #
      def masker=(callable)
        @masker = callable
        self
      end

      # @return [Telemetry] self, so a caller can chain
      def start!
        @mutex.synchronize { @started_at = Time.now }
        self
      end

      def finish!
        @mutex.synchronize { @finished_at ||= Time.now }
      end

      # @param name [Symbol] one of COUNTERS
      # @param by [Integer]
      def increment(name, by = 1)
        @mutex.synchronize { @counts[name] += by }
      end

      # @param name [Symbol] one of COUNTERS
      # @return [Integer]
      def count(name)
        @mutex.synchronize { @counts[name] }
      end

      # @return [Boolean] whether more than half of what the crawl saw — its
      #   records, or a passthrough crawl's sources — failed
      def mostly_failed?
        @mutex.synchronize { @counts[:records_failed] * 2 > @counts[:records_seen] }
      end

      #
      # Add an entry to one of the report's lists (a failed record, an
      # unparseable id, a pruned file) and count it.
      #
      # @param list [Symbol] one of LISTS
      # @param entry [Hash{String => Object}]
      #
      def record(list, entry)
        @mutex.synchronize do
          @counts[LISTS.fetch(list)] += 1
          if @lists[list].length < LIST_MAX
            @lists[list] << entry
          else
            @truncated[list] = true
          end
        end
      end

      # @param list [Symbol]
      # @return [Array<Hash>] the entries kept (see LIST_MAX)
      def list(list)
        @mutex.synchronize { @lists[list].dup }
      end

      #
      # Count an upstream error by kind, so a report can say "1,412 records
      # were lost to throttling" rather than "1,412 records failed".
      #
      # @param error [Exception, Symbol] the error (its class name is the kind)
      #
      def upstream_error(error)
        kind = error.is_a?(Exception) ? error.class.name.split("::").last : error.to_s
        @mutex.synchronize { @errors[kind] += 1 }
      end

      # @return [Hash{String => Integer}] errors per kind
      def upstream_errors
        @mutex.synchronize { @errors.dup }
      end

      #
      # Time a block.
      #
      # @param label [Symbol]
      # @return [Object] the block's value
      #
      def time(label)
        started = @clock.call
        yield
      ensure
        elapsed = @clock.call - started
        @mutex.synchronize { @timings[label] = (@timings[label] || 0.0) + elapsed }
      end

      #
      # A warning: logged, and on a runner also emitted as a `::warning`
      # annotation so it surfaces in the run summary.
      #
      # @param message [String]
      #
      def warn(message)
        message = mask(message)
        @logger&.warn(message)
        annotate("warning", message)
      end

      #
      # @param message [String]
      def info(message)
        @logger&.info(message)
      end

      #
      # An error: logged, and on a runner also emitted as a `::error`
      # annotation. The crawl continues — this records, it does not raise.
      #
      # @param message [String]
      #
      def error(message)
        message = mask(message)
        @logger&.error(message)
        annotate("error", message)
      end

      #
      # The run's numbers, timings and lists as a plain Hash — what
      # {#write_report} serializes and what the specs assert on.
      #
      # @return [Hash]
      #
      def snapshot
        @mutex.synchronize do
          {
            "counts" => @counts.transform_keys(&:to_s),
            "timings" => @timings.transform_keys(&:to_s).transform_values { |secs| secs.round(3) },
            "upstream_errors" => @errors.dup,
            "lists" => @lists.transform_keys(&:to_s).transform_values(&:dup),
            "lists_truncated" => @truncated.keys.map(&:to_s),
            "started_at" => @started_at&.iso8601,
            "finished_at" => @finished_at&.iso8601,
            "duration_seconds" => @started_at && @finished_at ? (@finished_at - @started_at).round(3) : nil,
          }
        end
      end

      #
      # Write `crawl-report.json` into the output repository: the snapshot
      # plus what identifies the run (dataset, repository, run id, revision,
      # the options it ran with, the HTTP and pacing counters).
      #
      # @param ctx [Context]
      # @return [String] the path written
      #
      def write_report(ctx)
        finish!
        path = File.join(ctx.output_dir, REPORT_FILE)
        body = snapshot.merge(
          "version" => REPORT_VERSION,
          "dataset" => ctx.adapter.dataset,
          "repository" => ctx.repository,
          "run_id" => ctx.run_id,
          "source_revision" => ctx.source_revision,
          "options" => ctx.options.snapshot,
          "http" => {
            "requests" => ctx.http.requests,
            "retries" => ctx.http.retried,
            "throttled" => ctx.http.throttled,
          },
          "pacing" => {
            "gap" => ctx.pacer.gap,
            "requests" => ctx.pacer.requests,
            "slept" => ctx.pacer.slept.round(3),
            "throttle_rounds" => ctx.governor.throttle_rounds,
            "throttled" => ctx.governor.throttle_count,
            "gave_up" => ctx.governor.exhausted?,
          },
        )
        ctx.store.write_file(path, JSON.pretty_generate(body) + "\n")
        path
      end

      private

      def mask(message)
        @masker ? @masker.call(message) : message
      end

      def annotate(level, message)
        return unless @annotations

        @io.puts "::#{level} title=relaton-fetch::#{escape(message)}"
      end

      # A workflow command's message ends at the newline, so newlines are
      # escaped and the command's own delimiter cannot appear in it.
      def escape(message)
        message.to_s.gsub("%", "%25").gsub("\r", "%0D").gsub("\n", "%0A")
      end
    end
  end
end

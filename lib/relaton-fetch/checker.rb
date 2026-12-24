# frozen_string_literal: true

module Relaton
  module Fetch
    #
    # The round-trip validator a data repository runs beside its crawl
    # (`relaton-fetch check <DATASET>`): parse every record under `data/`
    # with the dataset's own flavor model, re-serialize it, and compare.
    #
    # It is the check that catches the failure nothing else does — a record
    # that was written by a crawl and can never be read back. The data repos
    # each carried a `check_data.rb` for this; the shape is the same here, with
    # the "which model" answer coming from the adapter instead of a hard-coded
    # `Relaton::<Flavor>::Item`.
    #
    # One record that fails is one reported failure; the run continues and
    # exits non-zero at the end, so one bad file cannot hide the rest.
    #
    class Checker
      # A record that failed the round-trip: which file, which field, what was
      # expected and what came back.
      Failure = Struct.new(:file, :field, :expected, :actual, :message,
                           keyword_init: true) do
        # @return [Hash] the entry a report prints
        def entry
          {
            "file" => file,
            "field" => field.to_s,
            "message" => message,
            "expected" => expected,
            "actual" => actual,
          }
        end
      end

      # @return [Array<Failure>]
      attr_reader :failures

      # @return [Integer] how many records were checked
      attr_reader :checked

      # @param adapter [Adapter]
      # @param ctx [Context]
      # @param glob [String, nil] which records to check; defaults to every
      #   `data/*.{yaml,yml}`
      def initialize(adapter, ctx, glob: nil)
        @adapter = adapter
        @ctx = ctx
        @glob = glob || File.join(ctx.store.dir, "*.{yaml,yml}")
        @failures = []
        @checked = 0
      end

      #
      # Check every record.
      #
      # @return [self]
      #
      def run
        Dir[@glob].sort.each { |path| check_file(path) }
        report
        self
      end

      # @return [Boolean] whether every record round-tripped
      def ok?
        failures.empty?
      end

      # @return [Integer] 0 when clean, 1 otherwise — the process exit code
      def exit_code
        ok? ? 0 : 1
      end

      # @return [Hash] the run's numbers, for the caller's report
      def snapshot
        {
          "checked" => checked,
          "failures" => failures.length,
          "files" => failures.map(&:entry),
        }
      end

      private

      def check_file(path)
        @checked += 1
        source = File.read(path, encoding: "UTF-8")
        item = adapter.class.resolved_item_class.from_yaml(source)

        unless item.docidentifier.find(&:primary)
          return fail_with(path, :docidentifier, "no primary docidentifier")
        end

        round_tripped = item.to_yaml
        return if round_tripped == source

        fail_with(path, field_of(source, round_tripped), "round-trip mismatch",
                  expected: source, actual: round_tripped)
      rescue StandardError => e
        fail_with(path, nil, "#{e.class.name.split('::').last}: #{e.message}")
      end

      def fail_with(path, field, message, expected: nil, actual: nil)
        @failures << Failure.new(
          file: path.delete_prefix("#{ctx.output_dir}/"), field: field,
          message: message, expected: expected, actual: actual,
        )
        ctx.telemetry.record(:failed, @failures.last.entry)
      end

      # The YAML key of the first line where the source and the
      # re-serialization differ — the field a mismatch is reported under.
      def field_of(before, after)
        before.lines.zip(after.lines).each do |a, b|
          next if a == b

          return a[/^\s*([\w-]+):/, 1]&.to_sym || :item
        end
        :item
      end

      def report
        if ok?
          ctx.logger.info("OK: all #{checked} data files round-trip cleanly.")
        else
          failures.each do |failure|
            ctx.telemetry.warn("#{failure.file}: #{failure.field} #{failure.message}")
            if failure.expected
              ctx.logger.info(diff_of(failure.expected, failure.actual))
            end
          end
        end
      end

      def diff_of(expected, actual)
        require "diff/lcs" unless defined?(::Diff)
        lines = ::Diff::LCS.sdiff(expected.split("\n"), actual.split("\n"))
        lines.reject { |change| change.action == "=" }.map do |change|
          case change.action
          when "-" then "  - #{change.old_element}"
          when "+" then "  + #{change.new_element}"
          when "!" then "  - #{change.old_element}\n  + #{change.new_element}"
          end
        end.join("\n")
      rescue LoadError
        "  (install diff-lcs for a line diff)"
      end

      # @return [Adapter]
      attr_reader :adapter

      # @return [Context]
      attr_reader :ctx
    end
  end
end

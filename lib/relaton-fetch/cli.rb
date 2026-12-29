# frozen_string_literal: true

require "thor"

module Relaton
  module Fetch
    #
    # The command line: `bin/relaton-fetch`.
    #
    #   relaton-fetch list                      # what can I crawl?
    #   relaton-fetch cen --limit 50            # crawl it (the default command)
    #   relaton-fetch index cen --output ../relaton-data-cen
    #   relaton-fetch check cen
    #   relaton-fetch version
    #
    # Every dataset takes the same uniform flags, and an adapter's own flags
    # (its `extra_options`) are declared onto the crawl command for that
    # dataset only — so `relaton-fetch cen --help` lists the uniform flags plus
    # CEN's own, and `relaton-fetch list` stays the single place that says what
    # exists. Adding a dataset adds no command and no flag by hand.
    #
    # Unknown dataset: the command fails with the dataset list and a non-zero
    # exit, so a typo in a workflow's `fetch-command` cannot look like a crawl
    # that found nothing.
    #
    class CLI < Thor
      # The commands that may be named on the command line. Anything else in
      # the first position is a dataset, and `crawl` is implied.
      COMMANDS = %w[crawl list index check version help].freeze

      # Thor's help aliases.
      HELP_FLAGS = %w[--help -h -?].freeze

      # The uniform crawl flags: every dataset takes them, with these
      # defaults, in this order in `--help`.
      UNIFORM_FLAGS = {
        output: { type: :string, default: ".", desc: "the output repository root; records are written to DIR/data (default: the current directory)" },
        limit: { type: :numeric, desc: "crawl at most N records — a partial crawl prunes nothing" },
        resume: { type: :boolean, desc: "skip records already fetched today (restart an interrupted crawl)" },
        skip_existing: { type: :boolean, desc: "skip any record whose data file exists" },
        force: { type: :boolean, desc: "rewrite records already on disk, and let the prune guard delete" },
        prune: { type: :boolean, desc: "delete records a complete crawl did not see (default: the adapter's own prune policy; --no-prune never deletes)" },
        workers: { type: :numeric, default: 4, desc: "concurrent fetch workers" },
        delay: { type: :numeric, desc: "minimum seconds between request starts, shared by every worker (default: the adapter's own, else 0.5)" },
        rows_file: { type: :string, desc: "cache the enumerated rows at PATH, or read them back" },
        since: { type: :string, desc: "crawl only records updated on or after DATE (YYYY-MM-DD)" },
        index_name: { type: :string, desc: "publish the index under this base name (default: the adapter's)" },
        index: { type: :boolean, default: true, desc: "build the index after the crawl (--no-index writes records only)" },
        dry_run: { type: :boolean, desc: "write nothing; report what the crawl would do" },
      }.freeze

      class << self
        #
        # `relaton-fetch cen --limit 5` means `relaton-fetch crawl cen
        # --limit 5`: a dataset named in the first position implies the crawl
        # command, which is what a data repository's workflow spells
        # (`bundle exec relaton-fetch cen`).
        #
        # It also declares the named dataset's own flags before dispatch, so
        # `--help` lists them.
        #
        def start(argv = ARGV)
          argv = argv.dup
          unless argv.empty? || COMMANDS.include?(argv.first) || argv.first.to_s.start_with?("-")
            argv.unshift("crawl")
          end
          declare_extra_options(argv)
          # Thor maps --help only in the FIRST position; anywhere else it is an
          # unknown option of the command and the command would run. Route it to
          # `help <command>` instead, so `relaton-fetch crawl cen --help` and
          # `relaton-fetch cen --help` both print the dataset's options.
          if argv.any? { |arg| HELP_FLAGS.include?(arg) } && COMMANDS.include?(argv.first) &&
             argv.first != "help"
            return super(["help", argv.first])
          end

          super(argv)
        end

        # A CLI failure is a non-zero exit: a crawl that cannot start must not
        # look like a green workflow run.
        def exit_on_failure?
          true
        end

        private

        # The adapter's `extra_options` become crawl-command options for that
        # dataset. Declared per invocation (the option set depends on the
        # dataset on the command line), which is the only class-level
        # mutation in the gem and belongs to this one-shot process.
        def declare_extra_options(argv)
          return unless argv.first == "crawl"

          adapter = Relaton::Fetch::Registry[argv[1].to_s]
          return unless adapter

          adapter.settings[:extra_options].each do |name, spec|
            # `for: :crawl` is Thor's own way to add an option to an existing
            # command: the command object is built by `desc`, so a bare
            # `method_option` would only reach the class's option hash.
            method_option name.to_s, **option_spec(spec), for: :crawl
          end
          all_commands["crawl"].long_description = long_description(adapter)
        end

        # `crawl --help` names the dataset's positional arguments and its own
        # flags beside the uniform ones.
        def long_description(adapter)
          lines = ["Crawl the #{adapter.settings[:display] || adapter.settings[:dataset]} dataset " \
                   "(#{adapter.settings[:source_url]}).", ""]
          unless adapter.settings[:positionals].empty?
            lines << "Positional arguments (in this order):"
            adapter.settings[:positionals].each do |entry|
              secret = entry[:secret] ? " [secret]" : ""
              required = entry[:required] ? " (required)" : ""
              shape = entry[:match] ? " (matching #{entry[:match].source})" : ""
              lines << "  #{entry[:name]}#{secret}#{required}#{shape}  #{entry[:desc]}"
            end
            lines << ""
          end
          extra = adapter.settings[:extra_options]
          unless extra.empty?
            lines << "Dataset options:"
            extra.each { |name, spec| lines << "  --#{name}  #{spec.is_a?(Hash) ? spec[:desc] : spec}" }
            lines << ""
          end
          lines.join("\n")
        end

        def option_spec(spec)
          return { type: :string, desc: spec.to_s } unless spec.is_a?(Hash)

          { type: spec[:type] || :string, desc: spec[:desc].to_s, default: spec[:default] }
        end
      end

      desc "list [--all]", "List the datasets this gem can populate"
      method_option :all, type: :boolean, desc: "include spec-only adapters"
      def list
        adapters = Relaton::Fetch::Registry.adapters(include_spec_only: options[:all])
        print_table([%w[DATASET DISPLAY SOURCE INDEX PRUNE]] + adapters.map do |slug, klass|
          settings = klass.settings
          [dataset_column(slug, klass), settings[:display].to_s, settings[:source_url].to_s,
           settings[:index_name].to_s, settings[:prune].to_s]
        end)
      end

      desc "crawl DATASET [POSITIONAL_ARGUMENTS] [FLAGS]", "Crawl DATASET into the output repository"
      UNIFORM_FLAGS.each { |name, spec| method_option name, **spec }
      #
      # The trailing arguments are the adapter's declared positionals, in the
      # order it declares them (ieee and bipm take a PAT, iso a source name then
      # a token, iec a mode then two secrets). The shared crawler workflow passes
      # `secrets.args` as ONE string, so a word may carry several of them; each
      # argument is therefore split on whitespace before it is mapped.
      #
      def crawl(dataset, *argv)
        klass = resolve(dataset)
        adapter = klass.new
        ctx = Context.build(adapter, context_options(klass, argv))
        refuse_missing_positionals(ctx)
        telemetry = adapter.run(ctx)
        say(report_line(ctx, telemetry))
        raise Thor::Error, "the crawl was rate-limited and gave up" if ctx.throttled_out?
        raise Thor::Error, failure_line(ctx, telemetry) if telemetry.mostly_failed?
      end

      desc "index DATASET [--output DIR]", "Rebuild DATASET's index over data/, without crawling"
      method_option :output, type: :string, default: ".", desc: "the output repository root"
      method_option :index_name, type: :string, desc: "the index base name (default: the adapter's)"
      method_option :prune, type: :boolean, default: false, hide: true
      def index(dataset)
        klass = resolve(dataset)
        adapter = klass.new
        ctx = Context.build(adapter, context_options(klass))
        builder = IndexBuilder.new(adapter, ctx)
        builder.build
        say("built #{ctx.index_path} (#{builder.count} rows)")
        builder.unindexed.each do |row|
          warn "cannot index #{row['file']} (#{row['id']}): #{row['error']}"
        end
      end

      desc "check DATASET [--output DIR]", "Round-trip every record under data/ through the dataset's model"
      method_option :output, type: :string, default: ".", desc: "the output repository root"
      method_option :glob, type: :string, desc: "which records to check (default: data/*.{yaml,yml})"
      method_option :prune, type: :boolean, default: false, hide: true
      def check(dataset)
        klass = resolve(dataset)
        ctx = Context.build(klass.new, context_options(klass))
        checker = Checker.new(klass.new, ctx, glob: options[:glob])
        checker.run
        say("#{checker.checked} records checked, #{checker.failures.length} failed")
        return if checker.ok?

        lines = checker.failures.map do |failure|
          "  #{failure.file}: #{failure.field} #{failure.message}"
        end
        raise Thor::Error, "round-trip failures:\n#{lines.join("\n")}"
      end

      desc "version", "Print the gem version"
      def version
        say Relaton::Fetch::VERSION
      end

      no_commands do
        # A dataset that no adapter declares fails the command with the list of
        # those that do.
        def resolve(dataset)
          Relaton::Fetch::Registry.fetch!(dataset)
        rescue Errors::UnknownDataset
          raise Thor::Error, "unknown dataset `#{dataset}`. Available datasets:\n" + dataset_lines
        end

        def dataset_lines
          Relaton::Fetch::Registry.datasets.map do |slug|
            settings = Relaton::Fetch::Registry[slug].settings
            "  #{dataset_column(slug, Relaton::Fetch::Registry[slug]).ljust(12)} " \
              "#{settings[:display]} (#{settings[:source_url]})"
          end.join("\n")
        end

        # The DATASET cell: the dataset's slug, and beside it every repository
        # slug the adapter also answers to (`repo_slug`) — the name a repository
        # whose name is not `relaton-data-*` is crawled under.
        def dataset_column(slug, klass)
          aliases = Array(klass.settings[:repo_slugs])
          aliases.empty? ? slug : "#{slug} (#{aliases.join(', ')})"
        end

        # What the pipeline runs with: Thor's uniform options plus the values
        # of the adapter's own flags.
        def context_options(klass, argv = [])
          positionals = positionals_for(klass, argv)
          flags = flags_from_positionals(klass, positionals)
          {
            output: options[:output],
            limit: options[:limit]&.to_i,
            resume: options[:resume],
            skip_existing: options[:skip_existing],
            force: options[:force] || flags.fetch(:force, false),
            prune: options[:prune],
            workers: options[:workers]&.to_i,
            delay: options[:delay]&.to_f,
            rows_file: options[:rows_file],
            since: options[:since],
            index_name: options[:index_name],
            no_index: options[:index] == false,
            dry_run: options[:dry_run],
            extra: extra_values(klass),
            positionals: positionals,
          }
        end

        # The uniform flags a dataset's declared words stand for
        # (`positional "force", flag: :force`): the word is the flag, so one
        # option reaches the pipeline and the report records the flag rather
        # than a word only that dataset has ever used.
        def flags_from_positionals(klass, positionals)
          klass.settings[:positionals].each_with_object({}) do |entry, flags|
            next unless entry[:flag] && positionals.key?(entry[:name])

            flags[entry[:flag]] = true
          end
        end

        #
        # The adapter's declared positionals, in declaration order, from the
        # command line's trailing arguments.
        #
        # The words are dealt out in order: each goes to the first declared
        # argument that **accepts** it. An argument that declares no shape
        # accepts anything; one that declares `match:` is passed over by a word
        # that does not match, and the word goes to the next argument instead —
        # so iso's scheduled run, whose `args` is empty and whose only word is
        # the token, does not read the token as its optional source name, and
        # ieee's PAT check is a declaration: a word that is not a token is
        # nobody's, and the `required:` argument stays missing.
        #
        def positionals_for(klass, argv)
          declared = klass.settings[:positionals]
          words = argv.flatten.compact.flat_map { |word| word.to_s.split(/\s+/) }.reject(&:empty?)
          queue = declared.dup
          values = {}
          words.each do |word|
            queue.shift while queue.first && queue.first[:match] && !word.match?(queue.first[:match])
            break if queue.empty?

            values[queue.shift[:name]] = word
          end
          values
        end

        # A required argument the crawl was started without is a hard failure:
        # a private-source crawl that runs unauthenticated looks like a crawl
        # that found nothing.
        def refuse_missing_positionals(ctx)
          return if ctx.missing_positionals.empty?

          raise Thor::Error, "missing required argument(s): " \
                               "#{ctx.missing_positionals.join(', ')} " \
                               "(#{ctx.adapter.class} declares them with `positional`)"
        end

        def extra_values(klass)
          klass.settings[:extra_options].keys.each_with_object({}) do |name, out|
            value = options[name.to_s] || options[name.to_sym]
            out[name.to_sym] = value unless value.nil?
          end
        end

        def failure_line(ctx, telemetry)
          units = ctx.adapter.class.passthrough? ? "source(s)" : "records"
          "#{telemetry.count(:records_failed)} of #{telemetry.count(:records_seen)} #{units} failed"
        end

        def report_line(ctx, telemetry)
          counts = telemetry.snapshot.fetch("counts")
          written =
            if ctx.adapter.class.passthrough?
              # A passthrough source writes its own tree, so what the run counts
              # is the files that landed, not records the pipeline stored.
              "#{counts['files_written']} files written by " \
                "#{counts['sources_fetched']} of #{counts['records_seen']} source(s)"
            else
              "#{counts['records_written']} written, #{counts['records_skipped']} skipped"
            end
          "crawled #{ctx.adapter.dataset}: " \
            "#{written}, #{counts['records_failed']} failed, #{counts['records_unindexed']} unindexed" \
            "#{counts['records_pruned'].positive? ? ", #{counts['records_pruned']} pruned" : ''}" \
            "#{ctx.options.dry_run ? ' (dry run)' : ''}"
        end
      end
    end
  end
end

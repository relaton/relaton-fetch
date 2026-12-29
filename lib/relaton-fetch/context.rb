# frozen_string_literal: true

require "bundler"
require "date"
require "logger"

module Relaton
  module Fetch
    #
    # One crawl's state, as an object, passed to every step of the pipeline.
    #
    # This is the gem's answer to the module-level configuration the data
    # repos' fetchers grew: `CenFetcher::Build` read `options` out of a global
    # `OptionParser` hash, `BsiFetcher::Json` kept its HTTP session in an
    # instance variable of a module function, and none of it could be shared
    # between two crawls or read from a non-main Ractor. Here, everything a
    # step needs — the options, the output directory, the store, the HTTP
    # agent, the pacer and governor, the telemetry, the logger — is a field of
    # the context, and the gem keeps **no** module-level state at all.
    #
    #   ctx = Relaton::Fetch::Context.build(adapter, output: "tmp/repo", limit: 5)
    #   adapter.run(ctx)
    #   ctx.telemetry.count(:records_written) # => 5
    #
    # A second context is a second crawl: the two share nothing, so two crawls
    # in one process (or two Ractors, each with its own context) cannot
    # observe each other's counters, cooldowns or store.
    #
    class Context
      # The fleet's defaults: 4 workers and a 0.5 s gap is what the CEN and BSI
      # crawls settled on (a handful of concurrent requests hides the host's
      # latency; 8 at once answers HTTP 500).
      #
      # They live here and not inside Options' block: `Struct.new` with
      # `keyword_init:` builds the struct as an anonymous subclass, so a
      # constant declared in the block is reachable lexically but not through
      # `Options::NAME` (Ruby 3.4+).
      DEFAULT_WORKERS = 4
      DEFAULT_DELAY = 0.5

      # The record format a data repository publishes: one Relaton record per
      # YAML file under `data/`. Named because {#fetch_opts} passes it to every
      # flavor fetcher, and a data repository's whole contract is YAML.
      RECORD_FORMAT = "yaml"

      # Every uniform flag the CLI accepts, in one place. An adapter's own
      # options (`extra_options`) arrive in `extra`, keyed by the declared
      # name — the pipeline never reads them, only the adapter does.
      Options = Struct.new(
        :output, :limit, :resume, :skip_existing, :force, :prune, :workers,
        :delay, :rows_file, :since, :index_name, :no_index, :dry_run, :extra,
        :positionals,
        keyword_init: true,
      ) do
        # @return [Integer] the worker count, clamped to at least 1
        def workers_count
          [Integer(workers || DEFAULT_WORKERS), 1].max
        end

        # @return [Float] the pacer's gap in seconds; never negative
        def delay_seconds
          [Float(delay || DEFAULT_DELAY), 0.0].max
        end

        # @return [Date, nil] the `--since` date, when one was given
        def since_date
          return nil unless since

          Date.parse(since.to_s)
        end

        # @return [Hash] the options as the run report records them
        def snapshot
          # String keys throughout: a report is JSON, and `extra` is the one
          # key whose value is a Hash a reader wants verbatim.
          to_h.to_h { |key, value| [key.to_s, value.is_a?(Date) ? value.to_s : value] }
              .merge("extra" => extra || {})
              # Which positional arguments were given, never what they were:
              # a report is committed to a public repository.
              .merge("positionals" => (positionals || {}).keys)
        end
      end

      # @return [String] a run id for a local run, where GitHub sets none
      def self.local_run_id
        "#{Time.now.utc.strftime('%Y%m%dT%H%M%SZ')}-#{Process.pid}"
      end

      #
      # The options a crawl runs with: symbol keys, declared defaults, and the
      # adapter's own prune policy as the fallback. Public, because a caller
      # assembling a {Context} by hand (a spec, a workflow with its own option
      # parsing) needs exactly the defaults {build} applies.
      #
      # @param adapter [Adapter] the adapter about to run
      # @param options [Hash{Symbol, String => Object}]
      # @return [Context::Options]
      #
      def self.normalize_options(adapter, options)
        hash = options.each_with_object({}) do |(key, value), out|
          out[key.to_sym] = value
        end
        extra = hash.delete(:extra) || {}
        Options.new(
          output: hash.fetch(:output, "."),
          limit: hash[:limit] && Integer(hash[:limit]),
          resume: !!hash[:resume],
          skip_existing: !!hash[:skip_existing],
          force: !!hash[:force],
          prune: prune_policy(adapter, hash[:prune]),
          workers: hash.fetch(:workers, DEFAULT_WORKERS),
          delay: hash[:delay] || adapter.class.delay || DEFAULT_DELAY,
          rows_file: hash[:rows_file],
          since: hash[:since],
          index_name: hash[:index_name],
          no_index: !!hash[:no_index],
          dry_run: !!hash[:dry_run],
          extra: extra,
          positionals: hash.delete(:positionals) || {},
        )
      end

      #
      # Build a context with the pipeline's standard parts. The options that
      # name a CLI flag come from `options` (symbol or string keys); the
      # run's identity comes from the GitHub Actions environment when it is
      # set, and from the clock otherwise.
      #
      # @param adapter [Adapter] the adapter about to run
      # @param options [Hash{Symbol, String => Object}]
      # @param logger [Logger, nil] defaults to a stderr logger at :info
      # @return [Context]
      #
      def self.build(adapter, options = {}, logger: nil, **extra)
        options = options.merge(extra) unless extra.empty?
        opts = normalize_options(adapter, options)
        output_dir = File.expand_path(opts.output.to_s)
        resolved_logger = logger || default_logger
        telemetry = Telemetry.new(logger: resolved_logger)
        pacer = Pacing::Pacer.new(gap: opts.delay_seconds)
        governor = Pacing::Governor.new

        new(
          adapter: adapter,
          options: opts,
          output_dir: output_dir,
          store: Store.new(output_dir),
          telemetry: telemetry,
          pacer: pacer,
          governor: governor,
          http: HTTP.new(pacer: pacer, governor: governor, logger: resolved_logger),
          logger: resolved_logger,
          run_id: ENV["GITHUB_RUN_ID"].to_s.empty? ? local_run_id : ENV["GITHUB_RUN_ID"],
          run_attempt: ENV.fetch("GITHUB_RUN_ATTEMPT", "1"),
          repository: ENV["GITHUB_REPOSITORY"].to_s.empty? ? "relaton/relaton-data-#{adapter.dataset}" : ENV["GITHUB_REPOSITORY"],
          source_revision: ENV.fetch("GITHUB_SHA", ""),
          workflow: ENV.fetch("GITHUB_WORKFLOW", "crawl"),
          command: ENV.fetch("RELATON_FETCH_COMMAND", "bundle exec relaton-fetch #{adapter.dataset}"),
          positionals: opts.positionals,
        )
      end

      # @!attribute adapter
      #   @return [Adapter] the adapter running this crawl
      # @!attribute options
      #   @return [Context::Options]
      # @!attribute output_dir
      #   @return [String] the output repository root (absolute)
      # @!attribute store
      #   @return [Store]
      # @!attribute telemetry
      #   @return [Telemetry]
      # @!attribute pacer
      #   @return [Pacing::Pacer]
      # @!attribute governor
      #   @return [Pacing::Governor]
      # @!attribute http
      #   @return [HTTP]
      # @!attribute logger
      #   @return [Logger]
      # @!attribute run_id
      #   @return [String]
      # @!attribute run_attempt
      #   @return [String]
      # @!attribute repository
      #   @return [String] `relaton/relaton-data-<dataset>` outside Actions
      # @!attribute source_revision
      #   @return [String] the commit the crawl read ("" outside Actions)
      # @!attribute workflow
      #   @return [String]
      # @!attribute command
      #   @return [String] the fetch command, as provenance records it
      attr_reader :adapter, :options, :output_dir, :store, :telemetry, :pacer,
                  :governor, :http, :logger, :run_id, :run_attempt,
                  :repository, :source_revision, :workflow, :command,
                  :started_at

      # @return [String] the stage list's name in the output root
      STAGE_FILE = ".relaton-fetch-stage.txt"

      # What a masked secret reads as, in a log line, an annotation or a report.
      MASK = "***"

      # @param positionals [Hash{String => String}] the crawl's positional
      #   arguments, by the name the adapter declared
      def initialize(adapter:, options:, output_dir:, store:, telemetry:, pacer:,
                     governor:, http:, logger:, run_id:, run_attempt:,
                     repository:, source_revision:, workflow:, command:,
                     positionals: {})
        @adapter = adapter
        @options = options
        @output_dir = output_dir
        @store = store
        @telemetry = telemetry
        @pacer = pacer
        @governor = governor
        @http = http
        @logger = logger
        @run_id = run_id
        @run_attempt = run_attempt
        @repository = repository
        @source_revision = source_revision
        @workflow = workflow
        @command = command
        @positionals = positionals.each_with_object({}) { |(k, v), out| out[k.to_s] = v }
        @staged = []
        @staged_mutex = Mutex.new
        @started_at = Time.now
        # Everything the telemetry writes goes through #mask first: a declared
        # secret cannot reach a log, an annotation or a report.
        @telemetry.masker = ->(text) { mask(text) }
      end

      #
      # A positional argument, by the name the adapter declared.
      #
      #   positional "TOKEN", secret: true
      #   ctx.positional("TOKEN")   # => "ghp_…", never logged unmasked
      #
      # @param name [String]
      # @return [String, nil] nil when the crawl was started without it
      # @raise [Errors::Error] the adapter did not declare that argument
      #
      def positional(name)
        key = name.to_s
        declared = adapter.class.settings[:positionals].map { |p| p[:name] }
        raise Errors::Error, "#{adapter.class} declares no positional `#{key}`" unless declared.include?(key)

        @positionals[key]
      end

      # @return [Array<String>] every declared argument that was not given and
      #   is marked required — the crawl refuses to start with one missing
      def missing_positionals
        adapter.class.settings[:positionals]
               .select { |p| p[:required] && @positionals[p[:name]].to_s.empty? }
               .map { |p| p[:name] }
      end

      # @return [Array<String>] the values of every `secret:` positional, for
      #   masking. Never logged, never reported.
      def secrets
        adapter.class.settings[:positionals]
               .select { |p| p[:secret] }
               .filter_map { |p| @positionals[p[:name]] }
               .reject(&:empty?)
      end

      #
      # Replace every declared secret in a piece of text with `***`. Every line
      # the context writes — a log line, a GitHub annotation, a report entry —
      # goes through here, so a token that appears in an upstream error message
      # (git prints the URL it failed to clone) cannot leak into a public log.
      #
      # @param text [String]
      # @return [String]
      #
      def mask(text)
        secrets.reduce(text.to_s) do |out, secret|
          out.gsub(secret, MASK)
        end
      end

      #
      # Note a path the run produced, for the stage list the shared workflow
      # feeds to `git add` (see {#stage_file}). Idempotent.
      #
      # @param path [String] an absolute path inside the output directory
      # @return [Array<String>] the paths staged so far
      #
      def stage(path)
        @staged_mutex.synchronize { @staged << path unless @staged.include?(path) }
        @staged_mutex.synchronize { @staged.dup }
      end

      # @return [Array<String>] every path the run staged
      def staged_paths
        @staged_mutex.synchronize { @staged.dup }
      end

      # @return [String] `<output_dir>/.relaton-fetch-stage.txt`
      def stage_file
        File.join(output_dir, STAGE_FILE)
      end

      # @return [String] a path inside the output root, for an artifact an
      #   adapter writes itself (`ctx.stage_path("last_modified.txt")`)
      def stage_path(name)
        File.join(output_dir, name.to_s)
      end

      #
      # Run a child process for this crawl, with the bundle's environment
      # removed so a second Gemfile resolves on its own.
      #
      # This is how a dataset that needs **pubid v1** derives its legacy index
      # rows: pubid v1's `Pubid::<Flavor>::Identifier` collides with the v2
      # constant already loaded in this process, so it can only run in a child
      # (iso, ccsds, iec, and iho — which carries a second Gemfile for exactly
      # this reason). The base class never loads pubid v1 in-process.
      #
      # @param cmd [String, Array] the command to run
      # @param env [Hash{String => String}] extra environment
      # @param gemfile [String, nil] a child Gemfile (`Gemfile.legacy`), set as
      #   `BUNDLE_GEMFILE` for the child only
      # @param cwd [String, nil] where to run it; defaults to the output root
      # @return [Process::Status, nil] nil when the command could not be run
      # @raise [Errors::Error] the command failed
      #
      def run_subprocess(cmd, env: {}, gemfile: nil, cwd: nil)
        child_env = env.transform_keys(&:to_s)
        child_env["BUNDLE_GEMFILE"] = File.expand_path(gemfile, output_dir) if gemfile
        command = Array(cmd)
        logger.info { "running #{mask(command.join(' '))}#{" (#{gemfile})" if gemfile}" }
        status = Bundler.with_unbundled_env do
          system(child_env, *command, chdir: cwd || output_dir)
        end
        raise Errors::Error, "#{mask(command.join(' '))} failed" unless status

        $?
      end

      #
      # The keyword arguments a passthrough adapter hands the flavor's
      # `DataFetcher.fetch(source, **opts)` — and nothing else, because that is
      # the whole API every WRAP adapter wraps (`Relaton::Core::DataFetcher.fetch`
      # takes `output:`, `format:`, `prune:` and `digest_ledger:`, and an
      # unknown keyword raises):
      #
      #   prune    whether the fetcher keeps the existing tree and deletes what
      #            this run did not write, behind its own 90% ratio guard — what
      #            a data repository's `fetch(prune: true)` does today. Off for a
      #            dataset that declares `prune_unwritten` ({#source_prune})
      #   output   the directory the records go into: `<root>/data`, never the
      #            repository root (the fetcher writes `<output>/<file>.yaml`)
      #   format   "yaml" — one Relaton record per file
      #
      # plus the adapter's own `extra_options`, for a flavor fetcher that takes
      # more of its own. `--force` and `--limit` are deliberately **absent**: no
      # flavor fetcher takes either, `--limit` bounds the *sources* in this
      # mode, and a bounded crawl must never be faked by truncating `data/`
      # after the fact.
      #
      # @param output_subdir [String, nil] a source's own subdirectory, as its
      #   `sources` entry declares it (`{ "projects" => "data/projects" }`)
      # @return [Hash{Symbol => Object}]
      #
      def fetch_opts(output_subdir = nil)
        output = output_subdir ? File.join(output_dir, output_subdir) : store.dir
        { prune: source_prune, output: output, format: RECORD_FORMAT }
          .merge((options.extra || {}).transform_keys(&:to_sym))
      end

      # Whether ONE source's fetcher is told to prune. Today's `--prune`, except on
      # a dataset that declares `prune_unwritten`: there the pipeline deletes what
      # the run did not write, once, after the last source, and a fetcher told to
      # prune per source would delete every record the sources after it have not
      # written yet (plateau's two sources write into one tree, which is why its
      # `crawler.rb` drives one fetcher instance and calls `prune_unwritten` once).
      #
      # @return [Boolean]
      def source_prune
        options.prune && !adapter.class.settings[:prune_unwritten]
      end

      # The index name this run publishes: the adapter's declaration, unless
      # `--index-name` overrode it.
      #
      # @return [String, nil] a base name without extension ("index-v2"), nil
      #   when the dataset publishes no `Relaton::Index` index
      def index_name
        options.index_name || adapter.index_name
      end

      # @return [String] `<output_dir>/<index_name>.yaml`
      def index_path
        File.join(output_dir, "#{index_name}.yaml")
      end

      # @return [String] `<output_dir>/<index_name>.zip`
      def index_zip_path
        File.join(output_dir, "#{index_name}.zip")
      end

      # @return [String] `<output_dir>/<index_name>.release.json`
      def release_manifest_path
        File.join(output_dir, "#{index_name}.release.json")
      end

      # @return [String] `<output_dir>/crawl-report.json`
      def report_path
        File.join(output_dir, Telemetry::REPORT_FILE)
      end

      # @return [String] `<output_dir>/provenance.json`
      def provenance_path
        File.join(output_dir, "provenance.json")
      end

      # @return [Boolean] whether this run may delete records it did not see
      def prune?
        options.prune
      end

      # @return [Boolean] whether the run was complete — a partial crawl
      #   (`--limit`, `--since`) must never prune, whatever the policy says
      def complete?
        options.limit.nil? && options.since.nil?
      end

      # @return [Boolean] whether the upstream's rate limiting has ended this
      #   crawl; the pipeline checks it between records
      def throttled_out?
        governor.exhausted?
      end

      class << self
        private

        # Whether this run may prune: what the operator passed — `--prune`,
        # `--no-prune` — and, when neither was passed (`nil`, which is what the
        # CLI's flag answers), the adapter's own declared policy. `fetch` is not
        # used for that on purpose: the unset flag arrives as a **present nil**,
        # and `nil` is not a decision — reading it as `false` would turn every
        # `prune :guard` dataset into one that never prunes, and reading the
        # flag's old `true` default as one overrode every `prune :none` dataset
        # (3gpp, iana, ietf, ids were handed `prune: true`, and the fetcher ran
        # its own prune behind the pipeline's back).
        #
        # @param adapter [Adapter]
        # @param value [Boolean, nil] the flag's value
        # @return [Boolean]
        def prune_policy(adapter, value)
          value.nil? ? adapter.class.prune? : value
        end

        def default_logger
          ::Logger.new($stderr).tap do |logger|
            logger.level = log_level
          end
        end

        def log_level
          level = ENV.fetch("RELATON_FETCH_LOG_LEVEL", "info").upcase
          ::Logger.const_get(level)
        rescue NameError
          ::Logger::INFO
        end
      end
    end
  end
end

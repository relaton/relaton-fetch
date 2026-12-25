# frozen_string_literal: true

require "fileutils"

module Relaton
  module Fetch
    module Adapters
      #
      # CalConnect — the Calendaring and Scheduling Consortium's standards, as
      # `relaton-data-calconnect` publishes them.
      #
      # A **wrapped** dataset: the flavor's own fetcher does the whole crawl (it
      # reads one JSON document — `standards.calconnect.org/cc/index.json`, whose
      # entries carry each record's whole payload — writes `data/` and the pubid
      # `index-v2` itself, and answers `304 Not Modified` from the `ETag` it
      # stored beside the records). This adapter declares what the dataset is,
      # hands the fetcher today's options, and owns the legacy index and the
      # artifacts around the fetch.
      #
      # What `crawler.rb` does today, kept exactly:
      #
      #   if ARGV.include?("--force") then rm data/ and index-v2.{yaml,zip} end
      #   Relaton::Calconnect::DataFetcher.fetch
      #   IndexV1.write or abort "crawler: no document to index; …"
      #
      # The `--force` wipe is {#prepare}'s (the uniform flag reaches the adapter
      # as `ctx.options.force`), the **abort** is {#validate_corpus}'s, and the
      # legacy index is derived here. The one thing not kept is the index wipe on
      # an ordinary run: the pipeline rebuilds `index-v2.yaml` from `data/`, so
      # there is no stale index to delete — and no glob that can take a helper's
      # own source file with it. See docs/adapters/calconnect.md.
      #
      class Calconnect < Adapter
        dataset "calconnect"
        mode :passthrough
        # The fetcher takes no source name (`fetch(_source = nil)`); this is the
        # pipeline's name for the one bulk source it crawls — the register's
        # `index.json`.
        sources "calconnect"
        pubid_flavor :Calconnect
        item_class Relaton::Calconnect::Item
        display "CalConnect"
        source_url "https://standards.calconnect.org/cc/index.json"
        default_prefix "CalConnect"
        index_name "index-v2"
        # Released relaton v2 consumers still read `index-v1.zip` from this
        # repository, so the run derives it from the `data/` the fetch wrote.
        derives_v1 true
        prune :guard

        #
        # `--force` is the repository's own `--force`: wipe `data/` (which holds
        # the stored `ETag`, so the next fetch cannot answer 304) and the
        # structured index, and download every document again. On an ordinary run
        # nothing is touched — the fetcher leaves the tree alone when upstream
        # has not changed.
        #
        # A dry run deletes nothing: it writes nothing at all, and that includes
        # deletions.
        #
        # @param ctx [Context]
        # @return [void]
        #
        def prepare(ctx)
          return unless ctx.options.force
          return if ctx.options.dry_run

          ctx.logger.info { "--force: wiping #{ctx.store.dir} and index-v2 before the fetch" }
          FileUtils.rm_rf(ctx.store.dir)
          [ctx.index_path, ctx.index_zip_path].each { |path| FileUtils.rm_f(path) }
        end

        # @param record [Record] the synthetic record of one declared source
        # @param ctx [Context]
        # @return [Object] whatever the flavor's fetcher answers
        def fetch(record, ctx)
          # `relaton` lazy-loads a flavor's fetcher: its processor requires the
          # file inside `fetch_data`, so nothing has loaded it by the time a
          # crawl gets here — and `relaton-fetch list`, which reads every
          # adapter's declarations, must not load ten crawlers to do it.
          require "relaton/calconnect/data_fetcher"

          Relaton::Calconnect::DataFetcher.fetch(record.raw["source"], **ctx.fetch_opts)
        end

        #
        # A crawl that indexed nothing fails the job.
        #
        # The fetcher swallows every per-document scrape error and never raises,
        # so an empty `data/` is the one signal that a crawl produced nothing.
        # The repository's `crawler.rb` turns `IndexV1.write`'s `nil` into an
        # `abort` for exactly this reason; refusing the corpus here does the
        # same, before any index is built over it.
        #
        # @param ctx [Context]
        # @return [void]
        # @raise [Errors::ValidationError] the corpus is empty
        #
        def validate_corpus(ctx)
          return unless ctx.store.paths.empty?

          raise Errors::ValidationError.new(
            "no document fetched from standards.calconnect.org; " \
            "refusing to publish an empty corpus",
            field: :corpus,
          )
        end
      end
    end
  end
end

# frozen_string_literal: true

module Relaton
  module Fetch
    module Adapters
      #
      # JCGM — the Joint Committee for Guides in Metrology's publications, as
      # `relaton-data-jcgm` publishes them.
      #
      # A **wrapped** dataset with two record sets and **one** index:
      # `Relaton::Jcgm::DataFetcher` harvests the meeting proceedings out of a
      # local checkout of `metanorma/bipm-data-outcomes` into `data/`, and the
      # curated guide/GUM/VIM records are hand-maintained YAMLs in the
      # repository's own `static/` tree. Both are indexed into `index-v1.yaml` —
      # which here is the *structured* pubid index, not a legacy sibling: this
      # flavor never had a v1/v2 split, so `index_name "index-v1"` is the whole
      # index and there is no `index-v2`.
      #
      # What `crawler.rb` does today, kept exactly:
      #
      #   git clone https://github.com/metanorma/bipm-data-outcomes (unless present)
      #   Relaton::Jcgm::DataFetcher.fetch("bipm-data-outcomes", prune: true)
      #   Dir["static/**/*.{yml,yaml}"].sort.each { |f| fetcher.add_to_index doc["docnumber"], f }
      #   fetcher.index.save
      #   Zip::File.open("index-v1.zip", create: true) { … }
      #
      # The clone is {#prepare}'s, the static merge is {#index_paths} (the
      # pipeline rebuilds the index from scratch after `after_crawl`, so merging
      # into a pooled index would be undone — the tree is named where the build
      # reads its paths instead), and the zip is the pipeline's. The `rm index-v1.*`
      # before the fetch is gone by design: the index is rewritten, and the zip
      # is written from scratch. See docs/adapters/jcgm.md.
      #
      class Jcgm < Adapter
        dataset "jcgm"
        mode :passthrough
        sources "bipm-data-outcomes"
        pubid_flavor :Jcgm
        item_class Relaton::Jcgm::Item
        display "JCGM"
        source_url "https://github.com/metanorma/bipm-data-outcomes"
        default_prefix "JCGM"
        # The pubid-backed index this flavor publishes — under the name its
        # consumers download. There is no `index-v2` and no legacy sibling: a
        # committed `index-v1.yaml` here is the index, so `derives_v1` stays
        # **false** and nothing derives a second file over it.
        index_name "index-v1"
        derives_v1 false
        prune :guard

        # The meeting source: a public metanorma repository. CI clones it fresh;
        # a local rerun usually has it already (the fetcher reads it from the
        # working directory), so an existing checkout is left alone.
        SOURCE_URL = "https://github.com/metanorma/bipm-data-outcomes".freeze
        CHECKOUT = "bipm-data-outcomes".freeze

        # The curated records, committed by hand in the data repository.
        STATIC_GLOB = "static/**/*.{yml,yaml}".freeze

        #
        # Clone the meeting source into the output root.
        #
        # Fail the crawl if the clone fails, rather than harvesting against a
        # missing checkout: the fetcher would write nothing, the guides would be
        # the whole index, and a corpus one record set short would publish as a
        # complete one.
        #
        # @param ctx [Context]
        # @return [void]
        # @raise [Errors::Error] the clone failed
        #
        def prepare(ctx)
          return if ctx.options.dry_run
          return if Dir.exist?(File.join(ctx.output_dir, CHECKOUT))

          ctx.logger.info { "cloning #{SOURCE_URL} into #{CHECKOUT}/" }
          ctx.run_subprocess(%w[git clone].push(SOURCE_URL, CHECKOUT))
        end

        #
        # Harvest the meetings.
        #
        # The fetcher reads its checkout (`bipm-data-outcomes/jcgm/meetings-en/*`)
        # and writes its records relative to the working directory, as the
        # repository's own crawler runs from the repository root — so the call is
        # made from the output root, whatever directory the crawl was started in.
        #
        # @param record [Record] the synthetic record of the one declared source
        # @param ctx [Context]
        # @return [Object] whatever the flavor's fetcher answers
        #
        def fetch(record, ctx)
          # `relaton` lazy-loads a flavor's fetcher: its processor requires the
          # file inside `fetch_data`, so nothing has loaded it by the time a
          # crawl gets here — and `relaton-fetch list`, which reads every
          # adapter's declarations, must not load ten crawlers to do it.
          require "relaton/jcgm/data_fetcher"

          Dir.chdir(ctx.output_dir) do
            Relaton::Jcgm::DataFetcher.fetch(record.raw["source"], **ctx.fetch_opts)
          end
        end

        #
        # The indexed records: every harvested meeting, then every curated
        # guide.
        #
        # The repository's own crawler indexed `static/**` through the fetcher's
        # public `add_to_index`, keeping the "which static files" policy in the
        # data repository; this is the same policy, stated as the paths the index
        # is built over. Both record sets are keyed the same way — the primary
        # docidentifier parsed as a `Pubid::Jcgm` identifier — so the index is
        # sorted and serialized exactly as the repository's is.
        #
        # @param ctx [Context]
        # @return [Array<String>] the meeting records, then the static records
        #
        def index_paths(ctx)
          ctx.store.paths + static_paths(ctx)
        end

        private

        # @param ctx [Context]
        # @return [Array<String>] the curated records under `static/`, sorted
        def static_paths(ctx)
          Dir[File.join(ctx.output_dir, STATIC_GLOB)].sort
        end
      end
    end
  end
end

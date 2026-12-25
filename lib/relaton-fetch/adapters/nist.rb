# frozen_string_literal: true

module Relaton
  module Fetch
    module Adapters
      #
      # NIST — the National Institute of Standards and Technology's publications, as
      # `relaton-data-nist` publishes them.
      #
      # A **wrapped** dataset with a **curated static tree**: the flavor's own fetcher
      # does the whole crawl (the NIST-Tech-Pubs MODS export, supplemented with the
      # CSRC pubs-export feed for the draft-stage records the MODS does not carry) and
      # writes `data/` and the pubid `index-v2` itself. Two dataset-level records the
      # repository keeps under `static/` are indexed beside the crawled ones.
      #
      # What `crawler.rb` does today, kept exactly:
      #
      #   Relaton::Nist::DataFetcher.fetch(prune: true)
      #   index = Relaton::Index.find_or_create :nist, …
      #   Dir["static/*.yaml"].each { |f| index.add_or_update Pubid::Nist::Identifier.parse(…), f }
      #   index.save
      #
      # The static merge is {#index_paths} (the pipeline rebuilds the index from
      # scratch after `after_crawl`, so merging into a pooled index would be undone).
      # The `rm index*` before the fetch is **not** kept: it deleted the committed,
      # frozen `index-v1.yaml` from the working tree every run, and the shared
      # workflow's shell glob then staged no deletion — an accident this dataset no
      # longer depends on. See docs/adapters/nist.md.
      #
      class Nist < Adapter
        dataset "nist"
        mode :passthrough
        # The source is the **release** the crawl reads: `fetch(source)` builds the
        # download URL from it, and "latest" is what the repository's argument-less
        # `fetch(prune: true)` resolves to.
        sources "latest"
        pubid_flavor :Nist
        item_class Relaton::Nist::Item
        display "NIST"
        source_url "https://github.com/usnistgov/NIST-Tech-Pubs/releases"
        default_prefix "NIST"
        index_name "index-v2"
        # The repository's `index-v1.yaml` is committed and **frozen**: it is the
        # 19,515-row file a released consumer pins, it is 1,494 records behind the
        # corpus, and nothing rewrites it. Deriving one from `data/` would republish a
        # different file under the name those consumers read.
        derives_v1 false
        prune :guard

        # The curated records the repository keeps beside the crawled ones.
        STATIC_GLOB = "static/*.yaml".freeze

        # @param record [Record] the synthetic record of the one declared source
        # @param ctx [Context]
        # @return [Object] whatever the flavor's fetcher answers
        def fetch(record, ctx)
          # `relaton` lazy-loads a flavor's fetcher: its processor requires the
          # file inside `fetch_data`, so nothing has loaded it by the time a
          # crawl gets here — and `relaton-fetch list`, which reads every
          # adapter's declarations, must not load ten crawlers to do it.
          require "relaton/nist/data_fetcher"

          Relaton::Nist::DataFetcher.fetch(record.raw["source"], **ctx.fetch_opts)
        end

        #
        # The indexed records: every crawled publication, then the curated ones.
        #
        # The repository's own crawler merged `static/*.yaml` into the pooled index
        # after the fetch, parsing each record's primary docidentifier with
        # `Pubid::Nist` (never a raw String: the index sorts by the id's number, so a
        # String would crash the save) and skipping one that would not parse. This is
        # the same policy, stated as the paths the index is built over — the
        # IndexBuilder keys each record the same way, and lists rather than fails an
        # id it cannot parse.
        #
        # @param ctx [Context]
        # @return [Array<String>] the crawled records, then the static records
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

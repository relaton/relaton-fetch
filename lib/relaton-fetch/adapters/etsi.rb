# frozen_string_literal: true

module Relaton
  module Fetch
    module Adapters
      #
      # ETSI — the European Telecommunications Standards Institute's catalogue,
      # as `relaton-data-etsi` publishes it.
      #
      # A **wrapped** dataset: the flavor's own fetcher does the whole crawl (it
      # pages the `standardssearch` JSON endpoint at 50 records a page, defers
      # the multi-part documents it meets, and writes `data/` plus
      # `index-v2.yaml` itself). This adapter declares what the dataset is,
      # hands the fetcher today's options, and derives the legacy index.
      #
      # What `crawler.rb` does today, kept exactly:
      #
      #   FileUtils.rm Dir.glob("index-*")
      #   Relaton::Etsi::DataFetcher.fetch(prune: true)
      #   EtsiIndexBuilder.build_index_v1
      #
      # The index wipe is gone by design: the pipeline rebuilds both indexes from
      # what the run produced, so there is no stale index to delete — and no glob
      # that can take a helper's own source file with it.
      #
      # `index-v1.yaml` is rebuilt from the `data/` tree: every record must reach
      # it, because the released `relaton-etsi` 2.1.x line still reads
      # `index-v1.zip` from this repository. See docs/adapters/etsi.md.
      #
      class Etsi < Adapter
        dataset "etsi"
        mode :passthrough
        # The fetcher takes no source name (`fetch(_source = nil)`); this is the
        # pipeline's name for the one bulk source it crawls.
        sources "etsi"
        pubid_flavor :Etsi
        item_class Relaton::Etsi::Item
        display "ETSI"
        source_url "https://www.etsi.org/custom/standardssearch/data.php"
        default_prefix "ETSI"
        index_name "index-v2"
        derives_v1 true
        prune :guard

        # @param record [Record] the synthetic record of one declared source
        # @param ctx [Context]
        # @return [Object] whatever the flavor's fetcher answers
        def fetch(record, ctx)
          # `relaton` lazy-loads a flavor's fetcher: its processor requires the
          # file inside `fetch_data`, so nothing has loaded it by the time a
          # crawl gets here — and `relaton-fetch list`, which reads every
          # adapter's declarations, must not load ten crawlers to do it.
          require "relaton/etsi/data_fetcher"

          Relaton::Etsi::DataFetcher.fetch(record.raw["source"], **ctx.fetch_opts)
        end

        # The legacy string-id rows: every record under `data/`, each keyed on its
        # primary docidentifier verbatim. A record whose id cannot be read raises
        # rather than dropping out of the index — an index quietly one record
        # short is the divergence behind metanorma/metanorma-pdfa#95.
        #
        # @param ctx [Context]
        # @return [Array<Array(String, String)>]
        # @raise [Errors::IndexBuildError] a record yields no id
        def derive_v1_rows(ctx)
          complete_v1_rows(ctx)
        end
      end
    end
  end
end

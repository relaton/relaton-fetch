# frozen_string_literal: true

module Relaton
  module Fetch
    module Adapters
      #
      # XSF — the XMPP Standards Foundation's XEP index, as
      # `relaton-data-xsf` publishes it.
      #
      # A **wrapped** dataset: the flavor's own fetcher does the whole crawl (it
      # reads the XEP reference list at xmpp.org, fetches each XEP and converts
      # its XML with `Relaton::Bib::Converter::BibXml`, and writes `data/` plus
      # `index-v2.yaml` itself). This adapter declares what the dataset is,
      # hands the fetcher today's options, and derives the legacy index.
      #
      # What `crawler.rb` does today, kept exactly:
      #
      #   FileUtils.rm Dir.glob('index-v*.{yaml,zip}')
      #   Relaton::Xsf::DataFetcher.fetch(prune: true)
      #   rows = IndexV1.write
      #   abort "No documents fetched; refusing to publish an empty corpus" if rows.nil?
      #
      # The index wipe is gone by design. The **abort is not**, for the reason it
      # was written there: the deletions have already happened by the time the
      # legacy index is built, so a scrape that returned no documents would
      # publish the removal of the entire corpus, unattended. `validate_corpus`
      # refuses it here instead, before anything is written.
      # See docs/adapters/xsf.md.
      #
      class Xsf < Adapter
        dataset "xsf"
        mode :passthrough
        # The fetcher takes no source name (`fetch(_source = nil)`); this is the
        # pipeline's name for the one bulk source it crawls.
        sources "xsf"
        pubid_flavor :Xsf
        item_class Relaton::Xsf::Item
        display "XSF"
        source_url "https://xmpp.org/extensions/refs/"
        default_prefix "XEP"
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
          require "relaton/xsf/data_fetcher"

          Relaton::Xsf::DataFetcher.fetch(record.raw["source"], **ctx.fetch_opts)
        end

        #
        # A crawl that fetched nothing publishes nothing.
        #
        # An upstream markup change is enough to make the reference list yield no
        # XEP, and the fetcher's own prune has already run by the time any index
        # is built: carrying on would publish an empty corpus and an empty index
        # over it. `IndexV1.write` declining was never protection on its own — it
        # only left the deleted `index-v1.yaml` unwritten.
        #
        # @param ctx [Context]
        # @return [void]
        # @raise [Errors::ValidationError] the corpus is empty
        #
        def validate_corpus(ctx)
          return unless ctx.store.paths.empty?

          raise Errors::ValidationError.new(
            "no document fetched from xmpp.org; refusing to publish an empty corpus",
            field: :corpus,
          )
        end

        #
        # The legacy rows, from the `data/` the fetch just wrote.
        #
        # The id is the primary docidentifier, or the first one when none is
        # marked primary — the same rule as the fetcher's own `save_doc`, and
        # trivial for XSF: an XEP identifier is a publisher and a number with no
        # edition, date or part, so there is nothing to split out.
        #
        # This index **always holds every document**, whatever pubid makes of
        # their designations: the crawled source carries the XMPP repository's
        # `README` and its `xep-xxxx` template, which reach the indexer as
        # `XEP README` and `XEP xxxx` and are not documents a grammar reads. They
        # are rows here and are left out of `index-v2` — the released consumer
        # looks those two up today.
        #
        # @param ctx [Context]
        # @return [Array<Array(String, String)>]
        # @raise [Errors::IndexBuildError] no record yields a usable id
        #
        def derive_v1_rows(ctx)
          rows = super
          if rows.empty?
            raise Errors::IndexBuildError,
                  "index-v1: no record under data/ has a usable id; " \
                  "refusing to publish an empty legacy index"
          end

          rows
        end
      end
    end
  end
end

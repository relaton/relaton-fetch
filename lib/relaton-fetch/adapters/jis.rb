# frozen_string_literal: true

module Relaton
  module Fetch
    module Adapters
      #
      # JIS — the Japan Industrial Standards Committee's Webdesk catalogue, as
      # `relaton-data-jis` publishes it (WES standards included, relaton-jis#18).
      #
      # A **wrapped** dataset: the flavor's own fetcher does the whole crawl — it
      # holds a Webdesk session, walks the JIS search and then the JWES group
      # list, and queues every document to a five-thread pool — and writes
      # `data/` plus `index-v2.yaml` itself.
      #
      # What `crawler.rb` does today, kept exactly:
      #
      #   FileUtils.rm Dir.glob('index-v*.{yaml,zip}')
      #   Relaton::Jis::DataFetcher.fetch(prune: true)
      #   rows = IndexV1.write
      #   abort "No document indexed; refusing to publish an empty corpus" if rows.nil?
      #
      # The index wipe is gone by design. The **abort is not**: a crawl that
      # returned nothing would otherwise publish the removal of the whole corpus,
      # because the deletions have already happened by the time the legacy index
      # is built. `validate_corpus` refuses it here, before anything is written.
      # See docs/adapters/jis.md.
      #
      class Jis < Adapter
        dataset "jis"
        mode :passthrough
        # The fetcher takes no source name (`fetch(_source = nil)`); this is the
        # pipeline's name for the one bulk source it crawls.
        sources "jis"
        pubid_flavor :Jis
        item_class Relaton::Jis::Item
        display "JIS"
        source_url "https://webdesk.jsa.or.jp/books/"
        default_prefix "JIS"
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
          require "relaton/jis/data_fetcher"

          Relaton::Jis::DataFetcher.fetch(record.raw["source"], **ctx.fetch_opts)
        end

        #
        # A crawl that fetched nothing publishes nothing.
        #
        # The fetcher already raises when one of Webdesk's lists does not open;
        # this catches the run that opened them and came back empty, before any
        # index is built. The data files are gone from `data/` by then (the
        # fetcher prunes behind its own guard), so a run that carried on would
        # publish the removal of the corpus and an empty index over it.
        #
        # @param ctx [Context]
        # @return [void]
        # @raise [Errors::ValidationError] the corpus is empty
        #
        def validate_corpus(ctx)
          return unless ctx.store.paths.empty?

          raise Errors::ValidationError.new(
            "no document fetched from Webdesk; refusing to publish an empty corpus",
            field: :corpus,
          )
        end

        #
        # The legacy rows, from the `data/` the fetch just wrote.
        #
        # A record whose id cannot be read is dropped by the walk, so a corpus
        # with **no** usable id at all would publish an empty legacy index over a
        # populated `data/`; that is a broken read, not a broken crawl, and it
        # fails here.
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

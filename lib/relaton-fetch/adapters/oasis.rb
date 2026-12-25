# frozen_string_literal: true

module Relaton
  module Fetch
    module Adapters
      #
      # OASIS — the standards catalogue at oasis-open.org, as
      # `relaton-data-oasis` publishes it.
      #
      # A **wrapped** dataset: the flavor's own fetcher does the whole crawl (it
      # drives a browser at the `/standards/` index, parses each `details` entry
      # and follows a spec's parts, and writes `data/` plus `index-v2.yaml`
      # itself). This adapter declares what the dataset is, hands the fetcher
      # today's options, and derives the legacy index.
      #
      # What `crawler.rb` does today, kept exactly:
      #
      #   FileUtils.rm Dir.glob('index-v*.{yaml,zip}')
      #   Relaton::Oasis::DataFetcher.fetch(prune: true)
      #   OasisIndexBuilder.build_index_v1
      #
      # The index wipe is gone by design: the pipeline rebuilds both indexes from
      # what the run produced, so there is no stale index to delete.
      #
      # `index-v1.yaml` is rebuilt from the `data/` tree — each row's id is the
      # document's primary docidentifier, the string the released client
      # searches for — and then cross-checked against the `index-v2` the same
      # run wrote. See docs/adapters/oasis.md.
      #
      class Oasis < Adapter
        dataset "oasis"
        mode :passthrough
        # The fetcher takes no source name (`fetch(_source = nil)`); this is the
        # pipeline's name for the one bulk source it crawls.
        sources "oasis"
        pubid_flavor :Oasis
        item_class Relaton::Oasis::Item
        display "OASIS"
        source_url "https://www.oasis-open.org/standards/"
        default_prefix "OASIS"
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
          require "relaton/oasis/data_fetcher"

          Relaton::Oasis::DataFetcher.fetch(record.raw["source"], **ctx.fetch_opts)
        end

        #
        # The legacy string-id rows, cross-checked against the index the fetch
        # just wrote.
        #
        # A `data/` walk sees one docidentifier per file, but two designations
        # can collide on one file name (`Core::DataFetcher#output_file`
        # sanitizes them to the same path), and a fetcher that overwrites instead
        # of disambiguating leaves the first document gone and its id
        # unbuildable from `data/`. The `index-v2` rows are therefore the
        # authoritative id set, and any of them without a v1 row of its own
        # fails the crawl rather than publishing a short index over a whole one.
        #
        # @param ctx [Context]
        # @return [Array<Array(String, String)>]
        # @raise [Errors::IndexBuildError] an indexed designation has no record
        #
        def derive_v1_rows(ctx)
          rows = super

          shadowed = structured_index_rows(ctx).map { |row| row[:id].to_s } - rows.map(&:first)
          return rows if shadowed.empty?

          detail = shadowed.first(20).map { |id| "  #{id}" }.join("\n")
          raise Errors::IndexBuildError,
                "index-v1: #{shadowed.size} id(s) in index-v2 have no record of their own " \
                "under data/ — distinct designations collided on one file name and the " \
                "fetcher overwrote instead of disambiguating:\n#{detail}\n" \
                "Fix the collision in the relaton gem, then re-run the crawl."
        end
      end
    end
  end
end

# frozen_string_literal: true

module Relaton
  module Fetch
    module Adapters
      #
      # NEMA — the National Electrical Manufacturers Association's Standards
      # Store, as `relaton-data-nema` publishes it.
      #
      # A **wrapped** dataset: the flavor's own fetcher does the whole crawl (it
      # pages the storefront's commerce API at 100 products a request, one
      # request a second, with the storefront's publishable key, and writes
      # `data/` plus `index-v2.yaml` itself).
      #
      # What `crawler.rb` does today, kept exactly:
      #
      #   FileUtils.rm Dir.glob("index-v*.{yaml,zip}")
      #   Relaton::Nema::DataFetcher.fetch "nema-store", prune: true
      #
      # The source string is checked, not decorative: the fetcher raises
      # `ArgumentError` for anything but `nema-store`.
      #
      # The repository publishes **no legacy index**: `relaton-data-nema` was
      # created after the pubid migration, so no released consumer reads an
      # `index-v1` from it and `derives_v1` stays false. See
      # docs/adapters/nema.md.
      #
      class Nema < Adapter
        dataset "nema"
        mode :passthrough
        # The fetcher validates its source against its own SOURCES list.
        sources "nema-store"
        pubid_flavor :Nema
        item_class Relaton::Nema::Item
        display "NEMA"
        source_url "https://commerce.makeitelectric.store/store/products"
        default_prefix "NEMA"
        index_name "index-v2"
        derives_v1 false
        prune :guard

        # @param record [Record] the synthetic record of one declared source
        # @param ctx [Context]
        # @return [Object] whatever the flavor's fetcher answers
        def fetch(record, ctx)
          # `relaton` lazy-loads a flavor's fetcher: its processor requires the
          # file inside `fetch_data`, so nothing has loaded it by the time a
          # crawl gets here — and `relaton-fetch list`, which reads every
          # adapter's declarations, must not load ten crawlers to do it.
          require "relaton/nema/data_fetcher"

          Relaton::Nema::DataFetcher.fetch(record.raw["source"], **ctx.fetch_opts)
        end
      end
    end
  end
end

# frozen_string_literal: true

module Relaton
  module Fetch
    module Adapters
      #
      # CIE — the International Commission on Illumination's catalogue, as
      # `relaton-data-cie` publishes it.
      #
      # A **wrapped** dataset: the flavor's own fetcher does the whole crawl
      # (it drives a stealth browser at the Cloudflare-fronted Techstreet
      # storefront that hosts CIE's catalogue, merges the translations it finds
      # into their English record, and writes `data/` plus `index-v2.yaml`
      # itself). This adapter declares what the dataset is, hands the fetcher
      # today's options, and owns everything the fetcher does not: the index
      # zip and release manifest, provenance, the run report and the stage
      # list.
      #
      # What `crawler.rb` does today, kept exactly:
      #
      #   Relaton::Cie::DataFetcher.fetch(prune: true)
      #
      # `prune: true` keeps `data/` between runs and lets the fetcher delete
      # the files this run did not write, behind its own 90% ratio guard — a
      # crawl that fails early leaves the corpus as it was. This gem's `prune`
      # policy (`:guard`) is the same idea one level up, so `--no-prune` reaches
      # the fetcher as `prune: false`.
      #
      # `index-v1.yaml` is **frozen**: the committed file stays as it is, and
      # nothing rewrites it (see `derives_v1 false`). See docs/adapters/cie.md.
      #
      class Cie < Adapter
        dataset "cie"
        mode :passthrough
        # The fetcher takes no source name (`fetch(_source = nil)`); this is the
        # pipeline's name for the one bulk source it crawls — the Techstreet
        # search that lists CIE's whole catalogue.
        sources "cie"
        pubid_flavor :Cie
        item_class Relaton::Cie::Item
        display "CIE"
        source_url "https://www.techstreet.com/cie/searches/31156444"
        default_prefix "CIE"
        index_name "index-v2"
        # The repository's committed `index-v1.yaml` is FROZEN: every released
        # relaton line still reads `index-v1.zip` from it and nothing has
        # re-derived it since the pubid migration, so this run must not either.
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
          require "relaton/cie/data_fetcher"

          Relaton::Cie::DataFetcher.fetch(record.raw["source"], **ctx.fetch_opts)
        end
      end
    end
  end
end

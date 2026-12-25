# frozen_string_literal: true

module Relaton
  module Fetch
    module Adapters
      #
      # ITU-R — the International Telecommunication Union's Radiocommunication
      # Sector recommendations and reports, as `relaton-data-itu-r` publishes
      # them.
      #
      # A **wrapped** dataset, and the fleet's case of a dataset slug that is not
      # its flavor name: the repository is `relaton-data-itu-r` and the fetcher is
      # `Relaton::Itu::DataFetcher` (the ITU flavor, whose `itu-t` harvest is
      # `relaton-data-itu`'s business), so both `pubid_flavor` and `item_class`
      # are declared rather than derived from the slug.
      #
      # What `crawler.rb` does today, kept exactly:
      #
      #   Relaton::Itu::DataFetcher.fetch(prune: true)
      #
      # The source string is load-bearing here, not a label: the fetcher reads it
      # (`source == "itu-t" ? fetch_recommendations : fetch_publications`), and
      # anything but `"itu-t"` is the ITU-R harvest. `sources "itu-r"` names it.
      #
      # `index-v1.yaml` is **frozen**: the repository derives its `index-v2` from
      # the committed v1 offline (`gen_index.rb`), because a full ITU-R crawl is
      # ~7k requests and ~4 hours. Nothing here rewrites either file — this
      # adapter crawls the records and publishes the structured index, and the
      # offline generator keeps owning the legacy one. See
      # docs/adapters/itu_r.md.
      #
      class ItuR < Adapter
        dataset "itu-r"
        mode :passthrough
        # Not a label: `Relaton::Itu::DataFetcher#fetch` reads it, and "itu-t"
        # would harvest the other sector.
        sources "itu-r"
        pubid_flavor :Itu
        item_class Relaton::Itu::Item
        display "ITU-R"
        source_url "https://www.itu.int"
        default_prefix "ITU-R"
        index_name "index-v2"
        # The committed index-v1.yaml is FROZEN: the repository derives index-v2
        # from it offline (gen_index.rb), so re-deriving v1 here would publish a
        # second writer's idea of a file the released consumers pin.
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
          require "relaton/itu/data_fetcher"

          Relaton::Itu::DataFetcher.fetch(record.raw["source"], **ctx.fetch_opts)
        end
      end
    end
  end
end

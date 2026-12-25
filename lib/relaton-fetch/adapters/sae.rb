# frozen_string_literal: true

module Relaton
  module Fetch
    module Adapters
      #
      # SAE — SAE International's ground-vehicle and aerospace standards, as
      # `relaton-data-sae` publishes them.
      #
      # A **wrapped** dataset: the flavor's own fetcher does the whole crawl
      # (sae.org answers a script with a CAPTCHA, so it walks SAE's Crossref
      # deposits instead — prefix `10.4271`, type `standard`, about 48
      # cursor-paged requests at one a second — and writes `data/` plus the pubid
      # `index-v2` itself). This adapter declares what the dataset is and hands
      # the fetcher today's options.
      #
      # What `crawler.rb` does today, kept exactly:
      #
      #   FileUtils.rm Dir.glob("index-v*.{yaml,zip}")
      #   Relaton::Sae::DataFetcher.fetch "sae-crossref", prune: true
      #
      # The index wipe is gone by design: the pipeline rebuilds `index-v2.yaml`
      # from `data/`, so there is no stale index to delete. `data/` is kept, not
      # removed: `prune: true` deletes the files this run did not write (withdrawn
      # editions) behind the fetcher's own 90% ratio guard, so a crawl that stops
      # early leaves the corpus as it was. See docs/adapters/sae.md.
      #
      # `relaton-data-sae` is the fleet's only repository on a **released**
      # relaton (`~> 3.1`), so this adapter uses only the API that release has:
      # the class method `fetch(source, prune:, output:, format:)` and the
      # `SOURCES` check behind it.
      #
      class Sae < Adapter
        dataset "sae"
        mode :passthrough
        # Checked, not decorative: the fetcher raises `ArgumentError` for
        # anything but `sae-crossref`.
        sources "sae-crossref"
        pubid_flavor :Sae
        item_class Relaton::Sae::Item
        display "SAE"
        source_url "https://api.crossref.org/prefixes/10.4271/works"
        default_prefix "SAE"
        index_name "index-v2"
        # The repository publishes **no legacy index**: it postdates the pubid
        # migration, so no released consumer reads an `index-v1` from it.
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
          require "relaton/sae/data_fetcher"

          Relaton::Sae::DataFetcher.fetch(record.raw["source"], **ctx.fetch_opts)
        end
      end
    end
  end
end

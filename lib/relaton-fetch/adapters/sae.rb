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

        #
        # The index key of a record, carrying the year its printed id leaves
        # unsaid.
        #
        # A DOI either spells an edition date (`10.4271/j3016_202104`) or it does
        # not, and the flavor's fetcher keys the row on `DoiCode#reference`: the
        # native code when the date is in the DOI, and `SAE <code>:<year>` — the
        # record's approval year appended — when it is not. The printed
        # docidentifier is `DoiCode#printed` in both cases, so for the second one
        # it says nothing about the year and a rebuild from it alone drops the
        # component from 36,859 of the 46,878 published rows.
        #
        # So the row is keyed on a second parse, of the printed designation plus
        # the record's own year — the same string the fetcher parses, arrived at
        # from the record instead of from the Crossref work. A designation that
        # will not parse with its year raises here, and the IndexBuilder lists the
        # record as unindexed and keeps it: which is what the fetcher does with an
        # id pubid cannot read.
        #
        # @param pubid [Pubid::Sae::Identifier] the printed designation, parsed
        # @param item [Relaton::Sae::ItemData] the stored record
        # @return [Pubid::Sae::Identifier] the index key of the record
        #
        def index_pubid(pubid, item)
          year = approved_year(item)
          return pubid unless year && pubid.year.nil?

          self.class.pubid_class.parse("#{pubid}:#{year}")
        end

        #
        # The record's approval year, the way `DoiCode` reads it off a Crossref
        # work: the `approved` date's year, else the `issued` date's.
        #
        # @param item [Relaton::Sae::ItemData] the stored record
        # @return [String, nil] the four-digit year, nil when the record has none
        #
        def approved_year(item)
          %w[approved issued].each do |type|
            at = item.date.find { |date| date.type == type }&.at
            return at.to_s[0, 4] if at
          end
          nil
        end
      end
    end
  end
end

# frozen_string_literal: true

module Relaton
  module Fetch
    module Adapters
      #
      # ECMA International's publications, as `relaton-data-ecma` publishes it.
      #
      # A **wrapped** dataset: the flavor's own fetcher does the whole crawl — it
      # reads the three sections of ecma-international.org (`standards`,
      # `technical-reports`, `mementos`) and writes `data/` plus `index-v2.yaml`
      # itself. The three sections are the fetcher's own business: it takes no
      # source name (`fetch(_ = nil)`), so this dataset has one bulk source.
      #
      # What `crawler.rb` does today, kept exactly:
      #
      #   FileUtils.rm Dir.glob('index-v*.{yaml,zip}')
      #   Relaton::Ecma::DataFetcher.fetch(prune: true)
      #   IndexV1.write          # derive_index_v1.rb
      #
      # The index wipe is gone by design, and the derivation is the interesting
      # part: `index-v1` is **derived from the `index-v2` the same run wrote**,
      # never crawled a second time, so the two published files cannot drift
      # apart. It declines when there is no v2 index to derive from, which leaves
      # a committed `index-v1.yaml` untouched instead of replacing it with an
      # empty one. See docs/adapters/ecma.md.
      #
      class Ecma < Adapter
        dataset "ecma"
        mode :passthrough
        # The fetcher takes no source name; this is the pipeline's name for the
        # one bulk source it crawls (the site's three publication sections).
        sources "ecma"
        pubid_flavor :Ecma
        item_class Relaton::Ecma::Item
        display "ECMA"
        source_url "https://www.ecma-international.org/publications-and-standards/"
        default_prefix "ECMA"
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
          require "relaton/ecma/data_fetcher"

          Relaton::Ecma::DataFetcher.fetch(record.raw["source"], **ctx.fetch_opts)
        end

        #
        # The legacy rows, one per `index-v2` row the run just wrote.
        #
        # @param ctx [Context]
        # @return [Array<Array(Hash, String)>, nil] nil when there is no v2
        #   index to derive from
        #
        def derive_v1_rows(ctx)
          rows = structured_index_rows(ctx)
          # Deriving from nothing is destructive, not merely useless: saving an
          # empty index would replace a published index-v1.yaml with `--- []`.
          return nil if rows.empty?

          rows.map { |row| [legacy_row_id(row[:id]), row[:file]] }
        end

        #
        # The index key of a record, carrying the components its printed id
        # omits.
        #
        # ECMA prints a bare `ECMA-100` on every edition of a standard, and the
        # same bare `ECMA-269` on every volume of it; the edition and the volume
        # live in the record's own `edition` and `extent` fields. So the parse
        # of the printed id is only half the key, and this is the other half —
        # a mirror of the flavor fetcher's own `Relaton::Ecma::DataFetcher#index_id`,
        # field for field, so the index this pipeline rebuilds and the one the
        # fetcher writes are the same index. Without it 809 rows collapse to 423:
        # every edition of a number files under that number's bare id.
        #
        # The parsed identifier is this row's own object (the IndexBuilder hands
        # each record a fresh parse), so setting the components on it cannot
        # reach the record or another row.
        #
        # @param pubid [Pubid::Ecma::Identifier] the printed designation, parsed
        # @param item [Relaton::Ecma::ItemData] the stored record
        # @return [Pubid::Ecma::Identifier] the index key of the record
        #
        def index_pubid(pubid, item)
          pubid.edition = item.edition.content if item.edition
          volume = volume_locality(item)
          pubid.volume = volume.reference_from if volume
          pubid
        end

        #
        # The record's volume, from the first `extent` locality typed `volume`.
        #
        # @param item [Relaton::Ecma::ItemData] the stored record
        # @return [Relaton::Bib::Locality, nil] the volume locality, if any
        #
        def volume_locality(item)
          item.extent.each do |extent|
            locality = extent.locality.find { |l| l.type == "volume" }
            return locality if locality
          end
          nil
        end

        #
        # The `index-v1` row id of one `index-v2` identifier.
        #
        # v1 splits what v2 renders into one string: the bare printed form is the
        # `id`, and the edition and the volume are keys beside it. Both render
        # flags have to be opted out of — `Pubid::Ecma::Identifier#to_s` includes
        # them by default, because the v2 index keys on a bare `to_s` and needs
        # them to tell edition-bearing rows apart. `.compact` is load-bearing: v1
        # omits an absent `ed`/`vol` entirely rather than storing a nil.
        #
        # @param pubid [Pubid::Ecma::Identifier] an `index-v2` row identifier
        # @return [Hash] the `index-v1` row id
        #
        def legacy_row_id(pubid)
          { id: pubid.to_s(with_edition: false, with_volume: false),
            ed: pubid.edition, vol: pubid.volume }.compact
        end
      end
    end
  end
end

# frozen_string_literal: true

module Relaton
  module Fetch
    module Adapters
      #
      # PLATEAU — the Japanese Ministry of Land, Infrastructure, Transport and
      # Tourism's 3D city model publications, as `relaton-data-plateau` publishes
      # them.
      #
      # A **wrapped** dataset with **two sources and one tree**: the handbooks and
      # the technical reports are two JSON documents on mlit.go.jp, and
      # `Relaton::Plateau::DataFetcher` writes both into the same `data/`. This
      # adapter declares what the dataset is, hands the fetcher today's options,
      # prunes the tree once after both sources, and owns the legacy index.
      #
      # What `crawler.rb` does today, kept exactly:
      #
      #   fetcher = Relaton::Plateau::DataFetcher.new('data', 'yaml')
      #   fetcher.prune = true
      #   fetcher.fetch 'plateau-handbooks'
      #   fetcher.fetch 'plateau-technical-reports'
      #   fetcher.prune_unwritten
      #   v1 = type.index.map { |r| { id: legacy_latin(r[:id]), file: r[:file] } }
      #
      # The one fetcher instance was the repository's way of saying "prune once,
      # after the last source": a fetcher told to prune per source would delete
      # every record the sources after it have not written yet. That is what
      # `prune_unwritten` declares here — the pipeline prunes the unwritten files
      # once, after both sources, and each source is fetched with `prune: false`
      # (see `Context#fetch_opts`). See docs/adapters/plateau.md.
      #
      class Plateau < Adapter
        dataset "plateau"
        mode :passthrough
        # The two MLIT libraries: the handbooks and the technical reports, each one
        # JSON document, both written into the same `data/`.
        sources "plateau-handbooks", "plateau-technical-reports"
        pubid_flavor :Plateau
        item_class Relaton::Plateau::Item
        display "PLATEAU"
        source_url "https://www.mlit.go.jp/plateau/libraries/"
        default_prefix "PLATEAU"
        index_name "index-v2"
        # Released relaton versions still read `index-v1.zip` from this branch, so
        # the run derives it from the `index-v2` it just wrote.
        derives_v1 true
        prune :guard
        # Both sources share one tree: the pipeline deletes what the run did not
        # write, once, after the last source.
        prune_unwritten true

        #
        # Fetch one library.
        #
        # @param record [Record] the synthetic record of one declared source
        # @param ctx [Context]
        # @return [Object] whatever the flavor's fetcher answers
        #
        def fetch(record, ctx)
          # `relaton` lazy-loads a flavor's fetcher: its processor requires the
          # file inside `fetch_data`, so nothing has loaded it by the time a
          # crawl gets here — and `relaton-fetch list`, which reads every
          # adapter's declarations, must not load ten crawlers to do it.
          require "relaton/plateau/data_fetcher"

          Relaton::Plateau::DataFetcher.fetch(record.raw["source"], **ctx.fetch_opts)
        end

        #
        # The legacy rows: one per structured row the run just wrote, in the
        # plain-string form released relaton versions expect.
        #
        # Derived from the `index-v2`, not crawled a second time, so the two
        # published files cannot drift apart. Answering `nil` **declines** when
        # there is no structured index to derive from — deriving from nothing would
        # replace a published `index-v1.yaml` with `--- []`.
        #
        # @param ctx [Context]
        # @return [Array<Array(String, String)>, nil] nil when there is no v2 index
        # @raise [Errors::IndexBuildError] an id matches neither legacy shape
        #
        def derive_v1_rows(ctx)
          rows = structured_index_rows(ctx)
          return nil if rows.empty?

          rows.map { |row| [legacy_latin(row[:id]), row[:file]] }
        end

        #
        # The `index-v1` row id a printed designation derives to — what the shared
        # examples check the published `index-v1` against.
        #
        # @param printed [String] a record's primary docidentifier
        # @return [String] the `index-v1` row id
        # @raise [Errors::IndexBuildError] the designation matches neither shape
        #
        def legacy_row_id_for(printed)
          legacy_latin(self.class.pubid_class.parse(printed.to_s))
        end

        private

        # A canonical pubid string back to the legacy plain string:
        # `PLATEAU Handbook #00 第5.0版 本編` becomes `PLATEAU Handbook #00 5.0 本編`
        # and a technical report gains the edition its canonical form omits.
        #
        # The optional volume label (本編 = main, 本編＋付録 = main + appendix) is
        # **kept**: MLIT lists edition 5.0 as both, so dropping it would merge two
        # legacy ids. An id that matches neither shape raises rather than leaking
        # canonical text into the plain-string index — if the corpus outgrows these
        # shapes, extend the mapping here.
        def legacy_latin(pubid)
          reference = pubid.to_s
          case reference
          when /\APLATEAU Handbook (#[\d-]+) 第([\d.]+)版( 本編(?:＋付録)?)?\z/
            "PLATEAU Handbook #{$1} #{$2}#{$3}"
          when /\APLATEAU Technical Report (#[\d-]+)\z/
            "PLATEAU Technical Report #{$1.tr('-', '_')} 1.0"
          else
            raise Errors::IndexBuildError,
                  "cannot map canonical id to legacy index-v1 form: #{reference.inspect}"
          end
        end
      end
    end
  end
end

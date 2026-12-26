# frozen_string_literal: true

require "date"

module Relaton
  module Fetch
    module Adapters
      #
      # BSI — the British Standards Institution's catalogue, as
      # `relaton-data-bsi` publishes it.
      #
      # A **ported** dataset (`mode :enumerable`): the repository's own
      # `BsiFetcher` (its `Catalog`, `Build` and `Indexer`) is this adapter now.
      #
      # What `crawler.rb` does today, kept exactly:
      #
      #   hits = BsiFetcher::Catalog.hits
      #   hits = hits.first(options[:limit]) if options[:limit]
      #   BsiFetcher::Build.run(store:, hits:, force: options[:force])
      #   BsiFetcher::Indexer.build(data_dir:, index_file: "index-v1.yaml",
      #                             index_v2_file: "index-v2.yaml")
      #
      # The Algolia walk is the enumeration, the hit mapping is `fetch`, and the
      # store, the pacing, the freshness rule and both indexes are the
      # pipeline's. `--force` and `--limit` are the uniform flags; `--reindex`
      # is the CLI's `index` command. The dataset declares no option of its
      # own.
      #
      # Four behaviours are load-bearing and are kept: a record whose stored
      # `fetched:` date already covers the hit's `updated_at` is **not mapped
      # again** (so the daily run rebuilds only what changed upstream); the
      # catalogue's printed-identifier decorations (the `SPC-` product-code
      # prefix of a shop publication, and the `LOOSELEAF`, `(A5 LAMINATED)`,
      # `- TC` suffixes) are **stripped** before the designator is parsed; a
      # designator the grammar cannot read **stays when the row is a standard**
      # and is reported, while a non-standard row with one (a marketing kit, a
      # publication) is **skipped**; and a designator that parses into another
      # flavor's identifier (a co-published ISO/IEC/CEN row) is **skipped in
      # index-v2** and kept in `index-v1`, because the structured index carries
      # `Pubid::Bsi` identifiers only. The crawl **never deletes**.
      #
      # See docs/adapters/bsi.md.
      #
      class Bsi < Adapter
        # The storefront every record's source link points at (the flavor's
        # `Relaton::Bsi::HitCollection::DOMAIN`).
        SHOP = "https://shop.bsigroup.com".freeze

        dataset "bsi"
        pubid_flavor :Bsi
        item_class Relaton::Bsi::Item
        display "BSI"
        source_url SHOP
        default_prefix "BSI"
        index_name "index-v2"
        # The repository publishes both flavours: `index-v1` is the printed
        # designation — co-published rows included — and `index-v2` the
        # structured Pubid::Bsi id.
        derives_v1 true
        # The repository's crawl never deletes: `Build` writes and updates, and
        # `Indexer` rebuilds both indexes over whatever `data/` holds. A
        # product that left the catalogue is a source's silence, not a
        # deletion.
        prune :none

        # The ported fetcher's modules, one file each and loaded on first use.
        autoload :Catalog, "relaton-fetch/adapters/bsi/catalog"
        autoload :Build, "relaton-fetch/adapters/bsi/build"

        #
        # Every catalogue record, one record each, in the walk's order.
        #
        # @param ctx [Context]
        # @return [Array<Record>]
        # @raise [Errors::UpstreamChanged] the CDN's answer is not a result page
        # @raise [Errors::UpstreamError] the CDN could not be read
        #
        def enumerate(ctx)
          Catalog.hits(ctx.http, logger: ctx.logger).map { |hit| record_for(hit) }
        end

        #
        # One hit, mapped onto the flavor model — or the stored record when the
        # hit is fresh.
        #
        # Answers `nil` for a hit the corpus does not keep: one with no
        # designator, or a non-standard row whose designator the grammar cannot
        # read. Counted as skipped, never as a failure.
        #
        # @param record [Record]
        # @param ctx [Context]
        # @return [Document, nil] nil to skip
        # @raise [Errors::UpstreamChanged] the hit could not be mapped
        #
        def fetch(record, ctx)
          hit = record.raw["hit"]
          designator = record.raw["designator"]
          if designator.nil? || designator.empty?
            ctx.logger.warn("skipping #{hit['handle']}: no designator")
            return nil
          end

          return fresh_document(record, ctx) if !ctx.options.force && fresh?(record, ctx)

          item = Build.item_for(hit, designator, logger: ctx.logger)
          return nil unless item

          Document.new(
            item: item,
            fetched_at: Date.today,
            source_url: record.url,
            # The row names the record by its designator; the file is the
            # catalogue's own handle, which is what the published corpus is
            # keyed on.
            provenance: { "record_id" => designator, "file_name" => hit["handle"] },
          )
        rescue Errors::Error
          raise
        rescue StandardError => e
          raise Errors::UpstreamChanged,
                "#{record.printed_id}: the catalogue row could not be mapped " \
                "(#{e.class}: #{e.message})"
        end

        #
        # The index key of a record is a `Pubid::Bsi` identifier or none: a
        # printed id that parses into another flavor's identifier (the
        # catalogue's co-published `ISO 9001:2015`, `IEC 60068-2-1:2007` rows)
        # is reported and left out of `index-v2`, exactly as the repository's
        # indexer skips it — the ISO/CEN canonical records live in their own
        # flavors' datasets. The callers handle a raise the way they handle a
        # parse miss: the record is kept, warned about, never indexed.
        #
        # A foreign publisher's designation (BSI resells ASTM, SAE, ISO, …) is
        # routed by its prefix **before** any parse: 85,062 of the 85,373
        # unindexed rows at the 2026-12-26 rebuild are these, so parsing each
        # one as a BSI identifier only buys 85k failing parses and a grammar
        # complaint about a row the grammar was never meant to read
        # (relaton-data-bsi#4).
        #
        # @param printed [String]
        # @return [Pubid::Bsi::Identifier]
        # @raise [Errors::Error] the designation is not a BSI identifier
        #
        def parse_pubid(printed)
          if Build.foreign_prefix?(printed)
            raise Errors::Error, "#{printed}: a foreign publisher's designation, not a BSI one"
          end

          pubid = super
          return pubid if pubid.is_a?(::Pubid::Bsi::Identifier)

          raise Errors::Error, "#{printed} parses as a #{pubid.class} identifier, not a BSI one"
        end

        # The repository's own file name: the catalogue handle.
        #
        # @param doc [Document]
        # @return [String]
        def file_name_for(doc)
          doc.provenance && doc.provenance["file_name"] || self.class.slug_for(doc.printed_id.to_s)
        end

        private

        # @param hit [Hash] a catalogue record
        # @return [Record]
        def record_for(hit)
          designator = Build.designator_of(hit)
          Record.new(
            # A hit with no designator is named by its handle so the pipeline
            # can count it as skipped; `fetch` answers nil for it.
            id: designator.nil? || designator.empty? ? hit["handle"] : designator,
            url: "#{SHOP}/products/#{hit['handle']}",
            # The catalogue's updated_at is the record's date; it is what
            # `--since` filters on.
            updated_at: hit["updated_at"],
            raw: { "hit" => hit, "designator" => designator },
          )
        end

        # A record whose stored `fetched:` date is on or after the hit's
        # catalogue `updated_at` is not mapped again, so a crawl resumes and
        # the daily run rebuilds only what changed upstream.
        def fresh?(record, ctx)
          name = record.raw["hit"]["handle"]
          return false unless ctx.store.exist?(name)

          fetched = Date.parse(ctx.store.load(name)&.dig("fetched").to_s)
          updated = Date.iso8601(record.raw["hit"]["updated_at"].to_s)
          fetched && updated && fetched >= updated
        rescue ArgumentError, TypeError
          false
        end

        # @return [Document] the stored record, as the pipeline hands it on
        def fresh_document(record, ctx)
          name = record.raw["hit"]["handle"]
          item = self.class.resolved_item_class.from_yaml(ctx.store.read(name))
          Document.new(
            item: item,
            fetched_at: Date.today,
            source_url: record.url,
            provenance: { "record_id" => record.raw["designator"], "file_name" => name },
          )
        end
      end
    end
  end
end

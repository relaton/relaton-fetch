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
      # publication) is **skipped**; and a designator BSI resells under its own
      # publisher's designation (ASTM, SAE, ISO, IEC, …) is **routed** to that
      # publisher's grammar and keyed in `index-v2` by the parsed foreign
      # identifier, so the standards BSI resells are found under their own
      # flavour's key as well (relaton-data-bsi#4). The crawl **never deletes**.
      #
      # See docs/adapters/bsi.md.
      #
      class Bsi < Adapter
        # The storefront every record's source link points at (the flavor's
        # `Relaton::Bsi::HitCollection::DOMAIN`).
        SHOP = "https://shop.bsigroup.com".freeze

        # The foreign publishers whose grammars a resold designation is routed
        # to when the BSI grammar refuses it (relaton-data-bsi#4), in the order
        # they are consulted. BSI resells these publishers' standards under the
        # publisher's own designation (`ASTM D5585 - 21`, `SAE AS 5652A:2025`,
        # `ISO 17097:2024`, `IEC 62629-1-2:2021`, `EN 13306:2016`, …), which is
        # not a BSI identifier: keying the row on the foreign pubid keeps the
        # record in the BSI dataset while filing it where a query for that
        # standard will look.
        # …). `Csa` joins the list for the CSA-led dual designations the
        # catalogue prints (`CSA B44.1-11/ASME A17.5:2011`), whose parse the
        # CSA flavour delegates to the ASME canonical.
        FOREIGN_FLAVORS = %i[Astm Sae Asme Csa Api Aami Ul Iso Iec CenCenelec Ansi].freeze

        dataset "bsi"
        pubid_flavor :Bsi
        # The rows mix flavours — a BSI identifier for BSI's own documents, the
        # foreign publisher's for a resold designation — so the index is built
        # with the base class, which deserializes a row hash across flavours by
        # its `_type` (the NISO pattern). Declaring `Pubid::Bsi` here would
        # make the index writer's ordering check skip the root-number sort
        # whenever the first row happened to be a foreign one.
        pubid_class ::Pubid::Identifier
        item_class Relaton::Bsi::Item
        display "BSI"
        source_url SHOP
        default_prefix "BSI"
        index_name "index-v2"
        # The repository publishes both flavours: `index-v1` is the printed
        # designation — every row, resold rows under the BSI spelling
        # included — and `index-v2` the structured identifier (the foreign
        # publisher's, for a resold designation).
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
        # The index key of a record: a `Pubid::Bsi` identifier for BSI's own
        # designations, the foreign publisher's identifier for a designation
        # BSI resells.
        #
        # **BSI's own.** A BSI designation (`BS EN ISO 9001:2015`,
        # `BS 7671:2018+A1:2020`, `PAS 24:2016`) is keyed in `index-v2` by its
        # `Pubid::Bsi` parse, as it always was. The BSI spelling is its own
        # identifier and stays the structured key — the reseller forms BSI
        # prints (`BS EN ISO …`, `BS ISO …`) match through it.
        #
        # **Resold designations.** BSI resells other publishers' standards under
        # the publisher's own designation — `ASTM D5585 - 21`,
        # `SAE AS 5652A:2025`, `ISO 17097:2024`, `IEC 62629-1-2:2021`,
        # `EN 13306:2016` — which is not a BSI identifier (85,413 of the
        # 189,523 records at the 2026-12-26 rebuild were unindexed; 99.6% of
        # them resold designations). The designation is routed
        # to the publisher's grammar ({FOREIGN_FLAVORS}, in the declared order)
        # and the row is keyed by **that** pubid, pointing at the BSI record's
        # file, so a lookup for the standard finds the BSI realisation beside
        # the publisher's own record (relaton-data-bsi#4). The stored record's
        # docidentifier is never touched — the record stays BSI's.
        #
        # A designation the BSI grammar reads as another flavour's identifier
        # (the catalogue's co-published `ISO 9001:2015`, `CWA 15455:2005` rows)
        # is routed the same way: the foreign parse is the key.
        #
        # A designation no grammar reads (`BSI Shade gauge`, `BSI Unknown
        # Product`) raises: the callers handle a raise the way they handle a
        # parse miss — the record is kept, warned about, left out of
        # `index-v2`, and stays in `index-v1` under its printed spelling.
        # Curated catalogue products (Relaton::Bsi::INDEX_EXCEPTIONS) are
        # skipped from index-v2 without being listed as unindexed.
        #
        # @param printed [String]
        # @return [Pubid::Identifier] a `Pubid::Bsi` identifier, or the foreign
        #   publisher's identifier for a resold designation
        # @raise [Errors::Error] no grammar reads the designation
        #
        def parse_pubid(printed)
          text = printed.to_s
          pubid = bsi_pubid(text) || foreign_pubid(text)
          return pubid if pubid

          raise Errors::Error, "#{text}: not a BSI identifier, and no reseller " \
                               "grammar reads it"
        end

        # Curated catalogue products BSI sells that are not standard
        # designations (owner-approved special-case policy, pubid-grammar#226;
        # Relaton::Bsi::INDEX_EXCEPTIONS): left out of index-v2 without being
        # listed as unindexed, and still carried by index-v1 under the
        # printed designation.
        #
        # @param printed [String]
        # @return [Boolean]
        def index_exception?(printed)
          return false unless defined?(::Relaton::Bsi::INDEX_EXCEPTIONS)

          ::Relaton::Bsi::INDEX_EXCEPTIONS.include?(printed.to_s)
        end

        # The repository's own file name: the catalogue handle.
        #
        # @param doc [Document]
        # @return [String]
        def file_name_for(doc)
          doc.provenance && doc.provenance["file_name"] || self.class.slug_for(doc.printed_id.to_s)
        end

        private

        # The BSI grammar's own read of a printed designation, or nil when it
        # has none: a foreign publisher's leading prefix never reaches the
        # grammar (the 85k resold rows bought nothing but failing parses before
        # the prefix routing, relaton-data-bsi#4), and a parse that lands in
        # another flavour's identifier is not a BSI key — {#foreign_pubid}
        # routes those through the declared order instead.
        #
        # @param printed [String]
        # @return [Pubid::Bsi::Identifier, nil]
        #
        def bsi_pubid(printed)
          return if Build.foreign_prefix?(printed)

          pubid = ::Pubid::Bsi::Identifier.parse(printed)
          pubid if pubid.is_a?(::Pubid::Bsi::Identifier)
        rescue ::Pubid::Errors::Error, ArgumentError, TypeError
          nil
        end

        #
        # The first reseller grammar that reads `printed`, in the declared
        # order ({FOREIGN_FLAVORS}).
        #
        # The grammars whose declared prefixes claim the designation are
        # consulted first, the rest afterwards: a co-published designation
        # (`ISO/IEC 27001:2013`) is claimed by two grammars and the declared
        # order still decides between them, while a designation no prefix table
        # names (`IWA 26:2017`) keeps the full walk. A grammar that reads the
        # string answers its identifier; one that cannot is skipped, exactly as
        # a caller of `Pubid.parse` skips it — only a parse failure means "not
        # this grammar's identifier".
        #
        # @param printed [String]
        # @return [Pubid::Identifier, nil] nil when no grammar reads it
        #
        def foreign_pubid(printed)
          claimed = FOREIGN_FLAVORS.select { |flavor| prefix_claims?(flavor, printed) }
          (claimed + (FOREIGN_FLAVORS - claimed)).each do |flavor|
            pubid = flavor_pubid(flavor, printed)
            return pubid if pubid
          end
          nil
        end

        # @param flavor [Symbol] a `Pubid` flavor module
        # @param printed [String]
        # @return [Pubid::Identifier, nil] its parse, or nil when it cannot
        #   read the designation
        def flavor_pubid(flavor, printed)
          ::Pubid.const_get(flavor)::Identifier.parse(printed)
        rescue ::Pubid::Errors::Error, ArgumentError, TypeError
          nil
        end

        # Whether one of a flavor's declared prefixes leads `printed` at a token
        # boundary — the same rule `Pubid.parse` prunes its own dispatch with.
        #
        # @param flavor [Symbol]
        # @param printed [String]
        # @return [Boolean]
        def prefix_claims?(flavor, printed)
          ::Pubid.const_get(flavor).prefixes.any? { |prefix| ::Pubid.prefix_match?(printed, prefix) }
        end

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
        #
        # The stored record's primary docidentifier must also name the row's
        # current designator: a record stored by an earlier crawl or grammar
        # can carry an old spelling (`EP 210` stored as `BS 210`, `BS EN
        # 61526:2007` stored as `BS EN IEC 61526:2007`), and returning it
        # makes validation reject the same row on every crawl without ever
        # re-mapping it (relaton-fetch#62).
        def fresh?(record, ctx)
          name = record.raw["hit"]["handle"]
          return false unless ctx.store.exist?(name)

          stored = ctx.store.load(name)
          return false unless stored_designation_matches?(stored, record)

          fetched = Date.parse(stored&.dig("fetched").to_s)
          updated = Date.iso8601(record.raw["hit"]["updated_at"].to_s)
          fetched && updated && fetched >= updated
        rescue ArgumentError, TypeError
          false
        end

        # Whether the stored record's primary docidentifier names the row's
        # current designator — the same designation, spelling variants and
        # canonical renders included ({Adapter#same_designation?}).
        #
        # @param stored [Hash, nil] the stored record's YAML, as {Store#load} reads it
        # @param record [Record]
        # @return [Boolean]
        def stored_designation_matches?(stored, record)
          docids = Array(stored && stored["docidentifier"])
          entry = docids.find { |d| d.is_a?(Hash) && d["primary"] } || docids.first
          content = entry.is_a?(Hash) ? entry["content"] : entry
          return false if content.nil?

          same_designation?(content.to_s, record.raw["designator"].to_s)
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

# frozen_string_literal: true

require "date"

module Relaton
  module Fetch
    module Adapters
      class Bsi < Adapter
        #
        # Maps Algolia catalogue hits onto `Relaton::Bsi::ItemData` records, one
        # file per hit handle. The field mapping mirrors
        # `Relaton::Bsi::Scraper` — the live flavor's item builder — for every
        # field the Algolia catalogue carries: docidentifier, titles
        # (intro/main/part split), published date, status, publisher, ICS,
        # doctype, structured identifier, source link, London place. The
        # Scraper's GraphQL-only enrichment (abstract, committee contributor,
        # ISBN docid) has no catalogue counterpart and is absent here; the
        # catalogue walk costs no Shopify request per product.
        #
        module Build
          # Product rows whose product_type is one of these stay in the corpus
          # even when their designator defeats the pubid grammar (e.g. the
          # catalogue's `SAE AS 5652A:2025` rows): a standard without a
          # parseable id is a grammar gap to report, not a record to drop.
          # Anything else without a parseable designator (publications,
          # marketing kits) is not a standard and does not belong in the corpus.
          STANDARD_TYPES = %w[standard fast-track-standard].freeze

          # The designator suffixes the catalogue prints and the flavor's
          # HitCollection strips off the code it parses: LOOSELEAF, the
          # A5 LAMINATED binding, and the technical-change marker.
          DESIGNATOR_SUFFIX = /\s?(?:LOOSELEAF|\(A5 LAMINATED\)|-\s?TC$)/.freeze

          # The storefront prefixes a shop publication's product code with
          # `SPC-` (`SPC-BS EN ISO 13485 Expert Commentary`, since December
          # 2026). It is not part of the designation, the grammar cannot read
          # it, and HitCollection strips it too (relaton-bsi#22).
          PRODUCT_CODE_PREFIX = /\ASPC\s?-\s?/.freeze

          # The BSI organization record shared by every record's publisher and
          # copyright owner (the Scraper's bsi_org).
          BSI_ORG = Relaton::Bib::Organization.new(
            abbreviation: Relaton::Bib::LocalizedString.new(content: "BSI", language: "en", script: "Latn"),
            name: [Relaton::Bib::TypedLocalizedString.new(
                     content: "British Standards Institution", language: "en", script: "Latn",
                   )],
            uri: [Relaton::Bib::Uri.new(content: "https://www.bsigroup.com/")],
          ).freeze

          module_function

          # The catalogue's designator for a record: the Scraper reads
          # `meta.global.primaryDesignator`, a per-variant list whose first
          # entry the flavor's HitCollection takes. HitCollection also strips
          # the catalogue's non-identifier suffixes off the code it parses; the
          # same cleanup runs here, or every technical-change row would defeat
          # the grammar.
          #
          # @param hit [Hash] a catalogue record
          # @return [String, nil]
          def designator_of(hit)
            code = Array(hit.dig("meta", "global", "primaryDesignator")).first
            code&.sub(PRODUCT_CODE_PREFIX, "")&.sub(DESIGNATOR_SUFFIX, "")
          end

          #
          # The record for one hit.
          #
          # @param hit [Hash] a catalogue record
          # @param designator [String] its printed designator, cleaned
          # @param logger [Logger, nil] the skip and keep decisions
          # @return [Relaton::Bsi::ItemData, nil] nil when the hit is not a
          #   standard the corpus keeps
          #
          def item_for(hit, designator, logger: nil)
            parsed = parse(designator)
            if parsed.nil? && !STANDARD_TYPES.include?(hit["product_type"])
              logger&.warn("skipping #{hit['handle']}: unparseable designator " \
                           "#{designator.inspect}, product_type #{hit['product_type'].inspect}")
              return nil
            end
            if parsed.nil?
              logger&.warn("keeping #{hit['handle']}: unparseable designator " \
                           "#{designator.inspect}, standard row")
            end

            build_item(hit, designator)
          end

          # @param designator [String]
          # @return [Pubid::Identifier, nil] nil when the grammar cannot read it
          def parse(designator)
            Relaton::Bsi::Bibliography.parse(designator)
          rescue Pubid::Errors::Error, TypeError
            nil
          end

          # The Scraper's mapping, hit-only. Mirrors Scraper.parse_page minus
          # the GraphQL data argument: no abstract, no committee contributor,
          # no ISBN docid.
          #
          # @param hit [Hash]
          # @param designator [String]
          # @return [Relaton::Bsi::ItemData]
          #
          def build_item(hit, designator)
            item = Relaton::Bsi::ItemData.new(
              fetched: Date.today.to_s,
              type: "standard",
              docidentifier: [Relaton::Bsi::Docidentifier.new(type: "BSI", content: designator, primary: true)],
              docnumber: designator[/\d+/].to_s,
              language: ["en"],
              script: ["Latn"],
              title: fetch_titles(hit["title"]),
              status: fetch_status(hit.dig("meta", "global", "status")),
              date: fetch_dates(hit),
              contributor: [contributor_publisher(hit)],
              copyright: fetch_copyright(hit),
              source: [Relaton::Bib::Uri.new(
                type: "src", content: "#{Bsi::SHOP}/products/#{hit['handle']}",
              )],
              place: [Relaton::Bib::Place.new(city: "London")],
              ext: fetch_ext(hit, designator),
            )
            item.create_id
            item
          end

          # Scraper#fetch_titles: the catalogue title splits on " - "/" — " into
          # intro/main/part, and the whole string is kept as the main title.
          def fetch_titles(title)
            titles = split_title(title).map do |t|
              Relaton::Bib::Title.new(**t, language: "en", script: "Latn")
            end
            titles << Relaton::Bib::Title.new(type: "main", content: title, language: "en", script: "Latn")
          end

          def split_title(title)
            titles = title.split(/\s(?:-|—)\s/)
            case titles.size
            when 0, 1 then [{ type: "title-main", content: titles.first }]
            else intro_or_part(titles)
            end
          end

          def intro_or_part(titles)
            parts = [{ type: "title-intro", content: titles[0] }, { type: "title-main", content: titles[1] }]
            rest = titles.slice(2..)
            parts << { type: "title-part", content: rest.join(" -- ") } if rest&.any?
            parts
          end

          def fetch_status(status)
            return unless status

            stage = Relaton::Bib::Status::Stage.new(content: status)
            Relaton::Bib::Status.new(stage: stage)
          end

          def fetch_dates(hit)
            published = hit.dig("meta", "global", "publishedDate")
            published ? [Relaton::Bib::Date.new(type: "published", from: published)] : []
          end

          # Scraper#fetch_contributors with no GraphQL committee: the publisher
          # alone. The publisher is the hit's own (BSI, or an adopted-from
          # publisher such as ASTM/ISO on the catalogue's co-published rows).
          def contributor_publisher(hit)
            role = Relaton::Bib::Contributor::Role.new(type: "publisher")
            Relaton::Bib::Contributor.new(role: [role], organization: owner_entity(hit))
          end

          def fetch_copyright(hit)
            owner = Relaton::Bib::ContributionInfo.new(organization: owner_entity(hit))
            date = hit.dig("meta", "global", "publishedDate")
            from = date ? Date.parse(date).year.to_s : Date.today.year.to_s
            [Relaton::Bib::Copyright.new(owner: [owner], from: from)]
          end

          def owner_entity(hit)
            publisher = hit.dig("meta", "global", "publisher")
            case publisher
            when "BSI", nil, "" then BSI_ORG
            else
              name = Relaton::Bib::TypedLocalizedString.new(content: publisher)
              Relaton::Bib::Organization.new(name: [name])
            end
          end

          def fetch_ext(hit, designator)
            Relaton::Bsi::Ext.new(
              doctype: Relaton::Bsi::Doctype.new(content: doctype(hit, designator)),
              flavor: "bsi",
              ics: fetch_ics(hit.dig("meta", "global", "icsCodesAlgoliaStringArray") || []),
              structuredidentifier: fetch_structuredid(designator),
            )
          end

          # Scraper#doctype's special cases ride the designator, the product
          # row's own type otherwise.
          def doctype(hit, designator)
            case designator
            when /(^|\s)Flex\s/ then "flex-standard"
            when /(^|\s)PAS\s/ then "publicly-available-specification"
            else hit["product_type"]
            end
          end

          # The catalogue's ICS strings are "code description" pairs; the
          # Scraper's Isoics.fetch would re-resolve the description per code.
          def fetch_ics(ics)
            ics.map do |s|
              code, text = s.to_s.split(" ", 2)
              Relaton::Bib::ICS.new(code: code, text: text)
            end
          end

          def fetch_structuredid(designator)
            content, origyr = designator.split(":")
            project_number = Relaton::Iso::ProjectNumber.new(content: content, origyr: origyr)
            Relaton::Iso::StructuredIdentifier.new(project_number: project_number)
          end
        end
      end
    end
  end
end

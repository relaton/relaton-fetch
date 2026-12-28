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

          # The catalogue also prints the shop's **product form** after the
          # designation — `(CD-ROM)`, `(Pack of 10 laminated)`, `CD-ROM`,
          # `Series Kit`, `- SET`, `Version 1`. It is a product attribute, not
          # part of the designation, and with it the grammar cannot read rows
          # whose designation is otherwise plain: an extended, case-insensitive,
          # repeated cleanup recovers 81 of the 109 BS-family rows pubid 2.0.98
          # cannot index (relaton-data-bsi#4).
          #
          # A parenthesised **language** (`(Spanish)`) is not a product form —
          # the grammar models it as `translation_lang` — and a `(R2002)`
          # reaffirmation or a `(2R)` revision is a grammar face: both stay.
          FORM_PAREN = /
            \s*\(
              (?!\s*(?:Spanish|French|German|Russian|Chinese)\s*\))
              (?:CD[\s-]?ROM(?:\s*\+\s*PDF)?|CDROM|CAD\ files|Paperback|Hard\s?[Cc]opy
                 |USA\ Edition|Pack\ of\ \d+(?:\s+laminated)?|A5\ [A-Za-z0-9\ ]+
                 |pocket\ book\ a6|UPDATED\ POCKET\ BOOK\ A6|Laminated
                 |large\ print(?:\ version)?|Edition\ \d+|EDTN\ \d+|AMD\ \d+
                 |PDF(?:\s+format)?|A5\ PK\d+|AS\ (?:ISO|BS)[^)]*)
            \)\s*\z/xi.freeze
          FORM_WORD = /
            \s+(?:-\s+)?(?:CD[\s-]?ROM(?:\s*\(Format\))?|CDROM|Digital|Hardcopy|Hard\s?Copy|Handbook
                   |Large\ Print|Audio\ format|Easyread\ Format|Students?\ Edition
                   |User\ Desktop\ Version|HEALTH\ SAFETY\ ELECTRONIC\ BOOK|Series\ Kit
                   |Combined\ IAM|Grey\ Colour\ Scales|Colour\ Scale|&?\ Revised\ NA
                   |Series\ Part\ [\d-]+|GERMAN|WELSH\ TRANSLATION|Congolese\ French|Series)
            \s*\z/xi.freeze
          FORM_SET = /\s*,?\s*-?\s*SET\s*\z/i.freeze
          VERSION_NUMBER = /\s+Version\s+(\d+)\s*\z/i.freeze

          # The publishers BSI resells under their own designations. A row whose
          # designator starts with one of these never reaches `Pubid::Bsi`: at
          # the 2026-12-26 rebuild 85,062 of the 85,373 unindexed rows are these
          # (99.6% — ASTM 38,148, ISO 31,5xx, SAE 10,244, ASME 1,557, API 1,215,
          # IEC 1,290, the AAMI family ~300, …), and parsing each one as a BSI
          # identifier is 85k failing parses per build and a grammar complaint
          # that says nothing about the row (relaton-data-bsi#4).
          FOREIGN_PREFIXES = %w[ASTM ISO SAE ASME API IEC ANSI AAMI CSA CEN CENELEC CLC IEEE EN].freeze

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
          # the grammar. The product-form tails the catalogue prints after the
          # designation ({FORM_PAREN}, {FORM_WORD}, {FORM_SET}, {VERSION_NUMBER})
          # are stripped as well, repeatedly — a row can carry two of them
          # (`(Spanish) (Paperback)`).
          #
          # @param hit [Hash] a catalogue record
          # @return [String, nil]
          def designator_of(hit)
            code = Array(hit.dig("meta", "global", "primaryDesignator")).first
            return code if code.nil?

            code = code.sub(PRODUCT_CODE_PREFIX, "").sub(DESIGNATOR_SUFFIX, "")
            loop do
              before = code
              code = code.sub(FORM_PAREN, "").sub(FORM_WORD, "").sub(FORM_SET, "")
              code = code.sub(VERSION_NUMBER) { " v#{Regexp.last_match(1)}" }
              break if code == before
            end
            code.strip
          end

          # Whether a designator is a foreign publisher's, by its leading
          # prefix: `ASTM D4175 - 23a`, `ISO/IEC 27001:2013`, `SAE AS 5652A:2025`.
          # `ISO/IEC/IEEE` and `ANSI/AAMI/ISO` are matched on the first token.
          #
          # @param designator [String]
          # @return [Boolean]
          def foreign_prefix?(designator)
            first = designator.to_s.strip.split(/\s+/).first.to_s
            FOREIGN_PREFIXES.any? { |prefix| first == prefix || first.start_with?("#{prefix}/") }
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

# frozen_string_literal: true

require "date"

# The flavor's designation and parser: the adapter maps a catalogue product
# through them (relaton lazy-loads a flavor, and naming these constants is what
# loads them).
require "relaton/asme"

module Relaton
  module Fetch
    module Adapters
      #
      # ASME — the American Society of Mechanical Engineers' codes and standards,
      # as `relaton-data-asme` publishes them.
      #
      # A **native catalogue** dataset (`mode :enumerable`): ASME publishes its
      # catalogue at `https://www.asme.org/api/products?productLine=Books&page=N`
      # — 1,286 products in 52 pages of 25 at the 2026-12-26 count, of which
      # **678 are codes and standards** (`ProductLine: "Codes-Standards"`); the
      # 608 ASME Press books beside them carry no designator and are skipped.
      #
      # A product carries every edition it still sells on one record, and every
      # edition is its own document, so 678 products expand to 1,162 records:
      # enumeration yields one record per product × edition.
      #
      # Crossref is not a source here: ASME's prefix `10.1115` holds 274k works of
      # which 17 are standards, the rest journal and conference papers. See
      # docs/adapters/asme.md.
      #
      class Asme < Adapter
        # The catalogue's own query: `productLine=Books` is the whole catalogue,
        # the codes and the ASME Press books alike.
        CATALOGUE = "https://www.asme.org/api/products".freeze
        PRODUCT_LINE = "Books".freeze
        # The product line a code or standard carries; everything else in the
        # catalogue is an ASME Press book with no designator.
        CODES = "Codes-Standards".freeze
        PER_PAGE = 25

        dataset "asme"
        pubid_flavor :Asme
        item_class Relaton::Asme::Item
        display "ASME"
        source_url CATALOGUE
        default_prefix "ASME"
        index_name "index-v2"
        # The repository publishes **no legacy index**: it postdates the pubid
        # migration, so no released consumer reads an `index-v1` from it.
        derives_v1 false
        prune :guard

        # @param ctx [Context]
        # @return [Array<Record>] one record per code, per edition
        # @raise [Errors::UpstreamChanged] a page that carries no results
        # @raise [Errors::UpstreamError] the catalogue could not be read
        def enumerate(ctx)
          each_page(ctx).flat_map { |page| edition_records(page, ctx) }
        end

        # @param record [Record]
        # @param ctx [Context]
        # @return [Document]
        # @raise [Errors::UpstreamChanged] the product could not be mapped
        def fetch(record, ctx)
          Document.new(
            item: Relaton::Asme::Parser.parse(record.raw["product"], record.raw["year"]),
            fetched_at: Date.today,
            source_url: record.url,
            provenance: { "record_id" => record.printed_id,
                          "product_key" => record.raw["product"]["ProductCode"] },
          )
        rescue Errors::Error
          raise
        rescue StandardError => e
          raise Errors::UpstreamChanged,
                "#{record.printed_id}: the catalogue row could not be mapped " \
                "(#{e.class}: #{e.message})"
        end

        private

        # Every page of the catalogue, one request a second through the crawl's
        # own agent. The first page states how many there are.
        #
        # @param ctx [Context]
        # @return [Array<Hash>] each page's `results`
        # @raise [Errors::UpstreamChanged] an answer with no results list
        def each_page(ctx)
          [].tap do |pages|
            page = 1
            loop do
              body = JSON.parse(ctx.http.get(page_url(page)).body.to_s)
              results = body["results"]
              unless results.is_a?(Array)
                raise Errors::UpstreamChanged,
                      "#{page_url(page)}: the answer carries no results list"
              end

              pages << results
              page += 1
              break if page > body["pages"].to_i
            end
          end
        end

        # @param page [Integer]
        # @return [URI]
        def page_url(page)
          uri = URI(CATALOGUE)
          uri.query = URI.encode_www_form(productLine: PRODUCT_LINE, page: page)
          uri
        end

        # One record per edition of a code: an ASME Press book in the catalogue
        # carries no designator and is skipped, not failed.
        #
        # @param products [Array<Hash>] one page's `results`
        # @param ctx [Context]
        # @return [Array<Record>]
        def edition_records(products, ctx)
          products.filter_map do |product|
            designation = Relaton::Asme::Designation.primary_of(
              product["WebsiteProductGrouping"],
            )
            unless designation && product["ProductLine"] == CODES
              ctx.logger.info("skipping #{product['ProductCode']}: not a code or standard")
              next nil
            end

            Array(product.dig("WebsiteProductGrouping", "Editions")).map do |year|
              record_for(product, designation, year.to_s)
            end
          end.flatten
        end

        # @param product [Hash] a catalogue product
        # @param designation [String] its printed designator
        # @param year [String] one of its editions
        # @return [Record]
        def record_for(product, designation, year)
          printed = Relaton::Asme::Designation.for(designation, year).canonical
          Record.new(
            id: printed,
            url: "#{Relaton::Asme::Parser::SITE}#{product['ProductURL']}",
            raw: { "product" => product, "year" => year },
          )
        end
      end
    end
  end
end

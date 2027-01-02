# frozen_string_literal: true

require "relaton/core"
require "net/http"
require "relaton/json"
require "relaton/nema"
require_relative "core"

module Relaton
  module Fetch
    module Fetchers
      class Nema < Core
        SOURCES = %w[nema-store].freeze
        API_URL = "https://commerce.makeitelectric.store/store/products".freeze
        # The storefront's publishable key: public (it ships in the page code)
        # and authorises reads of the public catalogue only.
        API_KEY = ENV.fetch(
          "NEMA_STORE_API_KEY",
          "pk_825395d213083664999279c8ff7fa640b5078d1038e2ef32e742f57a82869967",
        ).freeze
        SITE = "https://www.makeitelectric.store/us/view-details/".freeze
        PAGE_SIZE = 100
        # One request a second is polite to the storefront.
        GAP = 1
        ATTEMPTS = 5
        RETRY_CODES = %w[429 500 502 503 504].freeze
        FIELDS = "id,handle,title,subtitle,description,status," \
                 "created_at,updated_at,*standards_product,*variants"

        def fetch(source = nil)
          unless SOURCES.include? source
            raise ArgumentError,
                  "Unknown source `#{source}`, expected one of #{SOURCES}"
          end

          @newest = {}
          each_page { |items| items.each { |product| parse_product product } }
          index.save
          report_errors
        end

        def index
          @index ||= Relaton::Index.find_or_create(
            :nema, file: "#{Relaton::Nema::INDEXFILE}.yaml",
                   pubid_class: ::Pubid::Nema::Identifier
          )
        end

        def log_error(msg)
          Relaton::Nema::Util.error msg
        end

        private

        def each_page
          offset = 0
          loop do
            page = get_page(offset)
            items = page["products"] || []
            break if items.empty?

            yield items
            offset += items.length
            count = page["count"].to_i
            break if count.positive? ? offset >= count : items.length < PAGE_SIZE
          end
        end

        #
        # One page of the offset walk. A throttle or a server error is retried
        # with a growing wait; anything else, or a page that keeps failing,
        # stops the crawl, because a partial crawl would publish a partial
        # index.
        #
        # @param offset [Integer]
        # @return [Hash] the parsed response
        #
        def get_page(offset) # rubocop:disable Metrics/MethodLength
          uri = page_uri offset
          ATTEMPTS.times do |n|
            pacer.wait
            resp, failure = attempt uri
            return Relaton::Json.parse_external(resp.body) if resp&.code == "200"
            if resp && !RETRY_CODES.include?(resp.code)
              raise Relaton::RequestError, "NEMA store HTTP #{resp.code} for #{uri}"
            end

            break if n == ATTEMPTS - 1

            Relaton::Nema::Util.warn "NEMA store #{failure || "HTTP #{resp.code}"}, " \
                      "retry #{n + 1} of #{ATTEMPTS - 1}"
            sleep backoff(n + 1)
          end
          raise Relaton::RequestError,
                "NEMA store keeps failing for #{uri} after #{ATTEMPTS} attempts"
        end

        def attempt(uri)
          [http_get(uri), nil]
        rescue *Relaton::Nema::Bibliography::NET_ERRORS => e
          [nil, "#{e.class}: #{e.message}"]
        end

        def page_uri(offset)
          uri = URI API_URL
          uri.query = URI.encode_www_form(limit: PAGE_SIZE, offset: offset,
                                          fields: FIELDS)
          uri
        end

        def http_get(uri)
          Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == "https",
                                              open_timeout: 30,
                                              read_timeout: 120) do |http|
            req = Net::HTTP::Get.new uri.request_uri
            req["x-publishable-api-key"] = API_KEY
            req["User-Agent"] = "relaton-nema"
            req["Accept"] = "application/json"
            http.request req
          end
        end

        def backoff(num)
          num * 2
        end

        def pacer
          @pacer ||= Relaton::Core::Pacer.new(gap: GAP)
        end

        #
        # Write one NEMA store product and index it.
        #
        # @param product [Hash] a store product
        #
        def parse_product(product)
          code = Relaton::Nema::Designation.new product["subtitle"]
          item = to_item product, code
          file = write_unique code.printed, serialize(item)
          add_to_index code, product, file
        end

        #
        # The `Relaton::Bib::ItemData` for the store product: the designation
        # (the subtitle the store prints) as its primary identifier, the
        # title, the publication date and status, the pages and file size of
        # the PDF variant, the store page URL and the product id as sources,
        # and `ext` doctype `standard`, flavor `nema`.
        #
        # Only factual bibliographic metadata is copied: no abstract, and no
        # fetch date (a daily crawl must leave an unchanged record byte for
        # byte). `Relaton::Nema::Bibliography#fetch_doc` sets `fetched` on reading.
        #
        # @return [Relaton::Nema::ItemData]
        #
        def to_item(product, code) # rubocop:disable Metrics/MethodLength
          std = product["standards_product"] || {}
          bib = Bib::ItemData.new(
            type: "standard",
            docidentifier: [
              Bib::Docidentifier.new(type: code.docid_type,
                                     content: code.printed, primary: true),
            ],
            title: title_of(product),
            source: source_of(product),
            date: date_of(std),
            contributor: contributor,
            language: ["en"],
            script: ["Latn"],
            status: status_of(std),
            size: size_of(product),
            ext: Bib::Ext.new(
              doctype: Bib::Doctype.new(content: "standard"), flavor: "nema"
            ),
          )
          Relaton::Nema::Item.from_yaml Bib::Item.to_yaml(bib)
        end

        def title_of(product)
          title = product["title"].to_s.strip
          title.empty? ? [] : Bib::Title.from_string(title, "en", "Latn")
        end

        def source_of(product)
          source = [Bib::Uri.new(type: "src", content: url_of(product))]
          if (id = product["id"])
            source << Bib::Uri.new(type: "product_id", content: id.to_s)
          end
          source
        end

        def url_of(product)
          "#{SITE}#{product['handle']}"
        end

        def date_of(std)
          on = std["publicationDate"].to_s.strip
          on.empty? ? [] : [Bib::Date.new(type: "published", at: on)]
        end

        def contributor
          org = Bib::Organization.new(
            name: [Bib::TypedLocalizedString.new(
              content: "National Electrical Manufacturers Association",
              language: "en", script: "Latn",
            )],
            abbreviation: Bib::LocalizedString.new(content: "NEMA"),
          )
          [Bib::Contributor.new(
            organization: org,
            role: [Bib::Contributor::Role.new(type: "publisher")],
          )]
        end

        def status_of(std)
          status = std["productStatus"].to_s.strip
          status.empty? ? nil : Bib::Status.new(
            stage: Bib::Status::Stage.new(content: status)
          )
        end

        # The PDF variant's page count, file size and format, where the store
        # states them.
        def size_of(product)
          meta = variant_metadata product
          values = []
          values << Bib::Size::Value.new(type: "pages",
                                         content: meta["pageCount"].to_s) if meta["pageCount"]
          values << Bib::Size::Value.new(type: "fileSize",
                                         content: meta["fileSize"].to_s) if meta["fileSize"]
          values << Bib::Size::Value.new(type: "format",
                                         content: meta["fileFormat"].to_s) if meta["fileFormat"]
          values.empty? ? nil : Bib::Size.new(value: values)
        end

        def variant_metadata(product)
          variants = product["variants"]
          return {} unless variants.is_a?(Array)

          pdf = variants.find do |variant|
            variant.dig("metadata", "fileFormat").to_s.casecmp?("PDF")
          end || variants.first
          pdf&.dig("metadata") || {}
        end

        #
        # Index the publication under its designation, or record why it cannot
        # be. An id pubid cannot read is recorded in `@errors` and the row is
        # skipped: `Relaton::Index` rejects the WHOLE index when one row fails
        # to deserialize. The data file is already written, so the document is
        # unindexed, never lost.
        #
        def add_to_index(code, product, file)
          pubid = code.pubid
          unless pubid
            @errors[code.printed] =
              "Unparseable NEMA designation `#{code.printed}` " \
              "was not indexed (#{file})"
            return
          end

          key = pubid.to_s
          stamp = [product.dig("standards_product", "publicationDate").to_s,
                   product["id"].to_s]
          return if @newest[key] && (@newest[key] <=> stamp) >= 0

          @newest[key] = stamp
          index.add_or_update pubid, file
        end

        def to_yaml(bib) = bib.to_yaml
        def to_xml(bib) = Relaton::Nema::Bibdata.to_xml(bib)
        def to_bibxml(bib) = bib.to_rfcxml
      end
    end
  end
end

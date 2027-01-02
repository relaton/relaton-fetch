# frozen_string_literal: true

require "relaton/core"
require "net/http"
require "relaton/json"
require "relaton/niso"
require "relaton/doi"
require "relaton/shareable"
require_relative "core"

module Relaton
  module Fetch
    module Fetchers
      class Niso < Core
        SOURCES = Relaton::Shareable.deep_freeze(%w[niso-crossref])
        URL = "https://api.crossref.org/prefixes/10.3789/works".freeze
        ROWS = 1000
        # Crossref's public pool allows far more; one request a second is polite
        # and the whole 86-record corpus fits in one request.
        GAP = 1
        # Attempts for one page before the crawl gives up.
        ATTEMPTS = 5
        RETRY_CODES = Relaton::Shareable.deep_freeze(%w[429 500 502 503 504])

        def fetch(source = nil)
          unless SOURCES.include? source
            raise ArgumentError,
                  "Unknown source `#{source}`, expected one of #{SOURCES}"
          end

          @newest = {}
          each_page { |items| items.each { |work| parse_work work } }
          index.save
          report_errors
        end

        def index
          # The index carries both `Pubid::Niso` rows (RP/TR) and
          # `Pubid::Ansi` rows (ANSI/NISO), whose hashes `Pubid::Identifier`
          # deserializes across flavors. `pubid_class:` on the producer too:
          # FileIO#save calls `to_hash` only for instances of it.
          @index ||= Relaton::Index.find_or_create(
            :niso, file: "#{Relaton::Niso::INDEXFILE}.yaml",
                   pubid_class: ::Pubid::Identifier
          )
        end

        def log_error(msg)
          Relaton::Niso::Util.error msg
        end

        private

        def each_page
          cursor = "*"
          loop do
            message = get_page(cursor)
            items = message["items"]
            break if items.nil? || items.empty?

            yield items
            cursor = message["next-cursor"]
            break unless cursor
          end
        end

        #
        # One page of the cursor walk. A throttle or a server error is retried
        # with a growing wait; anything else, or a page that keeps failing,
        # stops the crawl, because a partial crawl would publish a partial index.
        #
        # @param cursor [String]
        # @return [Hash] the `message` of the response
        #
        def get_page(cursor) # rubocop:disable Metrics/MethodLength
          uri = page_uri cursor
          ATTEMPTS.times do |n|
            pacer.wait
            resp, failure = attempt uri
            return Relaton::Json.parse_external(resp.body)["message"] if resp&.code == "200"
            if resp && !RETRY_CODES.include?(resp.code)
              raise Relaton::RequestError, "Crossref HTTP #{resp.code} for #{uri}"
            end

            break if n == ATTEMPTS - 1

            Relaton::Niso::Util.warn "Crossref #{failure || "HTTP #{resp.code}"}, " \
                      "retry #{n + 1} of #{ATTEMPTS - 1}"
            sleep backoff(resp, n + 1)
          end
          raise Relaton::RequestError,
                "Crossref keeps failing for #{uri} after #{ATTEMPTS} attempts"
        end

        # A transport error is retried like a 5xx: one timeout must not fail
        # the crawl.
        #
        # @return [Array(Net::HTTPResponse|nil, String|nil)] the response, or nil
        #   and the error message
        def attempt(uri)
          [http_get(uri), nil]
        rescue *Relaton::Niso::Bibliography::NET_ERRORS => e
          [nil, "#{e.class}: #{e.message}"]
        end

        def page_uri(cursor)
          uri = URI URL
          uri.query = URI.encode_www_form(filter: "type:standard", rows: ROWS,
                                          cursor: cursor)
          uri
        end

        def http_get(uri)
          Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == "https",
                                              open_timeout: 30, read_timeout: 120) do |http|
            http.get uri.request_uri, "User-Agent" => Relaton::Doi::Crossref::USER_AGENT
          end
        end

        # Crossref sends `X-Rate-Limit-Interval: 1s`; a throttled response can
        # carry no such header, so the wait is never less than a second.
        def backoff(resp, num)
          interval = resp&.[]("x-rate-limit-interval").to_s[/\d+/].to_i
          [interval, 1].max * num * 2
        end

        def pacer
          @pacer ||= Relaton::Core::Pacer.new(gap: GAP)
        end

        #
        # Write one Crossref record and index it.
        #
        # @param work [Hash] a Crossref work
        #
        def parse_work(work)
          code = Relaton::Niso::Designation.from_work work
          return Relaton::Niso::Util.warn("Not a NISO designation: `#{work['DOI']}`") unless code

          item = to_item work, code
          file = write_unique code.printed, serialize(item)
          add_to_index code, work, file
        end

        #
        # The `Relaton::Doi::Parser` item, with the designation as its primary
        # identifier and the DOI kept beside it.
        #
        # Only factual bibliographic metadata is copied from Crossref: no
        # abstract, and no fetch date (a daily crawl must leave an unchanged
        # record byte for byte). `Relaton::Niso::Bibliography#fetch_doc` sets `fetched` on
        # reading.
        #
        # @return [Relaton::Niso::ItemData]
        #
        def to_item(work, code)
          bib = Relaton::Doi::Parser.parse work
          bib.fetched = nil
          bib.abstract = []
          bib.id = code.printed.delete(" /").gsub(/\W/, "")
          bib.docidentifier = [
            Bib::Docidentifier.new(type: code.docid_type,
                                   content: code.printed, primary: true),
            *bib.docidentifier.map do |d|
              Bib::Docidentifier.new(type: d.type, content: d.content)
            end,
          ]
          add_published_year bib, code
          bib.ext = Bib::Ext.new(doctype: Bib::Doctype.new(content: "standard"),
                                 flavor: "niso")
          Relaton::Niso::Item.from_yaml Bib::Item.to_yaml(bib)
        end

        # The designation's year is the publication year; Crossref holds only
        # an approval date (often a later review), so add a published date when
        # the parser found none.
        def add_published_year(bib, code)
          return if bib.date.any? { |d| d.type == "published" }

          year = code.pubid&.date&.year
          return unless year

          bib.date = [Bib::Date.new(type: "published", at: year.to_s), *bib.date]
        end

        #
        # Index the publication under its pubid, or record why it cannot be.
        #
        # An id pubid cannot read is recorded in `@errors` (the inherited
        # `report_errors` logs it and opens the crawl's GitHub issue) and the row
        # is skipped: `Relaton::Index` rejects the WHOLE index when one row fails
        # to deserialize. The data file is already written, so the document is
        # unindexed, never lost.
        #
        def add_to_index(code, work, file)
          pubid = code.pubid
          unless pubid
            @errors[code.printed] =
              "Unparseable NISO id `#{code.printed}` was not indexed (#{file})"
            return
          end

          key = pubid.to_s
          stamp = [approved_stamp(work), work["DOI"].to_s]
          return if @newest[key] && (@newest[key] <=> stamp) >= 0

          @newest[key] = stamp
          index.add_or_update pubid, file
        end

        def approved_stamp(work)
          Array(work.dig("approved", "date-parts", 0)).compact.map do |d|
            d.to_s.rjust(2, "0")
          end.join("-")
        end

        def to_yaml(bib) = bib.to_yaml
        def to_xml(bib) = Relaton::Niso::Bibdata.to_xml(bib)
        def to_bibxml(bib) = bib.to_rfcxml
      end
    end
  end
end

# frozen_string_literal: true

require "json"
require "set"

module Relaton
  module Fetch
    module Adapters
      class Bsi < Adapter
        #
        # Enumerates the BSI catalogue from the Shopify storefront's Algolia
        # search index (`shopify_products`) — the index the relaton gem's BSI
        # flavor queries through `Relaton::Bsi::HitCollection`.
        #
        # The search-only key cannot call `browse`, and the key paginates at
        # most one page per query (`paginationLimitedTo`), so the index is
        # walked by **id-range partitioning**: every record carries a numeric
        # Shopify `id`; a range whose query returns a full page has more than
        # PAGE_SIZE records and splits, recursively, until every leaf range fits
        # one page. A plain "id > cursor" walk does not work: Algolia answers in
        # its own ranking order, so a page's largest id is not the catalogue's
        # next cursor.
        #
        # Every query goes through the crawl's own {HTTP} agent — the shared
        # pacer spaces the walk (hundreds of queries), the retry budget covers
        # the CDN's transient 5xx — so nothing sleeps here.
        #
        module Catalog
          HOST = "575YE157G9-dsn.algolia.net".freeze
          INDEX = "shopify_products".freeze
          APP_ID = "575YE157G9".freeze
          # The storefront's public client search key (the same pair
          # `Relaton::Bsi::HitCollection` ships; search-only by design).
          API_KEY = "a057b4e74099445df2eddb7940828a10".freeze
          ENDPOINT = "https://#{HOST}/1/indexes/#{INDEX}/query".freeze
          PAGE_SIZE = 1000
          # The exclusive upper bound of the walk, proven beyond the largest
          # `id` in the index by an exponential probe before the walk starts.
          HI_PROBE_START = 10**12
          HI_PROBE_LIMIT = 10**16
          # Records come back fat (highlight/snippet payloads); only the
          # mapping's fields are retrieved.
          ATTRIBUTES = [
            "objectID", "id", "handle", "title", "product_type", "updated_at",
            "meta",
          ].freeze
          HEADERS = {
            "Content-Type" => "application/json",
            "x-algolia-application-id" => APP_ID,
            "x-algolia-api-key" => API_KEY,
          }.freeze

          module_function

          #
          # Every catalogue record, the ranges walked in id order (record order
          # within a range is Algolia's).
          #
          # @param http [HTTP] the crawl's agent
          # @param logger [Logger, nil] the walk's progress and drops
          # @return [Array<Hash>]
          # @raise [Errors::UpstreamChanged] the CDN's answer is not JSON
          # @raise [Errors::UpstreamError] the CDN could not be read
          #
          def hits(http, logger: nil)
            records = []
            seen = Set.new
            walk(records, seen, 0, hi_bound(http), http, logger)
            logger&.info { "catalog: walked #{records.size} records" } unless records.empty?
            records
          end

          # The walk's exclusive upper bound: the smallest power of ten past
          # every `id` in the index, proven by an empty filtered count.
          def hi_bound(http)
            hi = HI_PROBE_START
            hi *= 10 while hi <= HI_PROBE_LIMIT && any_above?(http, hi)
            hi
          end

          # Records with `id` above `lo`, up to `hi`. A full page recurses;
          # anything shorter is a complete leaf. The split pivots on the MEDIAN
          # id of the returned page, not the range's numeric midpoint: ids
          # cluster hard (Shopify allocates in bursts), and a width split would
          # re-walk the same narrow band dozens of levels deep. A median split
          # bounds the recursion by the record population — log2 of the records
          # above PAGE_SIZE, not of the number line.
          def walk(records, seen, lo, hi, http, logger)
            batch = page(http, lo, hi)
            fresh = batch.reject { |hit| seen.include?(hit["objectID"]) }
            records.concat(fresh)
            seen.merge(fresh.map { |hit| hit["objectID"] })
            return if batch.size < PAGE_SIZE

            mid = batch.map { |hit| hit["id"] }.sort[batch.size / 2]
            if mid.nil? || mid <= lo || mid >= hi
              # ids are near-unique; a still-full range the median cannot split
              # means over PAGE_SIZE variants sharing one id. Loudly dropped
              # rather than silently truncated.
              logger&.warn("catalog: range (#{lo}, #{hi}] full and unsplittable at median; " \
                           "#{batch.size} records dropped")
              return
            end
            walk(records, seen, lo, mid, http, logger)
            walk(records, seen, mid, hi, http, logger)
          end

          # Whether any record has `id` above `lo`.
          def any_above?(http, lo)
            page(http, lo, nil, hits_per_page: 1).any?
          end

          #
          # One range page.
          #
          # @param http [HTTP] the crawl's agent
          # @param lo [Integer] exclusive lower bound on the record `id`
          # @param hi [Integer, nil] exclusive upper bound, or nil for open
          # @param hits_per_page [Integer] the page size to ask for
          # @return [Array<Hash>]
          #
          def page(http, lo, hi, hits_per_page: PAGE_SIZE)
            filters = ["id > #{lo}"]
            filters << "id <= #{hi}" if hi
            body = {
              hitsPerPage: hits_per_page,
              numericFilters: filters,
              attributesToRetrieve: ATTRIBUTES,
            }
            answer = http.post(ENDPOINT, JSON.generate(body), headers: HEADERS)
            JSON.parse(answer.body).fetch("hits", [])
          rescue JSON::ParserError, KeyError => e
            raise Errors::UpstreamChanged,
                  "#{ENDPOINT}: the catalogue's answer is not an Algolia result page (#{e.message})"
          end
        end
      end
    end
  end
end

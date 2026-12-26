# frozen_string_literal: true

require "date"
require "json"

module Relaton
  module Fetch
    module Adapters
      #
      # The Crossref cursor walk two adapters share, and nothing else.
      #
      # ASTM (`10.1520`, `type:standard`) and AAMI (`10.2345`, `type:book`) are
      # the two datasets whose publisher deposits its catalogue with Crossref
      # instead of publishing a readable one. Both walks are the same request
      # with another prefix and filter, so the walk lives here once: one page at
      # a time through the crawl's own agent (its pacer, its governor, its
      # retries), `rows` records per page, following `next-cursor` until
      # Crossref stops handing one back.
      #
      # This is a module, not an adapter: it declares no dataset, and the
      # Registry's `adapter_classes` (which reads `Class`es under `Adapter`)
      # never sees it.
      #
      module Crossref
        # Crossref's public pool answers `X-Rate-Limit-Interval: 1s`; the
        # shared agent's `--delay` (default one second) keeps the walk under it.
        ROWS = 1000

        # Crossref's **polite pool** is keyed on a `mailto:` in the User-Agent
        # or a `mailto` parameter; without one a walk of a hundred-odd cursor
        # pages is throttled mid-way (seen on the first live ASTM walk,
        # 2026-12-26: 429 at cursor 8 of 111). The agent sets its own
        # User-Agent first, and a per-request header overrides it.
        AGENT = "relaton-fetch/#{Relaton::Fetch::VERSION} " \
                "(+https://github.com/relaton/relaton-fetch; " \
                "mailto:open.source@ribose.com)".freeze

        # @param prefix [String] a Crossref DOI prefix, `10.1520`
        # @return [String] the works endpoint of that prefix
        def self.url_for(prefix)
          "https://api.crossref.org/prefixes/#{prefix}/works"
        end

        #
        # Every work a prefix holds, one page at a time.
        #
        # @param ctx [Context] the crawl's context, whose agent makes the request
        # @param url [String] the works endpoint
        # @param filter [String] Crossref's filter expression, `type:standard`
        # @return [Enumerator, Array] the works, when no block is given
        # @raise [Errors::UpstreamChanged] an answer that carries no `items`
        #
        def self.each_work(ctx, url:, filter:)
          return to_enum(__method__, ctx, url: url, filter: filter) unless block_given?

          cursor = "*"
          loop do
            message = page(ctx, url, filter, cursor)
            items = message["items"]
            unless items.is_a?(Array)
              raise Errors::UpstreamChanged,
                    "#{page_url(url, filter, cursor)}: the answer carries no items"
            end

            items.each { |work| yield work }
            cursor = message["next-cursor"]
            break if cursor.nil? || cursor.to_s.empty?
          end
        end

        # @param ctx [Context]
        # @param url [String] the works endpoint
        # @param filter [String] Crossref's filter expression
        # @param cursor [String] the deep-paging cursor, `*` for the first page
        # @return [Hash] the `message` of the response
        # @raise [Errors::UpstreamChanged] the answer is not a Crossref message
        def self.page(ctx, url, filter, cursor)
          body = ctx.http.get(page_url(url, filter, cursor),
                              headers: { "User-Agent" => AGENT }).body
          message = JSON.parse(body.to_s)["message"]
          return message if message.is_a?(Hash)

          raise Errors::UpstreamChanged, "#{url}: the answer is not a Crossref message"
        end

        # @param url [String] the works endpoint
        # @param filter [String] Crossref's filter expression
        # @param cursor [String] the deep-paging cursor
        # @return [URI]
        def self.page_url(url, filter, cursor)
          uri = URI(url)
          uri.query = URI.encode_www_form(filter: filter, rows: ROWS, cursor: cursor)
          uri
        end
      end
    end
  end
end

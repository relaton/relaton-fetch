# frozen_string_literal: true

# HttpPage: the flavor scraper reads an already-fetched detail page through it.
require "relaton/core/http_agent"

module Relaton
  module Fetch
    module Adapters
      class Cen < Adapter
        #
        # The one thing `Relaton::Cen::Scraper.parse_page` needs from a hit's
        # collection: an `agent` it can GET the detail page through
        # (`hit.hit_collection.agent.get hit.hit[:url]`).
        #
        # The repository's crawler gave each worker thread its own
        # `Relaton::Core::HttpAgent`; here the agent is the crawl's own
        # {HTTP} — so every detail page goes through the shared pacer, the
        # per-host gate and the governor, whatever worker asks for it — behind
        # the face the scraper is written against. No session is kept: one
        # instance per fetch.
        #
        class Collection
          # @return [Agent]
          attr_reader :agent

          # @param http [HTTP] the crawl's agent
          def initialize(http)
            @agent = Agent.new(http)
          end

          # The agent face of the crawl's {HTTP}: a GET answers the page the
          # scraper reads (`HttpPage`), or raises the HTTP error it expects.
          class Agent
            # @param http [HTTP] the crawl's agent
            def initialize(http)
              @http = http
            end

            #
            # GET a detail page.
            #
            # @param url [String]
            # @return [Relaton::Core::HttpPage]
            # @raise [Errors::UpstreamError] the page could not be read
            #
            def get(url)
              response = @http.get(url)
              unless response.success?
                raise Errors::UpstreamError.new("HTTP #{response.status} for #{url}",
                                                status: response.status, url: url)
              end

              Relaton::Core::HttpPage.new(response.body, uri: response.url,
                                          status: response.status, response: response.headers)
            end
          end
        end
      end
    end
  end
end

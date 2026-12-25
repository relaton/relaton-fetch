# frozen_string_literal: true

module Relaton
  module Fetch
    module Adapters
      class Adobe < Adapter
        #
        # The body-returning face of the crawl's {HTTP} agent: the ported
        # sources ask for a URL's body, and this is where the shared pacer, the
        # per-host gate and the governor are wired in. Nothing here keeps a
        # session — one instance per crawl, one agent per crawl.
        #
        class Http
          # @param http [HTTP] the crawl's agent
          def initialize(http)
            @http = http
          end

          # @return [HTTP] the crawl's agent
          attr_reader :agent

          #
          # GET a URL and answer its body.
          #
          # @param url [String]
          # @param headers [Hash{String => String}] extra request headers
          # @return [String] the response body
          # @raise [Errors::UpstreamError] a non-2xx answer
          #
          def get(url, headers: {})
            response = @http.get(url, headers: auth_headers(url).merge(headers))
            unless response.success?
              raise Errors::UpstreamError.new("HTTP #{response.status} for #{url}",
                                              status: response.status, url: url)
            end

            response.body
          end

          private

          # GitHub's unauthenticated API quota is small and shared per IP; ride
          # the caller's token when one is in the environment (it is in a
          # GitHub Actions run). Read, never written, and never a positional
          # argument: it is the platform's own credential.
          def auth_headers(url)
            token = ENV["GITHUB_TOKEN"]
            return {} unless url.to_s.start_with?("https://api.github.com/") &&
                             token && !token.empty?

            { "Authorization" => "Bearer #{token}" }
          end
        end
      end
    end
  end
end

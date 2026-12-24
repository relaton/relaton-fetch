# frozen_string_literal: true

module Relaton
  module Fetch
    #
    # The gem's error taxonomy. One class per *kind of failure*, because the
    # pipeline's reaction to each is different:
    #
    #   UpstreamError     transport failure or a 5xx — retried, then the
    #                     record is counted as failed and the crawl continues
    #   Throttled         a 429 / Retry-After — opens the shared cooldown, and
    #                     abandons the crawl once the governor gives up
    #   UpstreamChanged   the page or API shape changed — never retried (the
    #                     adapter has to be fixed); the record is counted
    #   ValidationError   the record the adapter built does not round-trip, or
    #                     contradicts its catalogue row — counted, never fatal
    #   IndexBuildError   no index could be produced — fatal, the run has no
    #                     publishable artifact
    #   UnknownDataset    `relaton-fetch <slug>` named no adapter — the CLI
    #                     prints the dataset list and exits non-zero
    #
    # Everything here is an `Errors::Error`, so a caller can rescue the whole
    # gem with one class. The namespace exists because an autoload entry has to
    # name a constant: `lib/relaton-fetch.rb` autoloads `Errors`, and every
    # class below is reachable through it without loading the rest of the gem.
    #
    module Errors
      class Error < StandardError; end

      # A transport failure or an upstream 5xx. {HTTP} retries it up to its
      # budget before raising; a caller that sees one has already retried.
      class UpstreamError < Error
        # @return [Integer, nil] the HTTP status code (503), nil for a
        #   transport problem (connection refused, timeout, DNS)
        attr_reader :status

        # @return [String, nil] the URL the request was sent to
        attr_reader :url

        # @param message [String, nil]
        # @param status [Integer, nil]
        # @param url [String, nil]
        def initialize(message = nil, status: nil, url: nil)
          @status = status
          @url = url
          super(message || (status ? "HTTP #{status} for #{url}" : "request failed for #{url}"))
        end
      end

      # The upstream is rate-limiting us. Carries the seconds the server asked
      # for, so the governor can raise the cooldown's floor.
      class Throttled < UpstreamError
        # @return [Numeric, nil] seconds from the response's Retry-After
        attr_reader :retry_after

        # @param message [String, nil]
        # @param retry_after [Numeric, nil]
        # @param status [Integer, nil]
        # @param url [String, nil]
        def initialize(message = nil, retry_after: nil, status: 429, url: nil)
          @retry_after = retry_after
          super(message || "throttled by #{url} (HTTP #{status})",
                status: status, url: url)
        end
      end

      # The upstream's page or API no longer has the shape the adapter was
      # written against: a selector that matches nothing, a JSON key that
      # disappeared. Not retried — a retry would read the same changed page.
      class UpstreamChanged < Error; end

      # The document an adapter built is unusable: it does not round-trip
      # through its own flavor model, or it contradicts the catalogue row it
      # came from. One bad record is counted and listed; the crawl continues.
      class ValidationError < Error
        # @return [Symbol, nil] the field the validation failed on
        #   (:docidentifier, :item, …)
        attr_reader :field

        # @param message [String]
        # @param field [Symbol, nil]
        def initialize(message, field: nil)
          @field = field
          super(message)
        end
      end

      # No index could be produced: the flavor's pubid class does not resolve,
      # or the index file or its zip could not be written. Unlike an
      # unparseable id (warned and listed) this leaves the run with no
      # publishable artifact, so it is fatal.
      class IndexBuildError < Error; end

      # `relaton-fetch <slug>` named a dataset no adapter declares.
      class UnknownDataset < Error
        # @return [String] the slug that matched no adapter
        attr_reader :dataset

        # @param dataset [String]
        def initialize(dataset)
          @dataset = dataset
          super("unknown dataset `#{dataset}`")
        end
      end
    end
  end
end

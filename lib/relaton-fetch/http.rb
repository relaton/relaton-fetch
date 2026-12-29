# frozen_string_literal: true

require "net/http"
require "uri"

module Relaton
  module Fetch
    #
    # The HTTP agent every adapter's `fetch` goes through: Net::HTTP with
    # explicit timeouts, a retry budget that honours `Retry-After`, a
    # per-host throttle and an identifying User-Agent.
    #
    # Politeness is not optional and not per adapter. One host sees at most one
    # request *start* per `gap` seconds however many workers are running (the
    # {Pacing::Pacer} in the {Context}), same-host starts are ordered through a
    # per-host gate, and every 429 opens the crawl's shared cooldown (the
    # {Pacing::Governor}) instead of each worker backing off alone.
    #
    # One instance per crawl (it lives in the {Context}): two crawls keep two
    # retry budgets and two per-host gates.
    #
    #     http = Relaton::Fetch::HTTP.new(pacer: pacer, governor: governor)
    #     page = http.get("https://standards.cencenelec.eu/ords/f?p=205:105")
    #     page.status  # => 200
    #
    class HTTP
      # Identifies the crawler to the host it reads: a bare Net::HTTP UA trips
      # bot heuristics, and an unidentifiable one gives the site's operator
      # nobody to contact.
      USER_AGENT = "relaton-fetch/#{VERSION} (+https://github.com/relaton/relaton-fetch)".freeze

      DEFAULT_OPEN_TIMEOUT = 15
      DEFAULT_READ_TIMEOUT = 120
      DEFAULT_RETRIES = 3

      # A server-supplied hint is a floor, but not an unconditional one: no
      # single `Retry-After` may park a worker for an hour.
      MAX_RETRY_AFTER = 600

      # Backoff for a transport failure or a 5xx, which carries no hint.
      BACKOFF = [2, 4, 8].freeze

      REDIRECT_CODES = [301, 302, 303, 307, 308].freeze
      MAX_REDIRECTS = 10

      # What an adapter's `fetch` reads: the status, the response headers
      # (lower-case names), the body and the final URL after redirects.
      Response = Struct.new(:status, :headers, :body, :url, keyword_init: true) do
        # @return [Boolean] a 2xx, or a 3xx that was not followed
        def success?
          !status.nil? && status < 400
        end

        # @return [Integer, nil] the seconds `Retry-After` asks for
        def retry_after
          Pacing::Governor.seconds_from(headers&.[]("retry-after"))
        end
      end

      # @param open_timeout [Numeric] seconds to establish the connection
      # @param read_timeout [Numeric] seconds to wait for the response
      # @param retries [Integer] attempts per request, including the first
      # @param user_agent [String] the User-Agent header sent
      # @param pacer [Pacing::Pacer, nil] the shared request pacer
      # @param governor [Pacing::Governor, nil] the shared throttle governor
      # @param logger [Logger, nil] retry and throttle warnings
      # @param sleeper [#call, nil] receives seconds to sleep (injectable)
      def initialize(open_timeout: DEFAULT_OPEN_TIMEOUT,
                     read_timeout: DEFAULT_READ_TIMEOUT,
                     retries: DEFAULT_RETRIES,
                     user_agent: USER_AGENT,
                     pacer: nil,
                     governor: nil,
                     logger: nil,
                     sleeper: nil)
        @open_timeout = open_timeout
        @read_timeout = read_timeout
        @retries = [Integer(retries), 1].max
        @user_agent = user_agent
        @pacer = pacer
        @governor = governor
        @logger = logger
        @sleeper = sleeper || ->(secs) { sleep secs }
        @gates = {}
        @gates_mutex = Mutex.new
        @stats_mutex = Mutex.new
        @requests = 0
        @retried = 0
        @throttled = 0
      end

      attr_reader :open_timeout, :read_timeout, :retries, :user_agent, :pacer,
                  :governor, :logger

      # @return [Integer] attempts issued (a retried request counts twice)
      def requests
        @stats_mutex.synchronize { @requests }
      end

      # @return [Integer] attempts that were a retry
      def retried
        @stats_mutex.synchronize { @retried }
      end

      # @return [Integer] throttled answers observed
      def throttled
        @stats_mutex.synchronize { @throttled }
      end

      # @return [Array<String>] the hosts requested so far
      def hosts
        @gates_mutex.synchronize { @gates.keys }
      end

      #
      # GET a URL, following redirects, retrying what can be retried.
      #
      # @param url [String, URI]
      # @param headers [Hash{String => String}] extra request headers
      # @return [Response]
      # @raise [Throttled] the upstream rate-limited us and the governor gave up
      # @raise [UpstreamError] a transport failure or a 5xx that outlived the
      #   retry budget
      #
      def get(url, headers: {})
        request(:get, url, headers)
      end

      #
      # POST a URL. A Hash body is sent url-encoded as a form; a String body is
      # sent verbatim, with whatever content type the caller declared.
      #
      # @param url [String, URI]
      # @param body [String, Hash, nil]
      # @param headers [Hash{String => String}]
      # @return [Response]
      def post(url, body = nil, headers: {})
        if body.is_a?(Hash)
          headers = { "Content-Type" => "application/x-www-form-urlencoded" }.merge(headers)
          body = URI.encode_www_form(body)
        end
        request(:post, url, headers, body: body)
      end

      #
      # Make a request that a flavor's own agent sends, under this agent's
      # rules: the per-host gate, the shared pacer and cooldown, and the retry
      # budget. The block sends one request, and raises {Errors::Throttled} for
      # a 429 and {Errors::UpstreamError} for any other failure.
      #
      # @param url [String, URI] the address the block requests
      # @yieldreturn [Object] what the flavor made of the response
      # @return [Object] the block's value
      # @raise [Throttled, UpstreamError] the failure that outlived the budget
      #
      def paced(url)
        with_retries(parse(url)) do
          answer = yield
          @governor&.succeeded!
          answer
        rescue Errors::Throttled => e
          record_throttle(e.retry_after)
          raise
        end
      end

      # Nothing to release: every request builds its own connection and no
      # response history is kept. The seam stays so an adapter can shut its
      # agent down in `after_crawl` without knowing that.
      def shutdown; end

      private

      def request(method, url, headers, body: nil)
        uri = parse(url)
        with_retries(uri) { perform(method, uri, headers, body: body) }
      end

      def with_retries(uri)
        attempts = 0
        loop do
          attempts += 1
          count_request
          count_retry if attempts > 1
          pace(uri)
          begin
            return yield
          rescue Errors::UpstreamError => e
            raise if attempts >= @retries
            raise if e.is_a?(Errors::Throttled) && @governor&.exhausted?
            # A 4xx is permanent: the resource is not there (or not ours), and
            # retrying would read the same answer.
            raise if e.status && e.status < 500 && e.status != 429 && e.status != 408

            backoff(e, uri, attempts)
          end
        end
      end

      # The per-host throttle: same-host request *starts* are ordered through
      # one gate and spaced by the pacer's gap, while the responses themselves
      # are awaited concurrently — so workers still hide the host's latency,
      # they just cannot turn it into a higher request rate.
      def pace(uri)
        gate(uri.host).synchronize do
          @governor&.wait
          @pacer&.wait
        end
      end

      def gate(host)
        @gates_mutex.synchronize { @gates[host] ||= Monitor.new }
      end

      def perform(method, uri, headers, body: nil, redirects: MAX_REDIRECTS)
        response = send_request(method, uri, headers, body)
        code = response.code.to_i
        case code
        when 200..299
          @governor&.succeeded!
          build_response(response, uri)
        when 429
          throttle!(response, uri)
        when 408, 500..599
          raise Errors::UpstreamError.new("HTTP #{code} for #{uri}", status: code, url: uri.to_s)
        when 400..499
          raise Errors::UpstreamError.new("HTTP #{code} for #{uri}", status: code, url: uri.to_s)
        when *REDIRECT_CODES
          location = response["location"]
          raise Errors::UpstreamError.new("HTTP #{code} without a Location for #{uri}",
                                  status: code, url: uri.to_s) unless location
          raise Errors::UpstreamError.new("too many redirects for #{uri}",
                                  status: code, url: uri.to_s) unless redirects.positive?

          # A 303, and a 301/302 in answer to a POST, are followed with a GET.
          follow = code == 303 || (method == :post && [301, 302].include?(code))
          perform(follow ? :get : method, URI.join(uri, location.to_s), headers,
                  body: follow ? nil : body, redirects: redirects - 1)
        end
      end

      # Record the throttle in the shared cooldown and raise it. The retry loop
      # decides whether to sleep the hint out or give up.
      def throttle!(response, uri)
        hint = build_response(response, uri).retry_after
        record_throttle(hint)
        raise Errors::Throttled.new(nil, retry_after: hint, status: response.code.to_i, url: uri.to_s)
      end

      def record_throttle(hint)
        @stats_mutex.synchronize { @throttled += 1 }
        @governor&.throttled!(retry_after: hint)
      end

      def send_request(method, uri, headers, body)
        http = Net::HTTP.new(uri.host, uri.port)
        http.use_ssl = uri.scheme == "https"
        http.open_timeout = @open_timeout
        http.read_timeout = @read_timeout
        http.request(build_request(method, uri, headers, body))
      rescue Net::OpenTimeout, Net::ReadTimeout, Errno::ECONNRESET,
             Errno::ECONNREFUSED, Errno::EHOSTUNREACH, SocketError,
             OpenSSL::OpenSSLError, IOError, SystemCallError => e
        raise Errors::UpstreamError.new("#{e.class}: #{e.message} (#{uri})", url: uri.to_s)
      end

      def build_request(method, uri, headers, body)
        request = (method == :post ? Net::HTTP::Post : Net::HTTP::Get).new(uri)
        request["User-Agent"] = @user_agent if @user_agent
        headers.each { |name, value| request[name.to_s] = value.to_s }
        request.body = body if body
        request
      end

      def build_response(response, uri)
        Response.new(
          status: response.code.to_i,
          headers: response_headers(response),
          body: decode(response.body),
          url: uri.to_s,
        )
      end

      # The response headers an adapter reads: lower-case names, one value as a
      # String, several as an Array (set-cookie).
      def response_headers(response)
        response.to_hash.each_with_object({}) do |(name, values), out|
          out[name.downcase] = values.length == 1 ? values.first : values
        end
      end

      # Net::HTTP hands back the body as ASCII-8BIT; tag it UTF-8 when the
      # bytes are valid so an adapter's string comparisons work.
      def decode(body)
        text = body.to_s.dup
        text.force_encoding(Encoding::UTF_8)
        text.valid_encoding? ? text : body
      end

      # What to wait before the next attempt: a throttle sleeps out its own
      # hint (capped), anything else backs off exponentially.
      def backoff(error, uri, attempt)
        seconds = if error.is_a?(Errors::Throttled)
                    [[error.retry_after || BACKOFF.first, 0].max, MAX_RETRY_AFTER].min
                  else
                    BACKOFF[[attempt - 1, BACKOFF.length - 1].min]
                  end
        @logger&.warn do
          "#{error.class.name.split('::').last} for #{uri}; " \
            "retry #{attempt} in #{seconds.round(1)}s"
        end
        @sleeper.call(seconds)
      end

      def parse(url)
        url.is_a?(URI) ? url : URI.parse(url.to_s)
      end

      def count_request
        @stats_mutex.synchronize { @requests += 1 }
      end

      def count_retry
        @stats_mutex.synchronize { @retried += 1 }
      end
    end
  end
end

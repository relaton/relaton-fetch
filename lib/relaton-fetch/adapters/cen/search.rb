# frozen_string_literal: true

# The portal HTML is decoded with the relaton gem's own decoder: CGI keeps
# class variables and a non-shareable escape table, which raise
# Ractor::IsolationError in a non-main Ractor (relaton#902, relaton#904).
require "relaton/core/escape"
require "uri"

module Relaton
  module Fetch
    module Adapters
      class Cen < Adapter
        #
        # The CEN/CENELEC portal search client (standards.cencenelec.eu, Oracle
        # APEX application 205, page 105).
        #
        # Mirrors the flow `Relaton::Cen::HitCollection#search` drives: GET the
        # portal, follow the redirect, read the `wwvFlowForm` controls in
        # document order, fill `STAND_REF` (the form's own value controls are
        # f10 key + f11 value pairs; `STAND_REF` is one of them), and POST them
        # to the form's action carrying the session cookie and Referer.
        #
        # A search returns at most 1000 rows — the page warns "Your search
        # returned more than 1000 rows" — so the catalogue is enumerated by
        # partitioning on the form's own facets ({Enumerate}); this client is
        # one search at a time, and everything it sends goes through the
        # crawl's own {HTTP} agent, so the shared pacer, the per-host gate and
        # the governor apply to every portal request.
        #
        # One instance per crawl: the session (the current page and its cookie)
        # is instance state, never module state.
        #
        module Search
          # The page's own words when it cut a result at 1000 rows.
          TRUNCATED_TEXT = "more than 1000 rows".freeze

          # Every status checkbox the form carries (S1 … S7).
          ALL_STATUSES = %w[S1 S2 S3 S4 S5 S6 S7].freeze

          # How many times one search is attempted before its failure is the
          # crawl's: the portal answers the occasional HTTP 500 to a search
          # (the agent retries those itself) and, more rarely, a page with no
          # form at all — a session that went stale. A stale session is
          # re-opened and the search sent again.
          ATTEMPTS = 3

          # The form is posted url-encoded, as the portal's own page posts it.
          FORM_HEADERS = { "Content-Type" => "application/x-www-form-urlencoded" }.freeze

          # One row of a result table: a document as the search lists it. A
          # plain value object — the rows cache serializes its attributes.
          Row = Struct.new(:code, :url, :committee, :status, keyword_init: true)

          # One search result page.
          class Result
            # @return [Array<Row>]
            attr_reader :rows

            # @return [Integer] the result count the page shows (capped at 1000)
            attr_reader :count

            def initialize(rows:, count:, truncated:)
              @rows = rows
              @count = count
              @truncated = truncated
            end

            # @return [Boolean] true when the page says it cut the result at 1000
            def truncated?
              @truncated
            end
          end

          # An APEX search session: one GET of the search page, then any number
          # of POSTs from the page the previous POST returned (the result page
          # carries the search form again with refreshed session fields).
          class Client
            # @return [HTTP] the crawl's agent
            attr_reader :http

            # @param http [HTTP] the crawl's agent
            # @param logger [Logger, nil] session retries
            def initialize(http, logger: nil)
              @http = http
              @logger = logger
              @page = nil
              @cookie = nil
            end

            # GET the portal, follow the redirect, and load the search page.
            #
            # @return [self]
            # @raise [Errors::UpstreamChanged] the portal's redirect page no
            #   longer names the search page
            #
            def open
              landing = get(PORTAL)
              redirect_url = landing.body[%r{(?<=follow the <a href=')#{PORTAL}[^']+}]
              unless redirect_url
                raise Errors::UpstreamChanged,
                      "#{PORTAL}: the landing page no longer links the search page"
              end

              @page = get(redirect_url)
              absorb_cookie(@page)
              self
            end

            #
            # Run one search.
            #
            # @param ref [String] the STAND_REF value (a LIKE pattern; "%" matches
            #   everything)
            # @param facets [Hash{String => String}] form control id => submitted
            #   value, e.g. "TC_CODE_LIST" => "1257357", "HEAD_LIST" => "EN"
            # @return [Result]
            # @raise [Errors::UpstreamChanged] the page carries no search form
            # @raise [Errors::UpstreamError] the portal could not be read
            #
            def search(ref = "%", **facets)
              attempts = 0
              begin
                attempts += 1
                open if @page.nil?
                fields = form_fields(@page, ref, facets.transform_keys(&:to_s).transform_values(&:to_s))
                action = form_action(@page)
                response = @http.post(action, URI.encode_www_form(fields),
                                      headers: FORM_HEADERS.merge(session_headers(@page)))
                absorb_cookie(response)
                @page = response
                # A result page carries the search form again (the next search
                # is posted from it); an answer without it is not one — a
                # session that expired — and is no result at all, rather than
                # an empty one.
                form_html(@page)
                parse_result(@page)
              rescue StandardError => e
                raise unless attempts < ATTEMPTS

                @logger&.warn { "portal search failed (#{e.class}: #{e.message}); " \
                                "re-opening the session, attempt #{attempts + 1} of #{ATTEMPTS}" }
                @page = nil
                retry
              end
            end

            # @return [Array<Array(String, String)>] [value, label] of the
            #   committee select's options (`TC_CODE_LIST`)
            def committees = select_options("TC_CODE_LIST")

            # @return [Array<Array(String, String)>] the deliverable type options
            #   (`HEAD_LIST`: CWA, EN, HD, TR, TS)
            def heads = select_options("HEAD_LIST")

            private

            def get(url)
              response = @http.get(url)
              unless response.success?
                raise Errors::UpstreamError.new("HTTP #{response.status} for #{url}",
                                                status: response.status, url: url)
              end

              response
            end

            def absorb_cookie(response)
              cookie = response.headers["set-cookie"]
              cookie = cookie.first if cookie.is_a?(Array)
              @cookie = cookie.split(";").first if cookie
            end

            def session_headers(response)
              headers = { "Referer" => response.url.to_s }
              headers["Cookie"] = @cookie if @cookie
              headers
            end

            # ---- the search form ------------------------------------------

            def form_action(response)
              action = form_html(response)[/\baction\s*=\s*"([^"]*)"/i, 1]
              unless action
                raise Errors::UpstreamChanged, "no wwvFlowForm on #{response.url}"
              end

              URI.join(response.url.to_s, Relaton::Core::Escape.unescape_html(action)).to_s
            end

            def form_html(response)
              response.body[%r{<form\b[^>]*\bid="wwvFlowForm"[^>]*>.*?</form>}mi] ||
                raise(Errors::UpstreamChanged, "no wwvFlowForm on #{response.url}")
            end

            # a form control in document order
            CONTROL_TOKEN = /<input\b[^>]*>|<select\b[^>]*>.*?<\/select>|<textarea\b[^>]*>.*?<\/textarea>/mi.freeze

            #
            # The form controls in document order, as [name, value] pairs.
            #
            # `ref` fills the control whose id is STAND_REF; `facets` overrides
            # the named controls.
            #
            # Every status checkbox is sent: the initial search page may check
            # S1..S6 (leaving S7 Withdrawn unchecked) and the result page
            # renders them all unchecked, so the S1..S7 values are added after
            # the hidden f20 STATUS_CHOICE key when any is missing. The portal
            # lists all statuses either way, but sending the full set keeps the
            # two page states equivalent.
            #
            # The controls are read from the page's HTML text with string
            # scanning rather than XPath: on Ruby 4.0 a Moxml XPath
            # `document_order` over a wide result page leaks a whole document's
            # wrappers, which turns a few hundred searches into gigabytes of
            # live objects.
            #
            # @param response [HTTP::Response] the page carrying the form
            # @param ref [String] the STAND_REF value
            # @param facets [Hash{String => String}] control id => value
            # @return [Array<Array(String, String)>]
            #
            def form_fields(response, ref, facets)
              fields = []
              form_html(response).scan(CONTROL_TOKEN) do |token|
                name = html_attr(token, "name")
                next if name.nil? || name.empty?

                id = html_attr(token, "id")
                value = field_value(token)
                value = facets[id] if id && facets.key?(id)
                value = ref if id == "STAND_REF"
                next if value.nil?

                fields << [name, value]
              end
              complete_statuses(fields)
              fields
            end

            def complete_statuses(fields)
              i = fields.index { |(name, value)| name == "f20" && value == "STATUS_CHOICE" }
              return unless i

              j = i + 1
              j += 1 while j < fields.length && fields[j][0] == "f21"
              present = fields[(i + 1)...j].map { |(_, value)| value }
              missing = ALL_STATUSES - present
              return if missing.empty?

              fields.insert(j, *missing.map { |status| ["f21", status] })
            end

            # Mirrors `Relaton::Cen::HitCollection#field_value`, except that a
            # select always submits its first option (the blank placeholder),
            # never the option the page shows as `selected`.
            #
            # The result page renders the previous search's chosen option as
            # `selected` (e.g. the HEAD_LIST value a facet split submitted).
            # Taken from the page, that option would leak into every later
            # search that does not override that facet — after one HEAD_LIST
            # split every unfiltered search would inherit the last HEAD value
            # and silently return its subset. The facets this client sends are
            # always explicit, so the page's selection is never the state we
            # want.
            def field_value(token)
              if token.match?(/\A<select\b/i)
                first = token.match(/<option\b[^>]*>([^<]*)/i)
                return nil unless first

                value = html_attr(first[0], "value")
                value.nil? ? first[1].strip : value
              elsif token.match?(/\A<textarea\b/i)
                token[%r{\A<textarea\b[^>]*>(.*?)</textarea>}mi, 1] || ""
              else
                case html_attr(token, "type").to_s.downcase
                when "checkbox", "radio"
                  token.match?(/\bchecked\b/i) ? (html_attr(token, "value") || "on") : nil
                when "submit", "button", "image", "reset", "file" then nil
                else html_attr(token, "value") || ""
                end
              end
            end

            def select_options(id)
              select = @page.body[%r{<select\b[^>]*\bid="#{Regexp.escape(id)}"[^>]*>.*?</select>}mi]
              raise Errors::UpstreamChanged, "no #{id} select on #{@page.url}" unless select

              opts = []
              select.scan(/<option\b[^>]*>([^<]*)/i) do |(text)|
                value = html_attr(Regexp.last_match[0], "value") || text.strip
                next if value.empty?

                opts << [value, Relaton::Core::Escape.unescape_html(text).strip]
              end
              opts
            end

            # ---- the result page ------------------------------------------

            #
            # The result table: one {Row} per line that carries a reference
            # link — the printed code and its detail-page URL, the committee
            # column and the status column — with the page's own result count
            # and whether it says it truncated.
            #
            # @param response [HTTP::Response]
            # @return [Result]
            #
            def parse_result(response)
              body = response.body
              rows = []
              table = body[%r{<table\b[^>]*class="dashlist"[^>]*>.*?</table>}mi]
              if table
                tbody = table[%r{<tbody\b[^>]*>(.*?)</tbody>}mi, 1] || table
                tbody.scan(%r{<tr\b[^>]*>(.*?)</tr>}mi) do |(tr)|
                  link = tr.match(%r{<strong\b[^>]*>.*?<a\b[^>]*\bhref="([^"]*)"[^>]*>(.*?)</a>}mi)
                  next unless link

                  cells = tr.scan(%r{<td\b[^>]*>(.*?)</td>}mi).map(&:first)
                  rows << Row.new(
                    code: clean_html(link[2]),
                    url: URI.join(response.url.to_s, Relaton::Core::Escape.unescape_html(link[1])).to_s,
                    committee: clean_html(cells[0]),
                    status: clean_html(cells[2]),
                  )
                end
              end
              Result.new(rows: rows, count: list_num(body), truncated: body.include?(TRUNCATED_TEXT))
            end

            def list_num(body)
              tag = body[%r{<input\b[^>]*class="list-num"[^>]*>}i]
              tag ? html_attr(tag, "value").to_i : 0
            end

            def clean_html(html)
              Relaton::Core::Escape.unescape_html(html.to_s.gsub(/<[^>]+>/, " ")).gsub(/\s+/, " ").strip
            end

            def html_attr(token, name)
              match = token.match(/\b#{Regexp.escape(name)}\s*=\s*"([^"]*)"/i) ||
                      token.match(/\b#{Regexp.escape(name)}\s*=\s*'([^']*)'/i)
              match && Relaton::Core::Escape.unescape_html(match[1])
            end
          end
        end
      end
    end
  end
end

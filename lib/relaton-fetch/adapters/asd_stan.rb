# frozen_string_literal: true

require "date"

# The flavor's designation and parser: the adapter maps a listing entry through
# them (relaton lazy-loads a flavor, and naming these constants is what loads
# them).
require "relaton/asd_stan"

module Relaton
  module Fetch
    module Adapters
      #
      # ASD-STAN — the standards of the ASD standardization body, as
      # `relaton-data-asd-stan` publishes them.
      #
      # A **listing-page** dataset (`mode :enumerable`): ASD-STAN publishes no
      # API, no sitemap and no search. What it publishes is four listing pages
      # on `www.asd-europe.org/standards-specifications/`, one per programme,
      # each naming its documents in its own shape (all read 2026-12-27):
      #
      # * the **SMS standard** page states each document as a heading carrying
      #   the designation, the issue and an eight-digit date
      #   (`SMS Standard SM 0001 Issue C 20251118`), linked to its PDF on
      #   `umbraco.asd-europe.org`;
      # * the **S-Series** page links each specification's own `s-series.org`
      #   site by its slug and states nothing else, so each site is read for
      #   the title it headlines (`S1000D is an international specification …`);
      # * the **checklists** page carries one heading per checklist, linked to
      #   its PDF;
      # * the **STE** page headlines `ASD-STE100 Simplified Technical English`
      #   and states no issue: its download is a Google Form, not a file link.
      #
      # Fourteen records at the 2026-12-27 count, eleven requests at one a
      # second: the four listing pages and the seven S-Series sites. See
      # docs/adapters/asd-stan.md.
      #
      # The fifth listing page — `performance-based-contracts-pbc/` — is walked
      # by nothing: its two CSSTOG guidance documents state no designation, and
      # a record with no designation has no file name, no docidentifier and no
      # index row. They are skipped for the same reason AAMI's guides are.
      #
      class AsdStan < Adapter
        SITE = "https://www.asd-europe.org".freeze

        # The listing pages, in the order their records are declared.
        LISTINGS = Relaton::Shareable.deep_freeze(
          "sms" => "#{SITE}/standards-specifications/safety-quality/" \
                   "safety-management-system-sms-standard/",
          "s-series" => "#{SITE}/standards-specifications/integrated-product-support/" \
                        "s-series-of-ips-specifications/",
          "checklists" => "#{SITE}/standards-specifications/integrated-product-support/" \
                          "ips-specification-software-evaluation-checklists/",
          "ste" => "#{SITE}/standards-specifications/simplified-technical-english/",
        ).freeze

        # The S-Series sites the S-Series page links, one specification each.
        S_SERIES_SITE = "https://www.s-series.org/".freeze
        S_SERIES_LINK = %r{href="#{Regexp.escape S_SERIES_SITE}([a-z0-9]+)/"}i.freeze
        # A specification's designation: letters with a number in them (`S1000D`,
        # `SX000i`), which is what separates it from the sentence it headlines.
        DESIGNATION_SHAPE = /\A[A-Za-z][A-Za-z0-9]*\d[A-Za-z0-9]*\z/.freeze

        # A listing page's linked heading: the document's name and its file.
        HEADING = %r{<h5[^>]*>\s*<a[^>]*?href="([^"]+)"[^>]*>(.*?)</a>}mi.freeze
        # The date a heading ends with, as eight digits: `20251118`.
        HEADING_DATE = /(\d{8})\s*\z/.freeze
        # The Safety Management System standard's designation inside its own
        # heading, which states the document's whole name around it
        # (`SMS Standard SM 0001 Issue C`, `SM 0001.01 Supplement …`).
        SM_DESIGNATION = /\b(SM[\s-]+\d+(?:\.\d+)?(?:\s+Issue\s+\S+)?)/i.freeze
        # A page's own headline, and the site's title tag.
        HEADLINE = %r{<h1[^>]*>(.*?)</h1>}mi.freeze

        dataset "asd-stan"
        pubid_flavor :AsdStan
        item_class Relaton::AsdStan::Item
        display "ASD-STAN"
        source_url "#{SITE}/standards-specifications/"
        default_prefix "ASD-STAN"
        index_name "index-v2"
        # The repository publishes **no legacy index**: it postdates the pubid
        # migration, so no released consumer reads an `index-v1` from it.
        derives_v1 false
        prune :guard

        # @param ctx [Context]
        # @return [Array<Record>] one record per document the four pages name
        # @raise [Errors::UpstreamChanged] a page that carries no heading
        # @raise [Errors::UpstreamError] a page could not be read
        def enumerate(ctx)
          [
            *sms_records(ctx), *s_series_records(ctx),
            *checklist_records(ctx), *ste_record(ctx),
          ]
        end

        # @param record [Record]
        # @param ctx [Context]
        # @return [Document]
        # @raise [Errors::UpstreamChanged] the entry could not be mapped
        def fetch(record, ctx)
          Document.new(
            item: Relaton::AsdStan::Parser.parse(record.raw),
            fetched_at: Date.today,
            source_url: record.url,
            provenance: { "record_id" => record.printed_id,
                          "listing" => record.raw["page"] },
          )
        rescue Errors::Error
          raise
        rescue StandardError => e
          raise Errors::UpstreamChanged,
                "#{record.printed_id}: the listing entry could not be mapped " \
                "(#{e.class}: #{e.message})"
        end

        private

        #
        # The SMS standard's documents: its issues and its supplement. A
        # heading states the document's whole name with the designation inside
        # it (`SMS Standard SM 0001 Issue C`), and ends with an eight-digit
        # date — the document's date, which no other listing page states.
        #
        # @param ctx [Context]
        # @return [Array<Record>]
        # @raise [Errors::UpstreamChanged] a page with no linked heading
        #
        def sms_records(ctx)
          page = LISTINGS.fetch("sms")
          linked_headings(ctx, page).map do |name, href|
            date = name[HEADING_DATE, 1]
            name = name.sub(HEADING_DATE, "").strip
            record_for(name[SM_DESIGNATION, 1] || name, name, href,
                       page: page, date: date && dated(date))
          end
        end

        #
        # The S-Series software evaluation checklists. A checklist's name is
        # also its designation (`ASD S Series Checklist S1000D (V.1.0)`), a
        # form the grammar has no rule for: the record is written and left out
        # of the index, which is what an unreadable designation does everywhere
        # else in the fleet. A heading here states no date.
        #
        # @param ctx [Context]
        # @return [Array<Record>]
        # @raise [Errors::UpstreamChanged] a page with no linked heading
        #
        def checklist_records(ctx)
          page = LISTINGS.fetch("checklists")
          linked_headings(ctx, page).map do |name, href|
            record_for(name, name, href, page: page)
          end
        end

        #
        # The linked headings a listing page carries: each document's name and
        # the file it links.
        #
        # @param ctx [Context]
        # @param page [String] the listing page's URL
        # @return [Array<Array(String, String)>] name and file URL
        # @raise [Errors::UpstreamChanged] a page with no linked heading
        #
        def linked_headings(ctx, page)
          body = ctx.http.get(page).body.to_s
          headings = body.scan(HEADING)
          if headings.empty?
            raise Errors::UpstreamChanged, "#{page}: the page carries no linked heading"
          end

          headings.map { |href, markup| [text_of(markup), unescape(href)] }
        end

        #
        # The S-Series specifications: the page links one site per
        # specification and names it nowhere, so the designation is the token
        # the site headlines its own title sentence with (`SX000i is an
        # international …` — the site's own case, which a slug loses), and the
        # title is that sentence minus its subject. A site that headlines
        # nothing the designation shape holds is keyed by its slug instead.
        #
        # @param ctx [Context]
        # @return [Array<Record>]
        # @raise [Errors::UpstreamChanged] a page that links no specification,
        #   or a site that headlines nothing
        #
        def s_series_records(ctx)
          page = LISTINGS.fetch("s-series")
          slugs = ctx.http.get(page).body.to_s.scan(S_SERIES_LINK).flatten.uniq
          if slugs.empty?
            raise Errors::UpstreamChanged, "#{page}: the page links no specification"
          end

          slugs.map do |slug|
            url = "#{S_SERIES_SITE}#{slug}/"
            headline = text_of(ctx.http.get(url).body.to_s[HEADLINE, 1].to_s)
            if headline.empty?
              raise Errors::UpstreamChanged, "#{url}: the site headlines nothing"
            end

            designation = headline.split(" ").first
            designation = slug.upcase unless designation.match?(DESIGNATION_SHAPE)
            record_for(designation, headline, url, page: page)
          end
        end

        # STE headlines its designation and its name as one headline
        # (`ASD-STE100 Simplified Technical English`) and states no issue.
        #
        # @param ctx [Context]
        # @return [Array<Record>]
        # @raise [Errors::UpstreamChanged] a page that headlines nothing
        #
        def ste_record(ctx)
          page = LISTINGS.fetch("ste")
          headline = text_of(ctx.http.get(page).body.to_s[HEADLINE, 1].to_s)
          if headline.empty?
            raise Errors::UpstreamChanged, "#{page}: the page headlines nothing"
          end

          designation, _, title = headline.partition(" ")
          [record_for(designation, title.strip, page, page: page)]
        end

        # @param designation [String] the designation as the page states it
        # @param title [String] the document's name
        # @param url [String] the document's own file or page
        # @param page [String] the listing page it was read off
        # @param date [String, nil] `2025-11-18`
        # @return [Record]
        def record_for(designation, title, url, page:, date: nil)
          printed = Relaton::AsdStan::Designation.for(designation).canonical
          Record.new(
            id: printed,
            url: url,
            raw: { "designation" => designation, "title" => title,
                    "url" => url, "page" => page, "date" => date },
          )
        end

        # @param markup [String] a heading's inner markup
        # @return [String] its text, tags stripped and whitespace collapsed
        def text_of(markup)
          strip_tags(unescape(markup.to_s)).gsub(/\s+/, " ").strip
        end

        # @param text [String] markup with HTML entities
        # @return [String]
        def unescape(text)
          Relaton::Core::Escape.unescape_html(text)
        end

        # Tags are stripped **after** the entities are decoded: a heading that
        # states a literal `&lt;script&gt;` decodes to markup, and no record may
        # carry an element. The scan skips everything between a `<` and the `>`
        # that closes it, nesting included, so text that decodes to
        # `<scr<script>ipt>` leaves `ipt` and no element behind.
        #
        # @param text [String] decoded markup
        # @return [String]
        def strip_tags(text)
          depth = 0
          text.each_char.with_object(+"") do |char, out|
            if char == "<" then depth += 1
            elsif char == ">"
              depth -= 1 if depth.positive?
            elsif depth.zero?
              out << char
            end
          end
        end

        # @param text [String] a heading's eight-digit date, `20251118`
        # @return [String, nil] `2025-11-18`, nil when it is not a date
        def dated(text)
          Date.strptime(text, "%Y%m%d").to_s
        rescue ArgumentError, TypeError
          nil
        end
      end
    end
  end
end

# frozen_string_literal: true

require "date"

# The flavor's designation and parser: the adapter maps a document page through
# them (relaton lazy-loads a flavor, and naming these constants is what loads
# them).
require "relaton/amca"

module Relaton
  module Fetch
    module Adapters
      #
      # AMCA — the Air Movement and Control Association's standards and
      # publications, as `relaton-data-amca` publishes them.
      #
      # A **sitemap** dataset (`mode :enumerable`): AMCA publishes no API and no
      # search, but its own sitemap (`https://www.amca.org/sitemap.xml`) lists
      # every document it publishes — 46 documents under
      # `/publish/publications-and-standards/` at the 2026-12-27 count: the
      # standards, the ANSI-approved standards, the 99-series standards
      # handbook, and the application manuals and program documents it publishes
      # as publications. There is no Crossref source: AMCA deposits no DOIs.
      #
      # Each document's own page states its designation and title in one
      # heading (`<h1>ANSI/AMCA Standard 208-18  | Calculation of the Fan
      # Energy Index</h1>`), which is all a record needs: the edition year is
      # the year the designation states. 46 document pages and one sitemap, at
      # one request a second. See docs/adapters/amca.md.
      #
      class Amca < Adapter
        SITE = "https://www.amca.org/".freeze
        SITEMAP = "#{SITE}sitemap.xml".freeze
        # The sitemap entries that are documents; the rest of the sitemap is
        # the association's own pages (member news, certified companies,
        # courses).
        DOCUMENTS = %r{\A#{Regexp.escape SITE}publish/publications-and-standards/.+\.html?\z}i.freeze

        # A sitemap entry, and a document page's own headline.
        LOCATOR = %r{<loc>\s*([^<]+?)\s*</loc>}i.freeze
        HEADLINE = %r{<h1[^>]*>(.*?)</h1>}mi.freeze
        # The byte-order mark AMCA's sitemap carries **inside** one document
        # address (`amca-﻿standard-210-07-…`): invisible junk, not part of the
        # page's name.
        BOM = "﻿".freeze

        #
        # A sitemap entry as a requestable address. Three of AMCA's document
        # addresses are not ASCII — one carries a byte-order mark inside it,
        # two an em dash in the page's own name — and no URI parser accepts
        # either. The mark is dropped; a non-ASCII character is part of the
        # address, and is percent-encoded the way a browser requests it.
        #
        # @param loc [String] a `<loc>` entry
        # @return [String]
        #
        def self.address(loc)
          URI::RFC3986_Parser.new.escape(loc.to_s.strip.delete(BOM))
        end

        dataset "amca"
        pubid_flavor :Amca
        item_class Relaton::Amca::Item
        display "AMCA"
        source_url SITEMAP
        default_prefix "AMCA"
        index_name "index-v2"
        # The repository publishes **no legacy index**: it postdates the pubid
        # migration, so no released consumer reads an `index-v1` from it.
        derives_v1 false
        prune :guard

        # @param ctx [Context]
        # @return [Array<Record>] one record per document the sitemap names
        # @raise [Errors::UpstreamChanged] a sitemap that names no document
        # @raise [Errors::UpstreamError] the sitemap could not be read
        def enumerate(ctx)
          urls = ctx.http.get(SITEMAP).body.to_s.scan(LOCATOR).flatten
                                      .map { |loc| self.class.address(loc) }
                                      .grep(DOCUMENTS).uniq
          if urls.empty?
            raise Errors::UpstreamChanged, "#{SITEMAP}: the sitemap names no document"
          end

          urls.filter_map { |url| record_for(url, ctx) }
        end

        # @param record [Record]
        # @param ctx [Context]
        # @return [Document]
        # @raise [Errors::UpstreamChanged] the page could not be mapped
        def fetch(record, ctx)
          Document.new(
            item: Relaton::Amca::Parser.parse(record.raw),
            fetched_at: Date.today,
            source_url: record.url,
            provenance: { "record_id" => record.printed_id },
          )
        rescue Errors::Error
          raise
        rescue StandardError => e
          raise Errors::UpstreamChanged,
                "#{record.printed_id}: the document page could not be mapped " \
                "(#{e.class}: #{e.message})"
        end

        private

        # One document page, read for the heading it states. A page that
        # headlines no designation (`comments.html`, a listing page the
        # sitemap names beside its documents) is skipped, not failed: it is not
        # a document.
        #
        # @param url [String] a document page
        # @param ctx [Context]
        # @return [Record, nil]
        def record_for(url, ctx)
          body = ctx.http.get(url).body.to_s
          heading = text_of(body[HEADLINE, 1].to_s)
          designation, title = Relaton::Amca::Designation.heading(heading)
          unless designation.match?(/\A(?:ANSI\/)?AMCA\b/i)
            ctx.logger.info("skipping #{url}: the page headlines no designation")
            return nil
          end

          Record.new(
            id: Relaton::Amca::Designation.for(designation).canonical,
            url: url,
            raw: { "designation" => designation, "title" => title, "url" => url },
          )
        end

        # @param markup [String] a headline's inner markup
        # @return [String] its text, tags stripped and whitespace collapsed
        def text_of(markup)
          strip_tags(Relaton::Core::Escape.unescape_html(markup.to_s))
            .gsub(/\s+/, " ").strip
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
      end
    end
  end
end

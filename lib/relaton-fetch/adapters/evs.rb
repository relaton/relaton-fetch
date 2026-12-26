# frozen_string_literal: true

require "date"

# HttpPage: the flavor scrapers parse an already-fetched page through it.
require "relaton/core/http_agent"

module Relaton
  module Fetch
    module Adapters
      #
      # EVS — the Estonian Centre for Standardisation's catalogue, as
      # `relaton-data-evs` publishes it.
      #
      # A **ported** dataset (`mode :enumerable`): the repository's own
      # `EvsFetcher` (its `Catalog`, `Build`, `YamlStore` and `Indexer`) is this
      # adapter now.
      #
      # What `crawler.rb` does today, kept exactly:
      #
      #   urls = EvsFetcher::Catalog.urls(shard: options[:shard])
      #   urls = urls.first(options[:limit]) if options[:limit]
      #   EvsFetcher::Build.run(store:, urls:, force: options[:force])
      #   EvsFetcher::Indexer.build(...)   # skipped under --reindex
      #
      # The sitemap is the enumeration, the page parse is `fetch`, and both
      # indexes are the pipeline's. `--limit`, `--force` and `--workers` are the
      # uniform flags; `--shard` and `--reindex` are the adapter's own.
      #
      # Three behaviours are load-bearing and are kept: a page whose record was
      # fetched on or after the sitemap's `lastmod` is **not requested again**
      # (so the daily run re-fetches only what changed), a page that is not a
      # publication is **skipped rather than failed**, and the crawl **never
      # deletes** (`prune :none`).
      #
      # See docs/adapters/evs.md.
      #
      class Evs < Adapter
        dataset "evs"
        pubid_flavor :Evs
        item_class Relaton::Evs::Item
        display "EVS"
        source_url "https://www.evs.ee"
        default_prefix "EVS"
        index_name "index-v2"
        # The repository publishes both flavours: `index-v1` is the printed
        # designation, `index-v2` the structured Pubid::Evs id.
        derives_v1 true
        prune :none
        extra_options({
          "shard" => {
            type: :numeric,
            desc: "crawl only sitemap shard N (1-based; a partial crawl)",
          },
          "reindex" => {
            type: :boolean,
            desc: "skip the crawl and rebuild the indexes over data/ (the repository's --reindex)",
          },
        })

        DOMAIN = "https://www.evs.ee".freeze
        SITEMAP_INDEX = "#{DOMAIN}/sitemap.xml".freeze
        # Only the English product pages: the `/et/` pages are the same
        # publications in Estonian (the flavor's slug derives the locale from
        # the language suffix), and the remaining sitemap URLs are shop chrome.
        PRODUCT_URL = %r{\A#{DOMAIN}/en/evs-}.freeze
        # A sitemap <url> entry. The loc is the Estonian page; the English one
        # rides an xhtml:link alternate (some entries list it as the loc).
        URL_BLOCK = %r{<url>(.*?)</url>}m.freeze
        LASTMOD = %r{<lastmod>([^<]+)</lastmod>}.freeze
        LOC = %r{<loc>([^<]+)</loc>}.freeze
        XHTML_HREF = %r{href="([^"]+)"}.freeze
        SHARD_LOC = %r{<loc>([^<]+sitemap-\d+\.xml)</loc>}.freeze

        # The shop's product description is HTML whose prose is separated by
        # markup, and `#text` on an element joins text nodes with nothing
        # between them: `sectors.<br />This` came out `sectors.This`, and a
        # description wrapped every 60-odd characters came out
        # `classificationprocedures`, `andcomponents`, `tobemeasured`. A
        # boundary between blocks is a word boundary, so the page is given a
        # space there before the flavor's scraper reads it; the runs that
        # leaves behind are collapsed to one space.
        BREAK_TAG = %r{<br\s*/?>}i.freeze
        BLOCK_TAG = %r{
          (</?(?:p|div|li|ul|ol|dl|dt|dd|td|th|tr|table|h[1-6]
                |blockquote|section|article|pre)\b[^>]*>)
        }xi.freeze
        SPACE_RUN = /\s+/.freeze

        # windows-1252's C1 range, as the characters those bytes are. The shop
        # declares no charset in its Content-Type and has served its pages as
        # windows-1252: a body read raw turns each single-byte quotation mark
        # into a C1 control (0x93 -> U+0093, 0x96 -> U+0096), which Psych
        # refuses to emit — so the record is written, and the index build over
        # the corpus fails. The five bytes windows-1252 leaves undefined become
        # U+FFFD.
        CP1252_C1 = (0x80..0x9f).to_h do |byte|
          decoded =
            begin
              byte.chr(Encoding::Windows_1252).encode(Encoding::UTF_8)
            rescue Encoding::UndefinedConversionError
              "\uFFFD"
            end
          [byte.chr(Encoding::UTF_8), decoded]
        end.freeze

        #
        # Every English product page the sitemap lists, one record each, in
        # sitemap order — with the sitemap's `lastmod` as the record's date,
        # which is what `--since` filters on.
        #
        # @param ctx [Context]
        # @return [Array<Record>]
        #
        def enumerate(ctx)
          return [] if reindex?(ctx)

          urls(ctx, shard: shard(ctx)).map do |url, lastmod, slug|
            Record.new(
              # The sitemap carries no designation: the page's own heading is
              # the printed identifier, and `fetch` hands it to the document.
              # The slug is the row's stable identity — and the published file's
              # name.
              id: slug,
              url: url,
              updated_at: lastmod,
              raw: { "slug" => slug, "lastmod" => lastmod },
            )
          end
        end

        #
        # One product page, parsed by the flavor's own Scraper.
        #
        # Answers the stored document when the record is fresh (fetched on or
        # after the day the sitemap says the page last changed), so the daily
        # crawl re-fetches only what changed. Answers `nil` for a page that is
        # not a publication: counted as skipped, never as a failure.
        #
        # @param record [Record]
        # @param ctx [Context]
        # @return [Document, nil] nil to skip
        # @raise [Errors::UpstreamChanged] the page carries no identifier
        # @raise [Errors::UpstreamError] the page could not be read
        #
        def fetch(record, ctx)
          return fresh_document(record, ctx) if !ctx.options.force && fresh?(record, ctx)

          item = parse_page(record, ctx)
          unless document_id(item)
            raise Errors::UpstreamChanged,
                  "#{record.url}: the product page carries no identifier"
          end
          return nil unless publication?(item, record, ctx)

          Document.new(
            item: item,
            fetched_at: Date.today,
            source_url: record.url,
            provenance: { "record_id" => document_id(item), "file_name" => record.raw["slug"] },
          )
        end

        #
        # The repository's own file name: the sitemap slug
        # (`evs-en-18216-2026`), which is not always a slugging of the printed
        # designation — a consolidated adoption's `+A1` becomes `-a1`, not
        # `-plus-a1`.
        #
        # @param doc [Document]
        # @return [String]
        #
        def file_name_for(doc)
          doc.provenance && doc.provenance["file_name"] || self.class.slug_for(doc.printed_id.to_s)
        end

        #
        # The legacy row of an implicitly adopted IEC standard.
        #
        # An EVS national adoption of a CENELEC EN that adopts an IEC document
        # (the 517 `EVS-EN 60052:2003`-style records) carries the adopted IEC
        # document in its `base` chain. A settled pubid **derives**
        # `implicit_adoption: true` on that chain from the designation, and the
        # rebuild keys the row on the hash that carries it; the rows the legacy
        # indexer wrote — the vocabulary this corpus published before the
        # derivation — do not carry the flag, so a rebuild drops them (517 rows
        # over 517 files on the 2026-12-25 cutover: 45,766 rows to 45,249).
        # This hook answers that pre-derivation shape: the same parsed
        # identifier with the derived flag cleared, which serializes to exactly
        # the hash the legacy row holds.
        #
        # A record that never derived the flag (every other adoption, and every
        # designation without an adopted IEC base) never had a second row, and
        # gets none.
        #
        # @param item [Relaton::Evs::Item] the stored record
        # @return [Array<Pubid::Evs::Identifier>] the legacy row's id, or none
        #
        def index_aliases(item)
          docid = item.docidentifier.find(&:primary) || item.docidentifier.first
          pubid = parse_pubid(docid.content.to_s) if docid
          legacy = implicit_adoption_alias(pubid)
          legacy ? [legacy] : []
        rescue Pubid::Errors::Error
          # A designation pubid cannot read is already reported once, as a
          # record left out of the index; it has no alias row to lose as well.
          []
        end

        private

        # @param pubid [Pubid::Evs::Identifier, nil]
        # @return [Pubid::Evs::Identifier, nil] the same identifier with the
        #   derived `implicit_adoption` flag cleared, when it carries one
        def implicit_adoption_alias(pubid)
          base = pubid&.base
          return unless base.respond_to?(:implicit_adoption) && base.implicit_adoption

          base.implicit_adoption = nil
          pubid
        end

        # @return [Array<[String, String, nil]>] [url, lastmod, slug]
        def urls(ctx, shard:)
          list = shard ? [shards(ctx)[shard - 1]].compact : shards(ctx)
          list.flat_map { |document| parse_shard(get(ctx, document)) }
              .group_by(&:first)
              .map do |url, entries|
                [url, entries.filter_map { |_u, modified, _s| modified }.max, entries.first.last]
              end
        end

        # @return [Array<String>] the shard documents of the sitemap index
        def shards(ctx)
          get(ctx, SITEMAP_INDEX).scan(SHARD_LOC).flatten.map(&:strip)
        end

        def parse_shard(body)
          body.scan(URL_BLOCK).flatten.filter_map do |block|
            lastmod = block[LASTMOD, 1]&.strip
            candidates = block.scan(LOC).flatten + block.scan(XHTML_HREF).flatten
            url = candidates.map(&:strip).find { |candidate| candidate.match?(PRODUCT_URL) }
            next unless url

            [url, lastmod, slug_of(url)]
          end
        end

        # "https://www.evs.ee/en/evs-en-18216-2026" -> "evs-en-18216-2026"
        def slug_of(url)
          url.delete_prefix("#{DOMAIN}/en/").delete_suffix("/")
        end

        def get(ctx, url)
          ctx.http.get(url).body
        end

        # A page is fresh when its record was fetched on or after the day the
        # sitemap says it last changed; a page without a lastmod is re-fetched
        # only when no record exists.
        def fresh?(record, ctx)
          name = record.raw["slug"]
          return false unless ctx.store.exist?(name)

          fetched = fetched_on(ctx, name)
          return false unless fetched

          changed = parse_date(record.raw["lastmod"])
          changed ? fetched >= changed : true
        end

        # @return [Document, nil]
        def fresh_document(record, ctx)
          name = record.raw["slug"]
          item = self.class.resolved_item_class.from_yaml(ctx.store.read(name))
          Document.new(
            item: item,
            fetched_at: Date.today,
            source_url: record.url,
            provenance: { "record_id" => document_id(item), "file_name" => name },
          )
        end

        def fetched_on(ctx, name)
          value = ctx.store.load(name)&.dig("fetched")
          parse_date(value)
        end

        def parse_date(value)
          Date.parse(value.to_s)
        rescue ArgumentError, TypeError
          nil
        end

        # @return [Relaton::Evs::ItemData]
        def parse_page(record, ctx)
          page = ctx.http.get(record.url)
          document = Relaton::Core::HttpPage.new(page_html(page), uri: record.url)
          Relaton::Evs::Scraper.parse_doc(document, url: record.url)
        end

        # The page as UTF-8 HTML with its block boundaries spaced: the two
        # repairs the shop's markup needs before any text is read off it.
        #
        # @param response [Relaton::Fetch::HTTP::Response]
        # @return [String]
        def page_html(response)
          spaced(decode(response)).gsub(SPACE_RUN, " ")
        end

        # The body as UTF-8: as UTF-8 when its bytes are UTF-8; else in the
        # charset the response (or the page's own meta) declares, else
        # windows-1252, which is what the shop serves without saying so. A
        # page that arrives already carrying the C1 range is one somebody else
        # mis-decoded — the same windows-1252 map puts its characters back.
        #
        # @param response [Relaton::Fetch::HTTP::Response]
        # @return [String]
        def decode(response)
          raw = response.body.to_s.dup
          utf8 = raw.force_encoding(Encoding::UTF_8)
          return c1_to_cp1252(utf8) if utf8.valid_encoding?

          encoding = declared_encoding(response, raw) || Encoding::Windows_1252
          raw.force_encoding(encoding).encode(Encoding::UTF_8, invalid: :replace, undef: :replace)
        end

        # @param response [Relaton::Fetch::HTTP::Response]
        # @param raw [String] the undecoded body
        # @return [Encoding, nil] the declared non-UTF-8 charset, if any
        def declared_encoding(response, raw)
          names = [
            response.headers&.[]("content-type").to_s[/charset\s*=\s*["']?([\w.:-]+)/i, 1],
            raw.b[/<meta[^>]+charset\s*=\s*["']?([\w.:-]+)/i, 1],
          ]
          names.compact.each do |name|
            encoding =
              begin
                Encoding.find(name)
              rescue ArgumentError
                next
              end
            return encoding unless encoding == Encoding::UTF_8
          end
          nil
        end

        # @param text [String] UTF-8
        # @return [String] the C1 code points read back as windows-1252
        def c1_to_cp1252(text)
          return text unless text.match?(/\u0080-\u009f/)

          text.gsub(/\u0080-\u009f/, CP1252_C1)
        end

        # @param html [String]
        # @return [String] block boundaries turned into word breaks
        def spaced(html)
          html.gsub(BREAK_TAG, " ").gsub(BLOCK_TAG) { |tag| " #{tag} " }
        end

        # The catalogue carries non-publication pages whose heading becomes a
        # "docidentifier": newsletter issues, committee registrations, news
        # posts. A record the pubid grammar cannot parse AND that lacks the
        # product regions (no title, no ICS) is invisible to every consumer
        # downstream and only pollutes the corpus — skip it. A page with product
        # data stays even when its id is unparseable: the grammar's gaps are
        # reported, not a reason to drop real standards.
        def publication?(item, record, ctx)
          docid = item.docidentifier.find(&:primary) || item.docidentifier.first
          begin
            Relaton::Evs::Bibliography.parse docid&.content
          rescue Pubid::Errors::Error, TypeError => e
            if item.title.empty? || Array(item.ext&.ics).empty?
              ctx.logger.warn("skipping #{record.url}: not a publication " \
                              "(#{docid&.content.inspect}: #{e.message})")
              return false
            end
            ctx.logger.warn("keeping #{record.url}: unparseable identifier, " \
                            "but the page carries product data")
          end
          true
        end

        def document_id(item)
          docid = item.docidentifier.find(&:primary) || item.docidentifier.first
          docid&.content&.to_s
        end

        def reindex?(ctx)
          raw = ctx.options.extra[:reindex] || ctx.options.extra["reindex"]
          [true, "true", "1"].include?(raw)
        end

        def shard(ctx)
          raw = ctx.options.extra[:shard] || ctx.options.extra["shard"]
          Integer(raw) if raw.to_s.match?(/\A\d+\z/)
        end
      end
    end
  end
end

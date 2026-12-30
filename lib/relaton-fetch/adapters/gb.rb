# frozen_string_literal: true

require "date"

# HttpPage: the flavor scraper parses an already-fetched detail page through it.
require "relaton/core/http_agent"
# `relaton/gb` loads the flavor's model, bibliography and hits but not its
# page scraper; the adapter calls `GbScraper.scrapped_data` per record, so it
# loads that file itself — a spec that required the scraper hid the miss until
# the nightly ran in a fresh bundle (relaton-data-gb, 2026-12-25).
require "relaton/gb/gb_scraper"

module Relaton
  module Fetch
    module Adapters
      #
      # GB — China's national standards catalogue on openstd.samr.gov.cn, as
      # `relaton-data-gb` publishes it.
      #
      # A **ported** dataset (`mode :enumerable`): the repository's own
      # `GbFetcher` (its `Catalog`, `Build`, `YamlStore` and `Indexer`) is this
      # adapter now. All per-page parsing stays in the gem's `GbScraper`, exactly
      # as it did: the adapter enumerates the catalogue, fetches each hit's
      # detail page through the crawl's own agent, and hands the page to
      # `GbScraper.scrapped_data`.
      #
      # A second source, jianbiaoku.com ({Jianbiaoku}), carries the
      # engineering-construction national standards (GB/GB-T/GB-Z 5xxxx) that
      # openstd excludes. A full crawl enumerates it alongside the openstd
      # catalogue and builds each book's record from its book page and first
      # chapter preamble; `--types` restricts the crawl to openstd (a partial
      # crawl), as the repository's own crawler did.
      #
      # What `crawler.rb` does today, kept exactly:
      #
      #   GbFetcher::JianbiaokuBuild.run(prune: true, types:, limit:, workers:, page_workers:)
      #   GbFetcher::Build.run(prune: true, types:, limit:, workers:, page_workers:)
      #
      # `--limit` and `--workers` are the uniform flags; `--types` and
      # `--page-workers` are the adapter's own. The prune is the pipeline's
      # `:guard` policy, which is the repository's own 90% ratio guard seen from
      # the other side (refuse to delete more than a tenth without `--force`),
      # and a partial crawl deletes nothing.
      #
      # See docs/adapters/gb.md.
      #
      class Gb < Adapter
        autoload :Jianbiaoku, "relaton-fetch/adapters/gb/jianbiaoku"

        dataset "gb"
        pubid_flavor :Gb
        item_class Relaton::Gb::Item
        display "GB"
        source_url "https://openstd.samr.gov.cn/bzgk/std/std_list"
        default_prefix "Chinese Standard"
        index_name "index-v2"
        # The repository publishes **no legacy index**: it postdates the pubid
        # migration, so no released consumer reads an `index-v1` from it.
        derives_v1 false
        prune :guard
        extra_options({
          "types" => {
            type: :string,
            desc: "restrict to catalogue p.p1 filter values, comma-separated " \
                  "(1 mandatory GB, 2 recommended GB/T, 3 guidance GB/Z)",
          },
          "page_workers" => {
            type: :numeric,
            desc: "concurrent listing-page fetches (default 6)",
          },
        })

        #
        # Every hit the catalogues list, one record each, de-duplicated by code:
        # the openstd catalogue can list a code twice (a withdrawn and a current
        # row) and one file must hold one document. A full crawl (no `--types`)
        # adds the jianbiaoku engineering-construction books, de-duplicated by
        # book id and by base designation (the newest listing row wins).
        #
        # @param ctx [Context]
        # @return [Array<Record>]
        #
        def enumerate(ctx)
          seen = {}
          records = []
          types = types(ctx)
          workers = page_workers(ctx)
          Catalog.each_page(ctx.http, types: types || Catalog::TYPES, workers: workers || Catalog::PAGE_WORKERS) do |_type, _page, _pages, hits|
            hits.each do |hit|
              next if seen.key?(hit.docref)

              seen[hit.docref] = true
              records << Record.new(
                id: hit.docref,
                url: "#{Relaton::Gb::GbScraper::DOC_URL}#{hit.pid}",
                # The release date is the listing's own; it is what `--since`
                # filters on.
                updated_at: hit.release_date,
                raw: { "hit" => hit },
              )
            end
          end
          return records if types

          Jianbiaoku.select_books(ctx.http, workers: workers || Jianbiaoku::PAGE_WORKERS).each do |book, docid|
            next if seen.key?(docid.to_s)

            seen[docid.to_s] = true
            records << Record.new(
              id: docid.to_s,
              url: Jianbiaoku.book_url(book.id),
              # The listing's update date is what `--since` filters on.
              updated_at: Jianbiaoku.date_of(book.updated_at),
              raw: { "jianbiaoku" => book.id, "book" => book, "docid" => docid },
            )
          end
          records
        end

        #
        # One document: an openstd hit is parsed by the gem's `GbScraper` from
        # the detail page this crawl fetched; a jianbiaoku record is built from
        # its book page's metadata and first chapter preamble.
        #
        # @param record [Record]
        # @param ctx [Context]
        # @return [Document]
        # @raise [Errors::UpstreamChanged] the page carries no readable data
        #
        def fetch(record, ctx)
          return fetch_jianbiaoku(record, ctx) if record.raw&.key?("jianbiaoku")

          hit = record.raw["hit"]
          source = "#{Relaton::Gb::GbScraper::DOC_URL}#{hit.pid}"
          response = ctx.http.get(source)
          page = Relaton::Core::HttpPage.new(response.body, uri: source)
          item = Relaton::Gb::ItemData.new(**Relaton::Gb::GbScraper.scrapped_data(page, source, hit))
          # No crawl date: an unchanged record stays byte-identical, so a daily
          # crawl commits only real changes.
          item.fetched = nil
          normalize_ccs(item)
          normalize_ics(item)
          Document.new(item: item, fetched_at: Date.today, source_url: source)
        rescue Errors::UpstreamError, Errors::UpstreamChanged
          raise
        rescue StandardError => e
          raise Errors::UpstreamChanged,
                "#{record.printed_id}: the detail page carries no readable data " \
                "(#{e.class}: #{e.message})"
        end

        #
        # The repository's own file name: the code, lower-cased, with every
        # punctuation run as one dash.
        #
        # @param doc [Document]
        # @return [String]
        #
        def file_name_for(doc)
          doc.printed_id.to_s.downcase.gsub(/[.,\s\/:()\-—]+/, "-").delete_suffix("-")
        end

        private

        # The portal's CCS column occasionally prints a code the cnccs reference
        # data cannot resolve: lower case ("k04", "a18") or a code missing from
        # the dataset ("L49", "LO6"). CCS codes are upper-case by definition, so
        # upper-case the code; a code still unknown to cnccs is dropped from the
        # record (the document is still written, without its classification).
        def normalize_ccs(item)
          ccs = item.ext&.ccs
          return unless ccs.is_a?(Array)

          ccs.each { |entry| entry.code = entry.code.upcase if entry.code.is_a?(String) }
          ccs.select! { |entry| ccs_resolvable?(entry.code) }
        end

        def ccs_resolvable?(code)
          require "cnccs"

          Cnccs.fetch(code)
          true
        rescue StandardError
          false
        end

        # Some detail pages leave the ICS field empty; the scraper then builds an
        # ICS with a blank code, which serializes as `ics: []` and does not
        # round-trip. Drop the blank-code entry before writing.
        def normalize_ics(item)
          ics = item.ext&.ics
          return unless ics.is_a?(Array)

          item.ext.ics = ics.reject { |entry| entry.code.to_s.strip.empty? }
        end

        # p.p1 filter values: 1 mandatory (GB), 2 recommended (GB/T),
        # 3 guidance technical documents (GB/Z). Nil when `--types` is not
        # given (a full crawl: both openstd and jianbiaoku).
        def types(ctx)
          raw = ctx.options.extra[:types] || ctx.options.extra["types"]
          return if raw.to_s.strip.empty?

          raw.to_s.split(",").map { |value| Integer(value.strip, 10) }
        end

        # The concurrent listing-page fetches, or nil when `--page-workers` is
        # not given (each catalogue then applies its own default).
        def page_workers(ctx)
          raw = ctx.options.extra[:page_workers] || ctx.options.extra["page_workers"]
          raw.to_s.match?(/\A\d+\z/) ? Integer(raw, 10) : nil
        end

        # One jianbiaoku book: its book page carries the title and printed
        # designation (meta keywords), the first chapter's preamble the
        # announcement date and approving ministry. Only bibliographic metadata
        # is recorded — never the standard's text.
        #
        # @param record [Record]
        # @param ctx [Context]
        # @return [Document]
        def fetch_jianbiaoku(record, ctx)
          book_id = record.raw["jianbiaoku"]
          docid = record.raw["docid"]
          book = record.raw["book"]
          source = Jianbiaoku.book_url(book_id)
          page = Jianbiaoku.parse_book(Jianbiaoku.get(ctx.http, source), book_id)
          text = if page[:chapter_id]
                   Jianbiaoku.text_of(Jianbiaoku.get(ctx.http, Jianbiaoku.chapter_url(book_id, page[:chapter_id])))
                 else
                   ""
                 end
          item = Jianbiaoku.build_item(
            docid: docid,
            title: Jianbiaoku.clean_title(page[:title] || book.title),
            designation: page[:designation] || book.designation,
            published: Jianbiaoku.published_on(text),
            publisher: Jianbiaoku.publisher_of(text),
            source: source,
          )
          # No crawl date: an unchanged record stays byte-identical, as for the
          # openstd records.
          item.fetched = nil
          Document.new(item: item, fetched_at: Date.today, source_url: source)
        rescue Errors::UpstreamError, Errors::UpstreamChanged
          raise
        rescue StandardError => e
          raise Errors::UpstreamChanged,
                "#{record.printed_id}: the book page carries no readable data " \
                "(#{e.class}: #{e.message})"
        end

        #
        # The std_list catalogue: every national standard by type (`p.p1`), paged
        # `page`/`pageSize`, with the page's own script carrying the page count
        # (`var count = N` — pages, not rows). Each row gives the 32-hex hcno that
        # keys the detail page (`newGbInfo?hcno=`), the code, the status and the
        # release date — the same fields `GbScraper.scrapped_data` reads.
        #
        module Catalog
          BASE_URL = "https://openstd.samr.gov.cn/bzgk/std/std_list".freeze
          TYPES = [1, 2, 3].freeze
          # 200 rows is the largest page the portal answers quickly (a
          # 1000-row page takes minutes).
          PAGE_SIZE = 200
          # The portal is slow per page (tens of seconds), so the remaining pages
          # of a type are fetched concurrently rather than one after another.
          PAGE_WORKERS = 6
          ROW_XPATH = "//table[contains(@class, 'result_list')]/tbody[2]/tr".freeze
          PAGES_RE = /var count = (\d+)/.freeze
          PID_RE = /[0-9A-F]+/.freeze

          module_function

          # Yield each listing page as `[type, page, pages, hits]`. `pages` is
          # nil when the page did not carry the page count; the walk then stops
          # on the first page with no rows.
          #
          # Page 1 of each type is fetched first (it carries the page count); the
          # rest of that type's pages are fetched in `workers` concurrent threads
          # and yielded as they arrive.
          #
          # @param http [HTTP] the crawl's agent
          # @yieldparam type [Integer]
          # @yieldparam page [Integer]
          # @yieldparam pages [Integer, nil]
          # @yieldparam hits [Array<Relaton::Gb::Hit>]
          def each_page(http, types: TYPES, workers: PAGE_WORKERS, &block)
            return enum_for(:each_page, http, types: types, workers: workers) unless block

            types.each do |type|
              html = get(http, page_url(type, 1))
              pages = page_count(html)
              block.call(type, 1, pages, parse_hits(html))
              next unless pages && pages > 1

              each_remaining_page(http, type, pages, workers) do |page, hits|
                block.call(type, page, pages, hits)
              end
            end
          end

          # @param type [Integer]
          # @param page [Integer]
          # @return [String]
          def page_url(type, page)
            "#{BASE_URL}?page=#{page}&pageSize=#{PAGE_SIZE}" \
              "&p.p1=#{type}&p.p90=circulation_date&p.p91=desc"
          end

          # @param html [String]
          # @return [Integer, nil] the listing's page count
          def page_count(html)
            match = html.match(PAGES_RE)
            match && match[1].to_i
          end

          # @param html [String] a std_list page
          # @return [Array<Relaton::Gb::Hit>]
          def parse_hits(html)
            document = Relaton::Core::HttpPage.new(html)
            rows = document.xpath(ROW_XPATH)
            rows.filter_map { |row| parse_hit(row) }
          end

          # One result row: the code link's onclick carries the hcno, td[7] the
          # status and td[8] the release date — the columns GbScraper reads.
          def parse_hit(row)
            ref = row.at_xpath("./td[2]/a")
            return unless ref

            docref = ref.text.to_s.strip
            pid = ref[:onclick].to_s[PID_RE].to_s
            return if docref.empty? || pid.empty?

            status = row.at_xpath("./td[7]")&.text&.strip
            release = row.at_xpath("./td[8]")&.text&.strip
            Relaton::Gb::Hit.new(
              pid: pid, docref: docref, scraper: Relaton::Gb::GbScraper,
              status: status, release_date: release.to_s.empty? ? nil : release,
            )
          end

          # Yield pages 2..pages of one type concurrently.
          def each_remaining_page(http, type, pages, workers)
            tasks = Queue.new
            (2..pages).each { |page| tasks << page }
            tasks.close
            results = Queue.new
            threads = Array.new(workers) do
              Thread.new do
                # Queue#close makes pop return nil once the task queue drains.
                while (page = tasks.pop)
                  begin
                    results << [page, parse_hits(get(http, page_url(type, page)))]
                  rescue StandardError => e
                    results << [page, e]
                  end
                end
              end
            end

            remaining = pages - 1
            remaining.times do
              page, payload = results.pop
              raise payload if payload.is_a?(Exception)

              yield page, payload
            end
            threads.each(&:join)
          end

          def get(http, url)
            http.get(url).body
          end
        end
      end
    end
  end
end

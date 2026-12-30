# frozen_string_literal: true

require "uri"
require "relaton/core/http_agent"

module Relaton
  module Fetch
    module Adapters
      class Gb < Adapter
        #
        # 国标电子书库 (ebook.chinabuilding.com.cn), the e-book library of 中国建筑
        # 标准设计研究院 — one of the 住房和城乡建设部 designated engineering-
        # construction standards technical support units. Its catalogue covers
        # the engineering national standards (GB/GB-T/GB-Z 5xxxx) including
        # superseded editions and standards published before 2000, with
        # 发布日期, 实施日期, 废止日期 and the 现行/废止 status. Only the catalogue
        # metadata is read here; the full text is licensed and never accessed.
        #
        module Ebook
          BASE_URL = "https://ebook.chinabuilding.com.cn".freeze
          SEARCH_URL = "#{BASE_URL}/zbooklib/search".freeze
          # The 编号 prefixes that hold the GB/GB-T 5xxxx engineering standards.
          # (GB/Z 5xxxx has no records in the library.)
          QUERIES = ["GB5", "GB/T5"].freeze
          PAGE_WORKERS = 2
          PER_PAGE = 20

          # One catalogue row: the printed code (as the site spells it), title,
          # status, dates and the detail-page id.
          Entry = Data.define(
            :book_id, :url, :code, :title, :status, :published, :implemented, :abolished
          )

          module_function

          # @param query [String]
          # @param page [Integer]
          # @return [String]
          def search_url(query, page)
            "#{SEARCH_URL}?#{URI.encode_www_form(
              "SearchKey" => query, "SiteID" => 1, "contentType" => "book",
              "fieldType" => "Bookcode", "PageIndex" => page
            )}"
          end

          # @param book_id [String, Integer]
          # @return [String]
          def book_url(book_id)
            "#{BASE_URL}/zbooklib/book/detail/show?SiteID=1&bookID=#{book_id}"
          end

          # Yield every catalogue entry of the GB/GB-T 5xxxx queries, page by page.
          #
          # @param http [HTTP] the crawl's agent
          # @param workers [Integer]
          # @param queries [Array<String>]
          # @yieldparam entry [Entry]
          def each_entry(http, workers: PAGE_WORKERS, queries: QUERIES)
            return enum_for(:each_entry, http, workers: workers, queries: queries) unless block_given?

            queries.each do |query|
              first = get(http, search_url(query, 1))
              total = total_of(first)
              entries = parse_page(first)
              entries.each { |entry| yield entry }
              pages = [(total.to_f / PER_PAGE).ceil, 1].max
              next if pages < 2

              each_in_pool((2..pages).to_a, workers) do |page|
                begin
                  parse_page(get(http, search_url(query, page)))
                rescue StandardError => e
                  warn "ebook: #{query} page #{page}: #{e.message}"
                  []
                end
              end.each { |page_entries| page_entries.each { |entry| yield entry } }
            end
          end

          # The result count ("共952 条结果").
          #
          # @param html [String]
          # @return [Integer]
          def total_of(html)
            text = Relaton::Core::HttpPage.new(html)
                                    .at_xpath("//span[contains(@class, 'pageTotal')]")&.text.to_s
            text[/(\d+)/, 1].to_i
          end

          # @param html [String] one search result page
          # @return [Array<Entry>]
          def parse_page(html)
            Relaton::Core::HttpPage.new(html)
                                   .xpath("//div[contains(@class, 'bz_list')]")
                                   .filter_map { |block| parse_entry(block) }
          end

          # One result card: the guide links carry the code and title in their
          # title attributes (the visible text has <font> highlights); the
          # status and dates are the card's fields.
          #
          # @param block [Object] a Moxml node
          # @return [Entry, nil]
          def parse_entry(block)
            code_link = block.at_xpath("./div[1]/a")
            return unless code_link

            href = code_link[:href].to_s
            book_id = href[/bookID=(\d+)/, 1]
            return unless book_id

            title_link = block.at_xpath("./div[2]/a")
            Entry.new(
              book_id: book_id,
              url: book_url(book_id),
              code: (code_link[:title] || code_link.text).to_s.strip,
              title: (title_link&.[](:title) || title_link&.text).to_s.strip,
              status: status_of(block),
              published: date_field(block, "发布日期"),
              implemented: date_field(block, "实施日期"),
              abolished: date_field(block, "废止日期"),
            )
          end

          # @param block [Object]
          # @return [String, nil] 现行 / 废止 / ...
          def status_of(block)
            node = block.xpath("./div[contains(@class, 'search-resources')]/span").find do |span|
              !span[:class].to_s.include?("visible-xs")
            end
            status = node&.text.to_s.strip
            status.empty? ? nil : status
          end

          # @param block [Object]
          # @param label [String]
          # @return [String, nil] ISO date, nil for "-" or empty
          def date_field(block, label)
            node = block.xpath("./div").find { |div| div.text.to_s.include?(label) }
            match = node&.text.to_s.match(/(\d{4}-\d{2}-\d{2})/)
            match && match[1]
          end

          # GET through the crawl's agent, decoded to UTF-8.
          def get(http, url)
            http.get(url).body.to_s.dup.force_encoding(Encoding::UTF_8).scrub
          end

          # Run a block over the items in `workers` threads, keeping the input
          # order in the result.
          def each_in_pool(items, workers)
            return items.map { |item| yield item } if workers <= 1

            queue = Queue.new
            items.each_with_index { |item, i| queue << [i, item] }
            queue.close
            results = Array.new(items.size)
            threads = Array.new(workers) do
              Thread.new do
                while (pair = queue.pop)
                  i, item = pair
                  results[i] = yield item
                end
              end
            end
            threads.each(&:join)
            results
          end
        end
      end
    end
  end
end

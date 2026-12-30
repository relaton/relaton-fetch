# frozen_string_literal: true

require "date"
require "json"
require "uri"
require "relaton/core/http_agent"

module Relaton
  module Fetch
    module Adapters
      class Gb < Adapter
        #
        # 住房和城乡建设部 (MOHURD) 标准公告: the ministry's announcement archive
        # for the engineering-construction national standards (工程建设国家标准,
        # the GB/GB-T/GB-Z 5xxxx series) that openstd.samr.gov.cn excludes.
        # The archive is read through the column page's own unit-build API
        # (20 notices a page); each notice article carries the standard's
        # number and name, the announcement number, the approving/publication
        # date and the implementation date.
        #
        module Mohurd
          BASE_URL = "https://www.mohurd.gov.cn".freeze
          COLUMN_URL = "#{BASE_URL}/gongkai/fdzdgknr/bzgg/index.html".freeze
          # The archive's article pages are light; a bounded pool keeps the
          # walk of ~1500 notices within a few minutes.
          WORKERS = 4
          # A GB/GB-T/GB-Z 5xxxx designation (four-digit year).
          ENGINEERING_RE = /\AGB(?:\/T|\/Z)?\s*5\d{4}(?:[.\-]\d+)*-\d{4}\z/.freeze

          # One 标准公告 notice for a national standard.
          Announcement = Data.define(
            :url, :title, :name, :code, :published, :implemented, :issuer, :doc_no,
            :revision, :list_date
          )

          module_function

          # Yield every national-standard announcement in the archive (oldest
          # to newest), each parsed from its article page. A notice that cannot
          # be read is warned about and skipped, never fatal to the crawl.
          #
          # @param http [HTTP] the crawl's agent
          # @param workers [Integer] concurrent article fetches
          # @yieldparam announcement [Announcement]
          def each_announcement(http, workers: WORKERS)
            return enum_for(:each_announcement, http, workers: workers) unless block_given?

            items = list_items(http, workers: workers)
            selected = items.select { |item| national?(item[:title]) }
            each_in_pool(selected, workers) do |item|
              begin
                html = get(http, item[:url])
                announcement = parse_article(html, item[:url], item[:date])
                next unless announcement&.code
              rescue StandardError => e
                warn "mohurd: #{item[:url]}: #{e.message}"
                next
              end
              yield announcement
            end
          end

          # The archive notices: [url, title, list date], every page walked in
          # order.
          #
          # @param http [HTTP]
          # @param workers [Integer]
          # @return [Array<Hash>]
          def list_items(http, workers: WORKERS)
            config = column_config(http)
            first = parse_unit_page(get(http, unit_url(config, 1)))
            rows = first[:rows]
            pages = [(first[:count].to_f / rows).ceil, 1].max
            items = first[:items].dup
            each_in_pool((2..pages).to_a, workers) do |page|
              begin
                parse_unit_page(get(http, unit_url(config, page)))[:items]
              rescue StandardError => e
                warn "mohurd: listing page #{page}: #{e.message}"
                []
              end
            end.each { |page_items| items.concat(page_items) }
            items
          end

          # The unit-build configuration the 标准公告 column page embeds in its
          # script tag: the webId/tplSetId/pageId/tagId and the unit API path.
          #
          # @param http [HTTP]
          # @return [Hash]
          def column_config(http)
            document = Relaton::Core::HttpPage.new(get(http, COLUMN_URL), uri: COLUMN_URL)
            script = document.xpath("//script").find { |node| node[:querydata] }
            raise "mohurd: the 标准公告 page carries no unit configuration" unless script

            config = JSON.parse(script[:querydata].to_s.gsub("'", '"'))
            config["url"] = script[:url].to_s
            config
          end

          # @param config [Hash]
          # @param page [Integer]
          # @return [String]
          def unit_url(config, page)
            params = %w[parseType webId pageId pageType tagId tplSetId editType].filter_map do |key|
              [key, config[key]] if config[key]
            end
            params << ["paramJson", JSON.generate({ pageNo: page, pageSize: 20 })]
            "#{BASE_URL}#{config["url"]}?#{URI.encode_www_form(params)}"
          end

          # @param json [String] a unit API response
          # @return [Hash] :items (Array of {url:, title:, date:}), :count, :rows
          def parse_unit_page(json)
            payload = JSON.parse(json)
            html = payload.dig("data", "html").to_s
            document = Relaton::Core::HttpPage.new(html)
            items = document.xpath("//li[contains(@class, 'date')]").filter_map do |li|
              link = li.at_xpath("./a[contains(@class, 'fl')]")
              next unless link

              href = link[:href].to_s
              {
                url: href.start_with?("http") ? href : "#{BASE_URL}#{href}",
                title: link[:title].to_s.strip,
                date: li.at_xpath("./span[contains(@class, 'date-info')]")&.text.to_s.strip,
              }
            end
            pagination = document.at_xpath("//div[contains(@class, 'pagination')]")
            {
              items: items,
              count: pagination&.[](:count).to_i,
              rows: [pagination&.[](:rows).to_i, 1].max,
            }
          end

          # Whether a 标准公告 title is a national-standard notice (not an
          # industry/product standard, translation or repeal notice).
          #
          # @param title [String]
          # @return [Boolean]
          def national?(title)
            text = title.to_s
            text.include?("国家标准") && !text.include?("行业标准") &&
              !text.include?("产品标准") && !text.include?("英文版") &&
              !text.include?("废止")
          end

          # Parse one announcement article page. Handles both article templates:
          # the 信息公开 page with its 公文名称/发文日期 metadata list and the
          # older 普通文章页 with a title, doc number and 发布时间.
          #
          # @param html [String]
          # @param url [String]
          # @param list_date [String, nil]
          # @return [Announcement, nil] nil when the page carries no title
          def parse_article(html, url, list_date = nil)
            document = Relaton::Core::HttpPage.new(html, uri: url)
            meta = article_meta(document)
            title = meta["公文名称"] || document.at_xpath("//h3[contains(@class, 'title-text')]")&.text.to_s.strip
            return if title.empty?

            body = document.at_xpath("//div[contains(@class, 'editor-content')]")&.text.to_s
            body = body.gsub(/[[:space:]]+/, " ").strip
            code = code_of(body)
            published = meta["发文日期"] || signature_date(body) || info_date(document) || list_date
            Announcement.new(
              url: url,
              title: title,
              name: name_of(title, body),
              code: code,
              published: iso_date(published),
              implemented: iso_date(meta["实施日期"]) || implemented_date(body),
              issuer: meta["发文单位"] || title,
              doc_no: meta["文号"] || document.at_xpath("//p[contains(@class, 'doc-num')]")&.text.to_s.strip,
              revision: title.include?("局部修订") || body.include?("局部修订的条文"),
              list_date: iso_date(list_date),
            )
          end

          # The metadata list of the 信息公开 article template, keyed by label.
          #
          # @param document [Relaton::Core::HttpPage]
          # @return [Hash{String => String}]
          def article_meta(document)
            document.xpath("//div[contains(@class, 'centralInfo-box')]//li").each_with_object({}) do |li, out|
              label = li.at_xpath("./span[contains(@class, 'title')]")&.text.to_s.gsub(/[[:space:]]+/, "").delete_suffix("：")
              value = li.at_xpath("./p[contains(@class, 'text')]")&.text.to_s.strip
              out[label] = value unless label.empty?
            end
          end

          # The 标准名称 from the 《…》 of the notice title (also accepts the
          # mismatched 〉 closing bracket older pages use).
          #
          # @param title [String]
          # @param body [String]
          # @return [String]
          def name_of(title, body)
            name = bracket_name(title) || bracket_name(body)
            name.to_s.gsub(/[[:space:]]+/, "").strip
          end

          # The first 《…》 span of a text, read by index (a bracket regexp is
          # polynomial on a run of unmatched 《). Accepts the mismatched 〉
          # closing bracket older pages use.
          #
          # @param text [String]
          # @return [String, nil]
          def bracket_name(text)
            start = text.index("《")
            return unless start

            rest = text[(start + 1)..].to_s
            close = [rest.index("》"), rest.index("〉")].compact.min
            close && rest[0...close]
          end

          # The standard number the notice announces, normalized as
          # "GB 50016-2014". Nil when the notice names none (or a non 5xxxx one).
          #
          # @param body [String]
          # @return [String, nil]
          def code_of(body)
            code = labelled_code(body) || bracket_code(body) || any_code(body)
            return unless code

            code = normalize_code(code)
            code if ENGINEERING_RE.match?(code)
          end

          # The number after "编号为".
          #
          # @param body [String]
          # @return [String, nil]
          def labelled_code(body)
            match = body.match(/编号为\s*(GB(?:\/T|\/Z)?\s*\d+(?:\.\d+)*\s*[-—－]\s*\d{4})/)
            match && match[1]
          end

          # The number right after a 《…》 standard name (a 局部修订 notice:
          # "《建筑设计防火规范》GB50016-2014局部修订的条文").
          #
          # @param body [String]
          # @return [String, nil]
          def bracket_code(body)
            pos = 0
            while (start = body.index("《", pos))
              rest = body[(start + 1)..].to_s
              close = [rest.index("》"), rest.index("〉")].compact.min
              break unless close

              after = body[(body.length - rest.length + close + 1), 80].to_s.lstrip
              after = after.delete_prefix("(").delete_prefix("（").lstrip
              match = after.match(/\A(GB(?:\/T|\/Z)?\s*\d+(?:\.\d+)*\s*[-—－]\s*\d{4})/)
              return match[1] if match

              pos = body.length - rest.length + close + 1
            end
            nil
          end

          # Any GB 5xxxx number in the body (the last-resort notice form).
          #
          # @param body [String]
          # @return [String, nil]
          def any_code(body)
            pos = 0
            while (start = body.index("GB", pos))
              tail = body[start, 30].to_s
              match = tail.match(/\AGB(?:\/T|\/Z)?\s*5\d{4}(?:[.\-]\d+)*\s*[-—－]\s*\d{4}/)
              return match[0] if match

              pos = start + 2
            end
            nil
          end

          # @param code [String]
          # @return [String]
          def normalize_code(code)
            text = code.to_s.strip.tr("—－", "--")
            prefix = text[/\AGB(?:\/T|\/Z)?/]
            text = "#{prefix} #{text[prefix.length..].lstrip}" if prefix
            text.split("-").map(&:strip).join("-")
          end

          # The approving date from the notice signature line at the foot of
          # the old article template ("中华人民共和国住房和城乡建设部 2018年3月30日").
          #
          # @param body [String]
          # @return [String, nil] ISO date
          def signature_date(body)
            match = body.scan(/(?:住房城乡建设部|住房和城乡建设部|建设部)\s*(\d{4})\s*年\s*(\d{1,2})\s*月\s*(\d{1,2})\s*日/).last
            ymd(match)
          end

          # The page's 发布时间 (the newer template's info line).
          #
          # @param document [Relaton::Core::HttpPage]
          # @return [String, nil] ISO date
          def info_date(document)
            text = document.xpath("//span[contains(@class, 'info')]").map { |s| s.text.to_s }.join(" ")
            match = text.match(/发布时间[：:]\s*(\d{4}-\d{2}-\d{2})/)
            match && match[1]
          end

          # The 实施日期 the notice body states.
          #
          # @param body [String]
          # @return [String, nil] ISO date
          def implemented_date(body)
            match = body.match(/自\s*(\d{4})\s*年\s*(\d{1,2})\s*月\s*(\d{1,2})\s*日起(?:实施|施行)/)
            ymd(match&.captures)
          end

          # @param match [Array<String>, nil]
          # @return [String, nil]
          def ymd(match)
            return unless match

            year, month, day = match.map(&:to_i)
            return unless (1..12).cover?(month) && (1..31).cover?(day)

            format("%04d-%02d-%02d", year, month, day)
          end

          # @param value [String, nil]
          # @return [String, nil] the ISO date, when the value is one
          def iso_date(value)
            Date.iso8601(value.to_s).iso8601
          rescue ArgumentError, TypeError
            nil
          end

          # GET through the crawl's agent, decoded to UTF-8.
          #
          # @param http [HTTP]
          # @param url [String]
          # @return [String]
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

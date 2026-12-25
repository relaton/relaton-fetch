# frozen_string_literal: true

require "date"

# HttpPage: the flavor scrapers parse an already-fetched page through it.
require "relaton/core/http_agent"

module Relaton
  module Fetch
    module Adapters
      #
      # WMO — the World Meteorological Organization's publications, as
      # `relaton-data-wmo` publishes them.
      #
      # A **ported** dataset (`mode :enumerable`): the crawl the repository's own
      # `WmoFetcher` ran is this adapter now. The daily crawl is the ungated half
      # of the population strategy: the Knowledge Hub seed (the GAW reports list
      # and the WMO-No. 8 page) fills any record `data/` does not carry yet, then
      # `index-v2` is rebuilt over `data/`. The full e-Library walk
      # (library.wmo.int, ALTCHA-gated) was the one-time bootstrap that populated
      # the corpus.
      #
      # What `crawler.rb` does today, kept exactly:
      #
      #   WmoFetcher::Seed.run
      #   WmoFetcher::Indexer.build
      #
      # The Knowledge Hub is the enumeration, the seed record is `fetch`, and the
      # index — with its alias rows — is the pipeline's, through
      # {Adapter#index_aliases}. Two behaviours are load-bearing and are kept:
      # an existing record is **never overwritten** (the e-Library walk's fuller
      # metadata would be replaced by a minimal seed record), and the repository's
      # crawl **never deletes**, so `prune :none`.
      #
      # See docs/adapters/wmo.md.
      #
      class Wmo < Adapter
        dataset "wmo"
        pubid_flavor :Wmo
        item_class Relaton::Wmo::Item
        display "WMO"
        source_url "https://community.wmo.int/site/knowledge-hub"
        default_prefix "WMO"
        index_name "index-v2"
        # The repository publishes **no legacy index**: it postdates the pubid
        # migration, so no released consumer reads an `index-v1` from it.
        derives_v1 false
        prune :none

        # The doctype a seed record takes, by the series its id parses to.
        DOCTYPES = {
          "GAW" => "report",
          "JCOMM" => "technical-report",
          "TD" => "technical-document",
        }.freeze

        #
        # Every entry the Knowledge Hub lists, one record each.
        #
        # @param ctx [Context]
        # @return [Array<Record>]
        #
        def enumerate(ctx)
          Sources::KnowledgeHub.new(ctx.http).each_entry.map do |entry|
            Record.new(
              id: entry.id.to_s,
              url: entry.web_url,
              raw: { "title" => entry.title, "web_url" => entry.web_url },
            )
          end
        end

        #
        # The seed record for one hub entry — or the record `data/` already
        # holds, which the seed pass never overwrites.
        #
        # @param record [Record]
        # @param ctx [Context]
        # @return [Document]
        #
        def fetch(record, ctx)
          item = if (yaml = ctx.store.read(file_stem_for(record.printed_id)))
                   self.class.resolved_item_class.from_yaml(yaml)
                 else
                   seed_item(record)
                 end

          Document.new(item: item, fetched_at: Date.today, source_url: record.url)
        end

        #
        # The repository's own file name: the id's Pubid::Wmo slug, with its
        # dots as dashes (`WMO-No. 8` -> `wmo-8`, `WMO-No. 1, Volume I` ->
        # `wmo-1-vol-i`).
        #
        # @param doc [Document]
        # @return [String]
        #
        def file_name_for(doc)
          file_stem_for(doc.printed_id)
        end

        #
        # The alias rows the repository's indexer adds: any other docidentifier
        # that parses as a Pubid::Wmo id (a GAW report's `WMO/TD-No.` number)
        # points at the same file, so either series spelling resolves.
        #
        # @param item [Relaton::Wmo::ItemData] the stored record
        # @return [Array<Pubid::Wmo::Identifier>]
        #
        def index_aliases(item)
          primary = parse_wmo_id(item.id)
          return [] unless primary

          Array(item.docidentifier).filter_map do |docidentifier|
            content = docidentifier.content.to_s
            next if content == item.id.to_s

            alias_id = parse_wmo_id(content)
            alias_id if alias_id && alias_id.to_s != primary.to_s
          end
        end

        private

        # The minimal record the seed pass writes: it rounds through the WMO
        # flavor model, so it round-trips like every other record in the corpus.
        def seed_item(record)
          id = parse_wmo_id(record.printed_id)
          hash = {
            "id" => id.to_s,
            "type" => "standard",
            "title" => [{ "content" => record.raw["title"].to_s, "type" => "main" }],
            "source" => [website(record.raw["web_url"])],
            "docidentifier" => [{ "content" => id.to_s, "type" => "WMO", "primary" => true }],
            "ext" => {
              "doctype" => DOCTYPES.fetch(id.series.to_s, "technical-regulations"),
              "flavor" => "wmo",
              "webpage" => record.raw["web_url"],
            },
          }
          self.class.resolved_item_class.from_hash(hash)
        end

        def website(url)
          entry = { "type" => "website" }
          entry["content"] = url if url
          entry
        end

        # @param printed [String] a record's printed designation
        # @return [String] the file base name the published corpus uses
        def file_stem_for(printed)
          parse_wmo_id(printed).to_slug.tr(".", "-")
        end

        # The Pubid::Wmo parse of a designation, or nil when the grammar does not
        # read it — the rule every WMO producer applies.
        #
        # @param text [String]
        # @return [Pubid::Wmo::Identifier, nil]
        def parse_wmo_id(text)
          ::Pubid::Wmo.parse(text.to_s)
        end

        # A source enumerates its documents as {SourceEntry}s.
        class SourceEntry
          attr_reader :id, :title, :date, :web_url, :bytes_url

          # @param id [Pubid::Wmo::Identifier]
          def initialize(id:, title: nil, date: nil, web_url: nil, bytes_url: nil)
            @id = id
            @title = title
            @date = date
            @web_url = web_url
            @bytes_url = bytes_url
          end
        end

        # The sources a WMO crawl can read. Each one knows how to enumerate its
        # documents; adding a source is adding a {Sources::Base} subclass.
        module Sources
          # A source enumerates its documents as {SourceEntry}s.
          class Base
            def each_entry
              raise NotImplementedError, "#{self.class} must enumerate its entries"
            end
          end

          #
          # The ungated seed source: the WMO Knowledge Hub (community.wmo.int,
          # Drupal) lists editions with years and e-Library links per series —
          # the GAW reports page (a numbered list of `GAW Report No. N` links)
          # and the WMO-No. 8 page (the latest edition line
          # `(WMO-No. 8), 2021/2018 edition`). The gated full crawl
          # (library.wmo.int item pages) is tracked in the repository's
          # population issue; this source never hits the gate.
          #
          class KnowledgeHub < Base
            GAW_REPORTS_PAGE =
              "https://community.wmo.int/site/knowledge-hub/programmes-and-initiatives/" \
              "global-atmosphere-watch-gaw-programme/gaw-reports"
            WMO_NO_8_PAGE =
              "https://community.wmo.int/site/knowledge-hub/programmes-and-initiatives/" \
              "instruments-and-methods-of-observation-programme-imop/" \
              "guide-instruments-and-methods-of-observation-wmo-no-8"

            HUB_PAGES = [GAW_REPORTS_PAGE, WMO_NO_8_PAGE].freeze

            # The GAW page numbers its report list (`289. <a …>title</a>`): the
            # number is the paragraph's own text, not the anchor's.
            GAW_NUMBER = /\A\s*(\d+)\./

            # The WMO-No. 8 page states its current edition in the link text
            # `(WMO-No. 8), 2021/2018 edition`.
            WMO_NO_8_EDITION = /\(WMO-No\.\s*(\d+)\),?\s*(\d{4}(?:\/\d{4})?)\s+edition/

            # @param http [HTTP] the crawl's agent, so the listing requests are
            #   paced and gated like every other one
            def initialize(http)
              @http = http
            end

            # @yieldparam [SourceEntry]
            # @return [Enumerator] when called without a block
            def each_entry
              return enum_for(:each_entry) unless block_given?

              seen = {}
              HUB_PAGES.each do |page|
                doc = Relaton::Core::HttpPage.new(@http.get(page).body, uri: page)
                entries_for(page, doc).each do |entry|
                  key = entry.id.to_s
                  next if seen[key]

                  seen[key] = true
                  yield entry
                end
              end
            end

            private

            def entries_for(page, doc)
              structured =
                if page == GAW_REPORTS_PAGE
                  gaw_entries(doc)
                elsif page == WMO_NO_8_PAGE
                  wmo_no_8_entries(doc)
                else
                  []
                end
              structured + link_entries(doc)
            end

            # The GAW reports page is a numbered list whose anchor text is only
            # the report title: the report number is the paragraph prefix.
            def gaw_entries(doc)
              doc.css("p").filter_map do |paragraph|
                anchor = paragraph.at_css("a[href*='library.wmo.int']")
                number = paragraph.text[GAW_NUMBER, 1]
                next unless anchor && number

                id = parse("GAW Report No. #{number}")
                SourceEntry.new(id: id, title: anchor.text.strip, web_url: anchor[:href]) if id
              end
            end

            # The WMO-No. 8 page states the current edition on one line whose
            # link text is `(WMO-No. 8), 2021/2018 edition`: the compound
            # edition pair is a Pubid::Wmo face.
            def wmo_no_8_entries(doc)
              doc.css("a[href*='library.wmo.int']").filter_map do |anchor|
                match = WMO_NO_8_EDITION.match(anchor.text)
                next unless match

                id = parse("WMO-No. #{match[1]}, #{match[2]} edition")
                title = doc.at_css("h1")&.text&.strip
                title = title.sub(/\s*\(WMO-No\.\s*\d+\)\z/, "") if title
                SourceEntry.new(id: id, title: title, web_url: anchor[:href]) if id
              end
            end

            # Generic fallback: a link is an entry when its text or URL carries a
            # WMO id the grammar reads. Unparseable links are data for the
            # parse-improvement round, not records — the machine index cannot
            # carry them anyway.
            def link_entries(doc)
              doc.css("a[href*='library.wmo.int']").filter_map do |anchor|
                id = parse_link(anchor.text, anchor[:href])
                SourceEntry.new(id: id, title: anchor.text.strip, web_url: anchor[:href]) if id
              end
            end

            def parse_link(text, href)
              [text, href].filter_map { |candidate| parse(candidate) }.first
            end

            def parse(text)
              ::Pubid::Wmo.parse(text.to_s)
            rescue StandardError
              nil
            end
          end
        end
      end
    end
  end
end

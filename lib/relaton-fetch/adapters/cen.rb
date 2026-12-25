# frozen_string_literal: true

require "date"
require "json"

module Relaton
  module Fetch
    module Adapters
      #
      # CEN — the CEN/CENELEC standards portal, as `relaton-data-cen` publishes
      # it.
      #
      # A **ported** dataset (`mode :enumerable`): the repository's own
      # `CenFetcher` (its `Search`, `Enumerate`, `Build` and `Indexer`) is this
      # adapter now.
      #
      # What `crawler.rb` does today, kept exactly:
      #
      #   client = CenFetcher::Search::Client.new.open
      #   rows   = CenFetcher::Enumerate.rows(client, delay:, committees:)
      #   CenFetcher::Build.run(store:, delay:, workers:, limit:, committees:,
      #                         prune:, resume:, skip_existing:, rows_file:)
      #   CenFetcher::Indexer.build(data_dir: "data", index_file: "index-v2.yaml")
      #
      # The search is the enumeration, the detail page is `fetch` (parsed by
      # `Relaton::Cen::Scraper.parse_page` — the flavor's own parser, reached
      # through `Relaton::Cen::Hit#item`, exactly as the repository reached
      # it), and the store, the pacing, the workers, the prune and the index
      # are the pipeline's. `--limit`, `--workers`, `--delay`, `--resume`,
      # `--skip-existing` and `--rows-file` are the uniform flags; `--committee`
      # is the adapter's own. `--reindex` is the CLI's `index` command.
      #
      # Three behaviours are load-bearing and are kept: the enumeration is a
      # facet-partitioned search (a search returns at most 1000 rows), the
      # enumerated rows can be cached as JSON so a restart skips the ~50 minute
      # enumeration, and a designation `Pubid::CenCenelec` cannot read (a draft
      # such as `prEN 13306 rev`) is written to `data/` and **reported**, never
      # dropped — the index lists it, the record stays.
      #
      # See docs/adapters/cen.md.
      #
      class Cen < Adapter
        # The CEN/CENELEC standards portal: an Oracle APEX application (205,
        # page 105).
        PORTAL = "https://standards.cencenelec.eu".freeze

        dataset "cen"
        pubid_flavor :CenCenelec
        item_class Relaton::Cen::Item
        display "CEN"
        source_url PORTAL
        default_prefix "CEN"
        index_name "index-v2"
        # The repository publishes `index-v2` only: it postdates the pubid
        # migration, and no released consumer reads an `index-v1` from it.
        derives_v1 false
        # The repository's own prune: delete what a complete crawl did not
        # see, and only when the crawl saw at least 90% of the existing corpus
        # — which is the pipeline's `:guard` policy seen from the other side.
        prune :guard
        extra_options({
          "committee" => {
            type: :string,
            desc: "crawl only one TC_CODE_LIST committee value (a partial crawl)",
          },
        })

        # The ported fetcher's modules, one file each and loaded on first use —
        # `relaton-fetch list` reads this adapter's declarations without loading
        # any of them.
        autoload :Search, "relaton-fetch/adapters/cen/search"
        autoload :Enumerate, "relaton-fetch/adapters/cen/enumerate"
        autoload :Collection, "relaton-fetch/adapters/cen/collection"

        #
        # Reads the rows cache when `--rows-file` names one that exists, so a
        # restarted crawl skips the enumeration.
        #
        # @param ctx [Context]
        # @return [void]
        #
        def prepare(ctx)
          @rows = self.class.load_rows(ctx.options.rows_file)
          ctx.logger.info { "loaded #{@rows.size} rows from #{ctx.options.rows_file}" } if @rows
        end

        #
        # Every catalogue row, one record each, de-duplicated by printed code
        # (the portal holds a few duplicate records for one designation, under
        # two FSP_PROJECT ids).
        #
        # @param ctx [Context]
        # @return [Array<Record>]
        # @raise [Errors::UpstreamChanged] the portal's search form is gone, or
        #   a truncating scope can be split no further
        # @raise [Errors::UpstreamError] the portal could not be read
        #
        def enumerate(ctx)
          @rows ||=
            begin
              client = Search::Client.new(ctx.http, logger: ctx.logger)
              client.open
              Enumerate.rows(client, committees: committees(ctx))
            end
          @rows.each_with_index.map do |row, index|
            Record.new(
              id: row.code,
              url: row.url,
              raw: { "row" => row, "index" => index },
            )
          end
        end

        #
        # One detail page, parsed by the flavor's own scraper.
        #
        # @param record [Record]
        # @param ctx [Context]
        # @return [Document]
        # @raise [Errors::UpstreamError] the detail page could not be read
        # @raise [Errors::UpstreamChanged] the page no longer has the shape the
        #   scraper reads
        #
        def fetch(record, ctx)
          row = record.raw["row"]
          hit = Relaton::Cen::Hit.new({ code: row.code, url: row.url }, Collection.new(ctx.http))
          Document.new(
            item: hit.item,
            fetched_at: Date.today,
            source_url: row.url,
            provenance: { "record_id" => row.code },
          )
        rescue Errors::Error
          raise
        rescue StandardError => e
          raise Errors::UpstreamChanged,
                "#{record.printed_id}: the detail page at #{record.url} could not be " \
                "read (#{e.class}: #{e.message})"
        end

        #
        # Whether this run's enumeration saw the whole catalogue: `--committee`
        # restricts it to one committee's documents, so such a crawl is partial
        # whatever the uniform flags say, and it prunes nothing.
        #
        # @param ctx [Context]
        # @return [Boolean]
        #
        def complete?(ctx)
          super && committees(ctx).nil?
        end

        #
        # Writes the rows cache after the enumeration, so the next crawl (or a
        # restarted one) reads it instead of paying for the enumeration again.
        # Never written by a dry run.
        #
        # @param ctx [Context]
        # @return [void]
        #
        def after_crawl(ctx)
          path = ctx.options.rows_file
          return unless path && @rows && !ctx.options.dry_run

          self.class.save_rows(path, @rows)
          ctx.logger.info { "saved #{@rows.size} rows to #{path}" }
        end

        # @return [Array<Search::Row>, nil] the cached rows, nil when no cache
        #   is named or it is empty
        # @param path [String, nil] the `--rows-file` path
        def self.load_rows(path)
          return unless path && File.size?(path.to_s)

          JSON.parse(File.read(path.to_s)).map do |hash|
            Search::Row.new(code: hash["code"], url: hash["url"],
                            committee: hash["committee"], status: hash["status"])
          end
        end

        # @param path [String] the `--rows-file` path
        # @param rows [Array<Search::Row>]
        def self.save_rows(path, rows)
          File.write(path.to_s, JSON.generate(rows.map { |row| row.to_h.transform_keys(&:to_s) }))
        end

        private

        # `--committee ID` — the repository's own `--committee`, as the one
        # TC_CODE_LIST value the enumeration is restricted to.
        #
        # @param ctx [Context]
        # @return [Array<String>, nil]
        def committees(ctx)
          raw = ctx.options.extra[:committee] || ctx.options.extra["committee"]
          raw.to_s.strip.empty? ? nil : [raw.to_s.strip]
        end
      end
    end
  end
end

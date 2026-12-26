# frozen_string_literal: true

require "date"

# The flavor's designation and parser: the adapter maps a deposit through them
# (relaton lazy-loads a flavor, and naming these constants is what loads them).
require "relaton/astm"

module Relaton
  module Fetch
    module Adapters
      #
      # ASTM — ASTM International's standards, as `relaton-data-astm` publishes
      # them.
      #
      # A **Crossref** dataset (`mode :enumerable`): ASTM deposits every
      # standard with a DOI under prefix `10.1520`, and the deposit **is** the
      # catalogue — 110,620 works of type `standard` at the 2026-12-26 count,
      # about 111 cursor-paged requests at one a second. The designation is the
      # DOI suffix (`10.1520/f0136-11` is `ASTM F0136-11`); the deposit's title
      # carries none.
      #
      # The storefront is not the source, deliberately: `store.astm.org` is a
      # Magento instance whose `robots.txt` answers `Crawl-delay: 5` and
      # disallows `/catalog/`, and whose public catalogue is the GraphQL endpoint
      # behind that. The deposit needs no credential and is the form the
      # publisher maintains as data. See docs/adapters/astm.md.
      #
      class Astm < Adapter
        # The Crossref prefix ASTM deposits under.
        PREFIX = "10.1520".freeze
        # Crossref types one ASTM standard as `standard`; the prefix holds no
        # other type in quantity.
        FILTER = "type:standard".freeze

        dataset "astm"
        pubid_flavor :Astm
        item_class Relaton::Astm::Item
        display "ASTM"
        source_url Crossref.url_for(PREFIX)
        default_prefix "ASTM"
        index_name "index-v2"
        # The repository publishes **no legacy index**: it postdates the pubid
        # migration, so no released consumer reads an `index-v1` from it.
        derives_v1 false
        prune :guard

        # @param ctx [Context]
        # @return [Array<Record>] one record per deposit
        # @raise [Errors::UpstreamChanged] a page that carries no items
        # @raise [Errors::UpstreamError] Crossref could not be read
        def enumerate(ctx)
          Crossref.each_work(ctx, url: self.class.source_url, filter: FILTER)
                  .filter_map { |work| record_for(work) }
        end

        #
        # One deposit, mapped onto the flavor model.
        #
        # Answers `nil` for a work the corpus does not keep — one whose DOI is
        # not under ASTM's prefix, which is the deposit's own noise and not a
        # document this dataset holds. Counted as skipped, never as a failure.
        #
        # @param record [Record]
        # @param ctx [Context]
        # @return [Document, nil] nil to skip
        # @raise [Errors::UpstreamChanged] the work could not be mapped
        def fetch(record, ctx)
          work = record.raw["work"]
          designation = Relaton::Astm::Designation.from_work(work)
          if designation.nil?
            ctx.logger.warn("skipping #{work['DOI']}: not an ASTM designation")
            return nil
          end

          Document.new(
            item: Relaton::Astm::Parser.parse(work, designation),
            fetched_at: Date.today,
            source_url: record.url,
            provenance: { "record_id" => designation.printed, "doi" => work["DOI"] },
          )
        rescue Errors::Error
          raise
        rescue StandardError => e
          raise Errors::UpstreamChanged,
                "#{record.printed_id}: the deposit could not be mapped " \
                "(#{e.class}: #{e.message})"
        end

        private

        # @param work [Hash] a Crossref work
        # @return [Record, nil] nil for a DOI of another prefix
        def record_for(work)
          designation = Relaton::Astm::Designation.from_work(work)
          return unless designation

          Record.new(
            id: designation.printed,
            url: "https://doi.org/#{work['DOI']}",
            # The date the DOI was registered: what `--since` filters on. The
            # deposit states no publication date, and the designation's own year
            # is the edition, not a change.
            updated_at: registered_on(work),
            raw: { "work" => work },
          )
        end

        # @param work [Hash] a Crossref work
        # @return [Date, nil] the `created` date, which is when the DOI was
        #   registered
        def registered_on(work)
          text = work.dig("created", "date-time").to_s
          Date.parse(text[0, 10])
        rescue ArgumentError
          nil
        end
      end
    end
  end
end

# frozen_string_literal: true

require "date"

# The flavor's designation and parser: the adapter maps a deposit through them
# (relaton lazy-loads a flavor, and naming these constants is what loads them).
require "relaton/aami"

module Relaton
  module Fetch
    module Adapters
      #
      # AAMI — the Association for the Advancement of Medical Instrumentation's
      # publications, as `relaton-data-aami` publishes them.
      #
      # A **Crossref** dataset (`mode :enumerable`): AAMI deposits its
      # publications under prefix `10.2345` typed `book`, and a deposit's title
      # states the designation in front of its own title
      # (`AAMI TIR97:2019; Principles for …`). 358 deposits at the 2026-12-26
      # count, of which the 55 guides and monographs with no designation are
      # **skipped** — a catalogue entry that is not a document, never a failure.
      #
      # The whole corpus fits one cursor page, so the walk is one request.
      #
      # The store (store.aami.org) is a Salesforce Experience Cloud application
      # whose sitemap names eighteen application routes and no product, so there
      # is no catalogue to walk behind it. See docs/adapters/aami.md.
      #
      class Aami < Adapter
        # The Crossref prefix AAMI deposits under.
        PREFIX = "10.2345".freeze
        # AAMI deposits a standard as a `book` — it sells it as one.
        FILTER = "type:book".freeze

        dataset "aami"
        # `Pubid::Aami` lands separately (relaton/relaton#951), and the Registry
        # refuses a `pubid_flavor` that names no Pubid flavor — so the adapter
        # declares the grammar only when it is there. Until then the crawl runs,
        # the records are written, and none is indexed (the index builder keys a
        # row on the parsed identifier and has none to key on). Drop the guard
        # when the grammar lands: nothing else changes.
        pubid_flavor :Aami if defined?(::Pubid::Aami)
        item_class Relaton::Aami::Item
        display "AAMI"
        source_url Crossref.url_for(PREFIX)
        default_prefix "AAMI"
        index_name "index-v2"
        # The repository publishes **no legacy index**: it postdates the pubid
        # migration, so no released consumer reads an `index-v1` from it.
        derives_v1 false
        prune :guard

        # @param ctx [Context]
        # @return [Array<Record>] one record per deposit that carries a
        #   designation
        # @raise [Errors::UpstreamChanged] a page that carries no items
        # @raise [Errors::UpstreamError] Crossref could not be read
        def enumerate(ctx)
          Crossref.each_work(ctx, url: self.class.source_url, filter: FILTER)
                  .filter_map { |work| record_for(work, ctx) }
        end

        # @param record [Record]
        # @param ctx [Context]
        # @return [Document]
        # @raise [Errors::UpstreamChanged] the deposit could not be mapped
        def fetch(record, ctx)
          work = record.raw["work"]
          Document.new(
            item: Relaton::Aami::Parser.parse(work, record.raw["designation"]),
            fetched_at: Date.today,
            source_url: record.url,
            provenance: { "record_id" => record.printed_id, "doi" => work["DOI"] },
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
        # @param ctx [Context]
        # @return [Record, nil] nil for a guide or monograph, which states no
        #   designation
        def record_for(work, ctx)
          designation = Relaton::Aami::Designation.from_work(work)
          unless designation
            ctx.logger.info("skipping #{work['DOI']}: no designation in its title")
            return nil
          end

          Record.new(
            id: designation.printed,
            url: "https://doi.org/#{work['DOI']}",
            # The date the ISBN was registered: what `--since` filters on.
            updated_at: deposited_on(work),
            raw: { "work" => work, "designation" => designation },
          )
        end

        # @param work [Hash] a Crossref work
        # @return [Date, nil] the `created` date, which is when the ISBN was
        #   registered
        def deposited_on(work)
          text = work.dig("created", "date-time").to_s
          Date.parse(text[0, 10])
        rescue ArgumentError
          nil
        end
      end
    end
  end
end

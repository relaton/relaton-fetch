# frozen_string_literal: true

module Relaton
  module Fetch
    module Adapters
      #
      # NISO — the National Information Standards Organization's publications, as
      # `relaton-data-niso` publishes them.
      #
      # A **wrapped** dataset: the flavor's own fetcher does the whole crawl (NISO
      # deposits every publication with a DOI under Crossref prefix `10.3789`, so
      # the ~86-record corpus fits one cursor-paged request, paced at one a
      # second, and it writes `data/` plus `index-v2.yaml` itself).
      #
      # What `crawler.rb` does today, kept exactly:
      #
      #   FileUtils.rm Dir.glob("index-v*.{yaml,zip}")
      #   Relaton::Niso::DataFetcher.fetch "niso-crossref", prune: true
      #
      # The source string is checked, not decorative: the fetcher raises
      # `ArgumentError` for anything but `niso-crossref`.
      #
      # The repository publishes **no legacy index**: it postdates the pubid
      # migration, so no released consumer reads an `index-v1` from it and
      # `derives_v1` stays false. See docs/adapters/niso.md.
      #
      class Niso < Adapter
        dataset "niso"
        mode :passthrough
        # The fetcher validates its source against its own SOURCES list.
        sources "niso-crossref"
        # The rows mix two grammars — `Pubid::Niso` reads the RP/TR series and
        # `Pubid::Ansi` the joint ANSI/NISO Z39 designations — so the index is
        # built with the base class (which deserializes a hash across flavors)
        # and each designation is parsed with the grammar that reads it, in
        # {#parse_pubid}. The flavor's own producer does exactly this; narrowing
        # it to `pubid_flavor :Niso` would silently drop every joint record from
        # the published index.
        pubid_class ::Pubid::Identifier
        item_class Relaton::Niso::Item
        display "NISO"
        source_url "https://api.crossref.org/prefixes/10.3789/works"
        default_prefix "NISO"
        index_name "index-v2"
        derives_v1 false
        prune :guard

        # @param record [Record] the synthetic record of one declared source
        # @param ctx [Context]
        # @return [Object] whatever the flavor's fetcher answers
        def fetch(record, ctx)
          # `relaton` lazy-loads a flavor's fetcher: its processor requires the
          # file inside `fetch_data`, so nothing has loaded it by the time a
          # crawl gets here — and `relaton-fetch list`, which reads every
          # adapter's declarations, must not load ten crawlers to do it.
          require "relaton/niso/data_fetcher"

          Relaton::Niso::DataFetcher.fetch(record.raw["source"], **ctx.fetch_opts)
        end

        #
        # Parse a designation with the grammar that reads it.
        #
        # A NISO designation is either the RP/TR series (`NISO RP-8-2026`) or a
        # joint ANSI/NISO one (`ANSI/NISO Z39.19-2005`); the two grammars are
        # disjoint on their leading token, and neither reads the other. The
        # flavor's own `Designation#pubid` makes the same choice from the DOI
        # suffix and the Crossref title, which are not available here — a stored
        # record only carries the designation.
        #
        # @param printed [String] a record's primary docidentifier
        # @return [Pubid::Identifier] the parsed identifier
        # @raise [Pubid::Errors::Error, ArgumentError] neither grammar reads it
        #
        def parse_pubid(printed)
          ::Pubid::Niso::Identifier.parse(printed.to_s)
        rescue ::Pubid::Errors::Error, ArgumentError
          ::Pubid::Ansi::Identifier.parse(printed.to_s)
        end
      end
    end
  end
end

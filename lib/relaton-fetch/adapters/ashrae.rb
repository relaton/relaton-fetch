# frozen_string_literal: true

require "relaton/ashrae"

module Relaton
  module Fetch
    module Adapters
      #
      # ASHRAE — the American Society of Heating, Refrigerating and
      # Air-Conditioning Engineers' standards and guidelines, as
      # `relaton-data-ashrae` would publish them.
      #
      # An **index-only** dataset (`mode :index_only`): the run is the index
      # build over `data/`, and the records are written by whatever can read
      # them.
      #
      # ASHRAE publishes no catalogue a crawler can read (all probed
      # 2026-12-27):
      #
      # * `www.ashrae.org` answers every request — the standards index, the
      #   guidelines page, `sitemap.xml`, a document page — with `403` and a
      #   Cloudflare JS bot challenge; `standards.ashrae.org` and
      #   `technologyportal.ashrae.org` answer the same. The challenge was not
      #   bypassed.
      # * its Crossref prefix `10.63044` holds journal and conference papers
      #   and **no** work of type `standard`, so there is no Crossref fallback.
      #
      # So this adapter owns the index half — which is what makes the dataset a
      # dataset — and the record crawl is a separate tool, as EASC's, GOST's,
      # IALA's and OIML's are. No `relaton-data-ashrae` repository exists yet,
      # because nothing has written a record into it. See
      # docs/adapters/ashrae.md.
      #
      class Ashrae < Adapter
        dataset "ashrae"
        mode :index_only
        pubid_flavor :Ashrae
        item_class Relaton::Ashrae::Item
        display "ASHRAE"
        source_url "https://www.ashrae.org/standards-research--technology/standards"
        default_prefix "ASHRAE"
        index_name "index-v2"
        # The repository publishes **no legacy index**: it postdates the pubid
        # migration, so no released consumer reads an `index-v1` from it.
        derives_v1 false

        # An index-only run enumerates nothing by design, so every record under
        # `data/` would read as an orphan: the prune step never runs (the base
        # class's rule for this mode) and the policy says so explicitly.
        prune :none
      end
    end
  end
end

# frozen_string_literal: true

require "relaton/csa"

module Relaton
  module Fetch
    module Adapters
      #
      # CSA — CSA Group's standards, as `relaton-data-csa` would publish them.
      #
      # An **index-only** dataset (`mode :index_only`): the run is the index
      # build over `data/`, and the records are written by whatever can read
      # them.
      #
      # CSA Group publishes no catalogue a crawler can read (probed
      # 2026-12-27):
      #
      # * `www.csagroup.org` redirects to `store.csastandards.org`, and the
      #   store answers every request — the root, the store search, a document
      #   page — with `403` and a Cloudflare JS bot challenge. The challenge was
      #   not bypassed.
      # * CSA Group has no Crossref member prefix carrying standards, so there
      #   is no Crossref fallback.
      #
      # So this adapter owns the index half — which is what makes the dataset a
      # dataset — and the record crawl is a separate tool, as EASC's, GOST's,
      # IALA's and OIML's are. No `relaton-data-csa` repository exists yet,
      # because nothing has written a record into it. See docs/adapters/csa.md.
      #
      class Csa < Adapter
        dataset "csa"
        mode :index_only
        pubid_flavor :Csa
        item_class Relaton::Csa::Item
        display "CSA"
        source_url "https://store.csastandards.org/"
        default_prefix "CSA"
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

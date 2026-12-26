# frozen_string_literal: true

require "relaton/api"

module Relaton
  module Fetch
    module Adapters
      #
      # API — the American Petroleum Institute's publications, as
      # `relaton-data-api` publishes them.
      #
      # An **index-only** dataset (`mode :index_only`): the run is the index build
      # over `data/`, and the records are written by whatever can read them.
      #
      # API publishes no catalogue a crawler can read (all probed 2026-12-26):
      #
      # * the store's product data is an Azure APIM endpoint that answers
      #   `401 Access denied due to missing subscription key` — the public site's
      #   React bundle carries one, and a credential read out of a bundle is not
      #   an open endpoint;
      # * its product pages render no product data server-side (the fields arrive
      #   by XHR);
      # * its sitemap names 261 `/standards/<code>` URLs by a numeric **store
      #   code** (`0606`), not by a public designation, so a crawl reads no
      #   designation, title or date from it;
      # * API deposits no DOIs with Crossref.
      #
      # So this adapter owns the index half — which is what makes the dataset a
      # dataset — and the record crawl is a separate tool, as EASC's, GOST's,
      # IALA's and OIML's are. See docs/adapters/api.md.
      #
      class Api < Adapter
        dataset "api"
        mode :index_only
        pubid_flavor :Api
        item_class Relaton::Api::Item
        display "API"
        source_url "https://www.apiwebstore.org/"
        default_prefix "API"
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

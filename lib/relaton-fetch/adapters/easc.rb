# frozen_string_literal: true

module Relaton
  module Fetch
    module Adapters
      #
      # EASC — the Euro-Asian Council for Standardization, Metrology and
      # Certification's register (mgscatalog.by), as `relaton-data-easc`
      # publishes it.
      #
      # An **index-only** dataset (`mode :index_only`): the repository's
      # `crawler.rb` is `EascFetcher::Indexer.build` over `data/` and nothing
      # else — the crawl is the repository's own `exe/easc-fetch`
      # (`EascFetcher::Scrape`: the MGS portal search, the document page, the
      # cover-page OCR), which stays in the repository for now. This adapter is
      # the index half: `index-v2` (the structured `Pubid::Easc` id) and
      # `index-v1` (the printed designation — the Cyrillic canonical form,
      # `ПМГ 02-2008`, which is exactly what `Pubid::Easc` parses).
      #
      # What `crawler.rb` does today, kept exactly:
      #
      #   EascFetcher::Indexer.build(data_dir:, index_file: "index-v1.yaml",
      #                              index_v2_file: "index-v2.yaml")
      #
      # A designation the grammar cannot read is left out of `index-v2` and
      # kept in `index-v1` — reported, never dropped. Nothing under `data/`
      # is written, renamed or deleted: the run owns the index, and the crawl
      # tool owns the records.
      #
      # See docs/adapters/easc.md.
      #
      class Easc < Adapter
        dataset "easc"
        mode :index_only
        pubid_flavor :Easc
        item_class Relaton::Easc::Item
        display "EASC"
        source_url "https://mgscatalog.by"
        default_prefix "EASC"
        index_name "index-v2"
        derives_v1 true
      end
    end
  end
end

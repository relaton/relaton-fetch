# frozen_string_literal: true

module Relaton
  module Fetch
    module Adapters
      #
      # OIML — the International Organization of Legal Metrology's publications
      # (oiml.org), as `relaton-data-oiml` publishes it.
      #
      # An **index-only** dataset (`mode :index_only`): the repository's
      # `crawler.rb` is `OimlFetcher::Indexer.build` over `data/` and nothing
      # else — the crawl is the repository's own `exe/oiml-fetch`,
      # `exe/spider_caco3_full`, `exe/patch_from_caco3`, its `bin/*` and its
      # `backfill/*` tools (the portfolio, bulletin, CaCO3 and translation
      # fetchers), which stay in the repository for now. This adapter is the
      # index half: `index-v2` (the structured `Pubid::Oiml` id) and
      # `index-v1` (the printed designation — one row per file, the English and
      # French variants of a document each under their own).
      #
      # What `crawler.rb` does today, kept exactly:
      #
      #   OimlFetcher::Indexer.build(data_dir:, index_file:, index_v2_file:)
      #
      # The repository's indexer read each record through the generic
      # `Relaton::Bib::Item`; this adapter reads them through the flavor model
      # (`Relaton::Oiml::Item`, the `item_class` default), which reads the
      # whole published corpus, and indexes the same docidentifier either way.
      #
      # A designation the grammar cannot read is left out of `index-v2` and
      # kept in `index-v1` — reported, never dropped. Nothing under `data/`
      # is written, renamed or deleted: the run owns the index, and the crawl
      # tools own the records.
      #
      # See docs/adapters/oiml.md.
      #
      class Oiml < Adapter
        dataset "oiml"
        mode :index_only
        pubid_flavor :Oiml
        item_class Relaton::Oiml::Item
        display "OIML"
        source_url "https://www.oiml.org"
        default_prefix "OIML"
        index_name "index-v2"
        derives_v1 true
      end
    end
  end
end

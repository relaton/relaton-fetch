# frozen_string_literal: true

module Relaton
  module Fetch
    module Adapters
      #
      # IALA — the International Association of Marine Aids to Navigation and
      # Lighthouse Authorities's catalogue (iala.int), as `relaton-data-iala`
      # publishes it.
      #
      # An **index-only** dataset (`mode :index_only`): the repository's
      # `crawler.rb` is `IalaFetcher::Indexer.build` over `data/` and nothing
      # else — the crawl is the repository's own `exe/iala-fetch`
      # (`IalaFetcher::Scrape`: the product pages, the Technical Documents
      # Catalogue, the PDF cache and the cover-page OCR, plus its `backfill/`
      # tools), which stays in the repository for now. This adapter is the
      # index half: `index-v2` (the structured `Pubid::Iala` id) and
      # `index-v1` (the printed designation — `IALA M0001 Ed 9.0`, with the
      # language-suffixed variants a record per file).
      #
      # What `crawler.rb` does today, kept exactly:
      #
      #   IalaFetcher::Indexer.build(data_dir:, index_file: "index-v1.yaml",
      #                              index_v2_file: "index-v2.yaml")
      #
      # A designation the grammar cannot read is left out of `index-v2` and
      # kept in `index-v1` — reported, never dropped. Nothing under `data/`
      # is written, renamed or deleted: the run owns the index, and the crawl
      # tool owns the records.
      #
      # See docs/adapters/iala.md.
      #
      class Iala < Adapter
        dataset "iala"
        mode :index_only
        pubid_flavor :Iala
        item_class Relaton::Iala::Item
        display "IALA"
        source_url "https://www.iala.int"
        default_prefix "IALA"
        index_name "index-v2"
        derives_v1 true
      end
    end
  end
end

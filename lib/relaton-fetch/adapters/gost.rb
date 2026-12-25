# frozen_string_literal: true

module Relaton
  module Fetch
    module Adapters
      #
      # GOST — Russia's national standards catalogue on gost.ru, as
      # `relaton-data-gost` publishes it.
      #
      # An **index-only** dataset (`mode :index_only`): the repository's
      # `crawler.rb` is `GostFetcher::Indexer.build` over `data/` and nothing
      # else — the crawl is the repository's own `exe/gost-fetch`
      # (`GostFetcher::Scrape`: the KSM catalogue, the document page, the
      # cover-page OCR), which stays in the repository for now. This adapter is
      # the index half: `index-v2` (the structured `Pubid::Gost` id) and
      # `index-v1` (the printed designation).
      #
      # What `crawler.rb` does today, kept exactly:
      #
      #   GostFetcher::Indexer.build(data_dir:, index_file: "index-v1.yaml",
      #                              index_v2_file: "index-v2.yaml")
      #
      # One deliberate difference. The repository's indexer parsed `item.id` —
      # the dash-joined form (`GOST-R-34.12-2015`) — back into a designation
      # with a regex that fails on a part number (`GOST-10222-3-2009`), so the
      # published `index-v2` lacks about a tenth of the corpus (4,604 of
      # 42,112 rows at the time of the port) while `index-v1` has them. This
      # adapter parses the record's **printed designation** (`GOST
      # 10222-3-2009`), which is what that transform was reconstructing: every
      # row the published index has is reproduced identically, and the rows
      # it lost come back.
      #
      # See docs/adapters/gost.md.
      #
      class Gost < Adapter
        dataset "gost"
        mode :index_only
        pubid_flavor :Gost
        item_class Relaton::Gost::Item
        display "GOST"
        source_url "https://www.gost.ru/portal/gost/home/standarts/catalognational"
        default_prefix "GOST"
        index_name "index-v2"
        derives_v1 true
      end
    end
  end
end

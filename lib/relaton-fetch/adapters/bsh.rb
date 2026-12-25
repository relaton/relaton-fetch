# frozen_string_literal: true

module Relaton
  module Fetch
    module Adapters
      #
      # BSH — the Bundesamt für Seeschifffahrt und Hydrographie's nautical
      # publications, as `relaton-data-bsh` publishes them: ten hand-curated
      # files under `data/` — nine publication editions (`data/<bsh-nr>-<slug>.yaml`,
      # keyed `BSH <bsh-nr>`) and the BSH-Nr. series inventory
      # (`data/series.yaml`) — and one `index-v2`.
      #
      # There is **no crawl at all**: the records were authored by hand from the
      # public bsh.de catalogue pages, and the repository carries no `crawler.rb`
      # and no fetch tool. The adapter therefore declares `crawl false` — neither
      # `prepare` nor `enumerate` nor `after_crawl` runs — and the run is the
      # index build over what `data/` holds, which is the repository's
      # `index-v2` rebuilt from scratch (`index_name "index-v2"`, `derives_v1`
      # off: there is no legacy index).
      #
      # The series inventory is **not** a publication record: it is a plain YAML
      # inventory of the BSH-Nr. scheme (`series: [{bsh_nr:, title:, …}]`), not a
      # Relaton record of any model, and the published index has never carried a
      # row for it. `index_paths` names the records the index is built over —
      # every file under `data/` except that one — so it is neither indexed nor
      # listed as unindexed. See docs/adapters/bsh.md.
      #
      class Bsh < Adapter
        dataset "bsh"
        mode :index_only
        # No crawl at all: the records are hand-curated, `data/` is only read.
        crawl false
        pubid_flavor :Bsh
        item_class Relaton::Bsh::Item
        display "BSH"
        source_url "https://www.bsh.de/"
        default_prefix "BSH"
        index_name "index-v2"
        # The repository publishes no legacy `index-v1` (it postdates the pubid
        # migration).
        derives_v1 false
        # Nothing is ever deleted: there is no crawl whose omissions could.
        prune :none

        # The BSH-Nr. series inventory, in `data/`: an identifier-scheme
        # inventory, not a Relaton record.
        SERIES_FILE = "series.yaml".freeze

        #
        # The records the index is built over: every file under `data/` except
        # the series inventory.
        #
        # @param ctx [Context]
        # @return [Array<String>] absolute record paths
        #
        def index_paths(ctx)
          ctx.store.paths.reject { |path| File.basename(path) == SERIES_FILE }
        end
      end
    end
  end
end

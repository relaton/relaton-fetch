# frozen_string_literal: true

require "date"
require "fileutils"
require "rbconfig"

module Relaton
  module Fetch
    module Adapters
      #
      # CCSDS — the Consultative Committee for Space Data Systems' publications,
      # as `relaton-data-ccsds` publishes them.
      #
      # A **wrapped** dataset: the flavor's own fetcher does the whole crawl (one
      # JSON document at `ccsds.org/publications/ccsdsallpubs/`, which carries
      # every publication and its relations), writes `data/` and the pubid
      # `index-v2` itself, and prunes behind its own 90% ratio guard. This
      # adapter declares what the dataset is, hands the fetcher today's options,
      # and owns the legacy index — which is the interesting part, because this
      # dataset cannot build it in-process at all.
      #
      # What `crawler.rb` does today, kept exactly:
      #
      #   processor = Relaton::Ccsds::Processor.new
      #   processor.fetch_data("ccsds", prune: true)
      #   Bundler.with_unbundled_env { system(RbConfig.ruby, "build_index_v1.rb") }
      #
      # (`Processor#fetch_data` is a thin `require` + delegation to
      # `Relaton::Ccsds::DataFetcher.fetch(source, **opts)`, which is the call
      # made here.) The `rm index-*` before it is gone by design — the pipeline
      # rebuilds both indexes from what the run produced — and so are the
      # `zip`/`git add` after it, which the shared workflow and the pipeline
      # already do. See docs/adapters/ccsds.md.
      #
      class Ccsds < Adapter
        dataset "ccsds"
        mode :passthrough
        # The fetcher takes no source name (`fetch(_source = nil)`); this is the
        # pipeline's name for the one bulk source it crawls — the publications
        # list — and the string the repository's own `fetch_data("ccsds")` passes.
        sources "ccsds"
        pubid_flavor :Ccsds
        item_class Relaton::Ccsds::Item
        display "CCSDS"
        source_url "https://ccsds.org/publications/ccsdsallpubs/"
        default_prefix "CCSDS"
        index_name "index-v2"
        # Released relaton-ccsds still reads `index-v1.zip` from this branch,
        # and its rows are **pubid-v1 hashes** — see {#derive_v1_rows}.
        derives_v1 true
        prune :guard

        # The data repository's own legacy-index builder, run as a child process
        # from the output root. Its name is part of the dataset's contract with
        # its repository: the file carries the pubid-v1 dependency set this gem
        # must never load (see {#derive_v1_rows}), so it stays in the repository
        # and only its name is declared here.
        LEGACY_SCRIPT = "build_index_v1.rb".freeze

        # What the child writes: the legacy index itself, in the repository root.
        LEGACY_INDEX = "index-v1.yaml".freeze

        # @param record [Record] the synthetic record of one declared source
        # @param ctx [Context]
        # @return [Object] whatever the flavor's fetcher answers
        def fetch(record, ctx)
          # `relaton` lazy-loads a flavor's fetcher: its processor requires the
          # file inside `fetch_data`, so nothing has loaded it by the time a
          # crawl gets here — and `relaton-fetch list`, which reads every
          # adapter's declarations, must not load ten crawlers to do it.
          require "relaton/ccsds/data/fetcher"

          Relaton::Ccsds::DataFetcher.fetch(record.raw["source"], **ctx.fetch_opts)
        end

        #
        # The legacy rows, built by a **pubid-v1 child process** and read back.
        #
        # `index-v1.yaml` here is not a string index: each row is the hash
        # pubid **v1** renders (`{publisher:, number:, book_color:, part:,
        # series:, retired:, edition:}`), which is what the released
        # `relaton-ccsds` line deserializes. pubid v1 and the pubid v2 this gem
        # runs on both define `Pubid::Ccsds::Identifier`, so v1 cannot be loaded
        # in this process at all — the repository's `build_index_v1.rb` runs
        # standalone for exactly that reason, with its own dependency set, and
        # {Context#run_subprocess} is the seam that spawns it
        # (`Bundler.with_unbundled_env`, from the output root, exactly as
        # `crawler.rb` does).
        #
        # The child writes the file; the rows are then read back and handed to
        # the pipeline, which writes `index-v1.yaml` again from them. That is not
        # a redundant pass: it keeps one writer for the index's shape (the
        # pipeline's), and the rewrite is byte-identical to what the child wrote
        # — a pubid-less `Relaton::Index` save reproduces the published file
        # exactly, symbol keys and all.
        #
        # Answering `nil` **declines** when the child produced no row: nothing is
        # written, and a published `index-v1.yaml` stays published (the shared
        # workflow stages only files that exist, so a run that produced none
        # commits no deletion) — rather than being replaced by an empty index,
        # which still validates and which no consumer notices.
        #
        # @param ctx [Context]
        # @return [Array<Array(Hash, String)>, nil] nil when the child wrote none
        # @raise [Errors::Error] the child process failed
        #
        def derive_v1_rows(ctx)
          # A stale legacy index would be read back as though the child had just
          # written it, so it goes first — the repository's own script does the
          # same, as its first line.
          FileUtils.rm_f(ctx.stage_path(LEGACY_INDEX))
          ctx.run_subprocess([RbConfig.ruby, LEGACY_SCRIPT])

          rows = legacy_rows(ctx)
          return nil if rows.empty?

          rows
        end

        private

        # The rows the child wrote, as `[pubid-v1 hash, file]` pairs in the
        # child's own order (which is pubid v1's sort by id number — kept, since
        # a pubid-less index preserves insertion order).
        #
        # @param ctx [Context]
        # @return [Array<Array(Hash, String)>]
        #
        def legacy_rows(ctx)
          path = ctx.stage_path(LEGACY_INDEX)
          return [] unless File.exist?(path)

          YAML.safe_load_file(path, permitted_classes: [Symbol, Date, Time])
              .filter_map { |row| [row[:id], row[:file]] if row[:id] && row[:file] }
        end
      end
    end
  end
end

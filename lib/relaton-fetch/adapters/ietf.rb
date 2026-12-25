# frozen_string_literal: true

require "date"
require "fileutils"
require "open3"

module Relaton
  module Fetch
    module Adapters
      #
      # The IETF's publications — the RFCs, the sub-series (BCP, FYI, STD) and the
      # Internet-Drafts — as `relaton-data-ietf` publishes them, from the authoritative
      # sources:
      #
      #   ietf-rfc-entries      www.rfc-editor.org/rfc-index.xml, <rfc-entry>
      #   ietf-rfcsubseries     the same index, <bcp|fyi|std-entry>
      #   ietf-internet-drafts  rsync.ietf.org::bibxml-ids, parsed from bibxml-ids/
      #
      # A **wrapped** dataset (`mode :passthrough`) over three sources, with a curated
      # `static/` tree for documents no source carries any more, and the fleet's
      # strictest retention guards: the crawl empties `data/` before it starts, so a
      # crawl that reaches the network and comes back short would publish a partial
      # corpus as the whole one.
      #
      # What `crawler.rb` does today, kept exactly:
      #
      #   previous = committed_record_count          # git ls-files, before the wipe
      #   sync_drafts                               # rsync, abort on failure
      #   reset_outputs                             # rm -rf data, rm index*
      #   SOURCES.each { |source| Relaton::Ietf::DataFetcher.fetch(source) }
      #   index_static_v2 ; write_index_v1
      #   check_yield(previous) ; check_index       # both at 99%
      #
      # The sync and the wipe are {#prepare}'s, the static merge is {#index_paths}
      # (static first, because the index replaces the row of an equal key — the
      # crawled record wins), the yield guard is {#validate_corpus}, the index guard is
      # {#validate_index}, and `--skip-rsync`/`--allow-shrink` are the repository's own
      # two flags. See docs/adapters/ietf.md.
      #
      class Ietf < Adapter
        # The flavor's drafts mirror, shared with `Adapters::Ids`.
        autoload :BibxmlMirror, "relaton-fetch/adapters/ietf/bibxml_mirror"

        dataset "ietf"
        mode :passthrough
        sources "ietf-rfc-entries", "ietf-rfcsubseries", "ietf-internet-drafts"
        pubid_flavor :Ietf
        item_class Relaton::Ietf::Item
        display "IETF"
        source_url "https://www.rfc-editor.org/rfc-index.xml"
        default_prefix "IETF"
        index_name "index-v2"
        derives_v1 true
        # The crawl is a snapshot: `prepare` empties `data/` and the fetcher only ever
        # adds (`crawler.rb` calls `fetch(source)` with no `prune:`), so there is
        # nothing for the prune step to decide.
        prune :none
        extra_options({
          "skip_rsync" => {
            type: :boolean,
            desc: "reuse the bibxml-ids/ mirror already in the output root " \
                  "(it is ~167k files, so a re-run while debugging should not re-transfer it)",
          },
          "allow_shrink" => {
            type: :boolean,
            desc: "let a corpus smaller than the committed one through the yield check",
          },
        })

        # The fraction of the committed corpus a crawl must still produce, and of the
        # records an index must still carry. Expressed as what is KEPT, so 0.99 allows
        # at most 1% shrinkage.
        MIN_RETENTION = 0.99

        # Hand-written records, committed by hand, for documents no upstream source
        # carries any more. The crawl never clears it.
        STATIC_GLOB = "static/*.yaml".freeze

        #
        # Read the committed corpus, sync the drafts mirror, empty `data/`.
        #
        # The order is the repository's own: the committed count is read **before**
        # anything is touched, because it is the baseline the yield guard compares
        # against.
        #
        # @param ctx [Context]
        # @return [void]
        # @raise [Errors::Error] the mirror sync failed
        #
        def prepare(ctx)
          return if ctx.options.dry_run

          @committed = committed_record_count(ctx)
          BibxmlMirror.sync(ctx) unless option(ctx, "skip_rsync")
          FileUtils.rm_rf(ctx.store.dir)
        end

        #
        # Fetch one source.
        #
        # The drafts fetch globs `bibxml-ids/` relative to the working directory, as
        # the repositories' own crawlers run from the repository root — so the call is
        # made from the output root, whatever directory the crawl was started in.
        #
        # @param record [Record] the synthetic record of one declared source
        # @param ctx [Context]
        # @return [Object] whatever the flavor's fetcher answers
        #
        def fetch(record, ctx)
          # `relaton` lazy-loads a flavor's fetcher: its processor requires the
          # file inside `fetch_data`, so nothing has loaded it by the time a
          # crawl gets here — and `relaton-fetch list`, which reads every
          # adapter's declarations, must not load ten crawlers to do it.
          require "relaton/ietf/data_fetcher"

          Dir.chdir(ctx.output_dir) do
            Relaton::Ietf::DataFetcher.fetch(record.raw["source"], **ctx.fetch_opts)
          end
        end

        #
        # The yield guard: a crawl that reaches the network and comes back short is
        # the dangerous case, because `data/` has already been emptied.
        #
        # Aborting makes the workflow step fail, and the shared workflow stages
        # nothing from a failed step. `--allow-shrink` lets a real loss through; a
        # first crawl into an empty repository has no baseline to compare against.
        #
        # @param ctx [Context]
        # @return [void]
        # @raise [Errors::ValidationError] the corpus shrank beyond 1%
        #
        def validate_corpus(ctx)
          produced = ctx.store.paths.size
          ctx.logger.info { "records: #{produced} (was #{@committed})" }

          # An empty corpus is never publishable, whatever the baseline: the
          # repository's own `check_yield` passes a zero baseline, and here an empty
          # crawl would replace the published corpus with one.
          if produced.zero?
            raise Errors::ValidationError.new(
              "the crawl produced no record; refusing to publish an empty corpus",
              field: :corpus,
            )
          end
          return if option(ctx, "allow_shrink") || @committed.to_i.zero?
          return if produced >= @committed * MIN_RETENTION

          raise Errors::ValidationError.new(
            "the crawl produced #{produced} records, down from the #{@committed} " \
            "committed; a short crawl usually means an upstream fetch failed rather " \
            "than that documents were withdrawn — check the log above " \
            "(--allow-shrink lets a real loss through)",
            field: :corpus,
          )
        end

        #
        # The indexed records: the curated tree first, then everything crawled.
        #
        # The index replaces the row of an equal key, so indexing the static records
        # first is what makes a crawled record win over its hand-written copy — the
        # rule the repository's own `index_static_v2` enforces by searching before it
        # adds.
        #
        # @param ctx [Context]
        # @return [Array<String>] the static records, then the crawled records
        #
        def index_paths(ctx)
          static_paths(ctx) + ctx.store.paths
        end

        #
        # The legacy rows: the flat index keyed on each record's primary
        # docidentifier, built from what landed in `data/` plus `static/`.
        #
        # It needs no pubid, which is the point: this index still covers the corpus
        # when pubid cannot parse — as on 2026-09-27, when pubid could not load its
        # parser and `index-v2` came out empty.
        #
        # A static record whose id a crawled record already carries is left out (the
        # crawl wins); a static record with no docidentifier at all **raises**, because
        # a hand-written record with a bad id is a mistake to fix now, not upstream
        # drift to tolerate.
        #
        # @param ctx [Context]
        # @return [Array<Array(String, String)>]
        # @raise [Errors::IndexBuildError] a static record has no docidentifier
        #
        def derive_v1_rows(ctx)
          crawled = []
          rows = ctx.store.paths.sort.map do |path|
            id = primary_docid(path)
            next unindexed_v1_record(ctx, path) unless id

            crawled << id
            [id, path.delete_prefix("#{ctx.output_dir}/")]
          end.compact
          rows + static_paths(ctx).filter_map do |path|
            id = primary_docid(path) or
              raise Errors::IndexBuildError, "#{path}: a static record has no docidentifier"
            next if crawled.include?(id)

            [id, path.delete_prefix("#{ctx.output_dir}/")]
          end
        end

        #
        # The index guard: `check_yield` counts `data/` and nothing else, so a crawl
        # whose records all landed but whose index did not would pass it. That happened
        # on 2026-09-27 — an empty `index-v2` committed beside a full corpus.
        #
        # Not overridable by `--allow-shrink`: a shrinking corpus can be real, an index
        # that does not cover the corpus never is. Both indexes are covered by one
        # count, because the run lists every record it could not index, whichever index
        # it was for.
        #
        # @param ctx [Context]
        # @return [void]
        # @raise [Errors::ValidationError] the indexes cover less than 99% of the corpus
        #
        def validate_index(ctx)
          records = ctx.store.paths.size + static_paths(ctx).size
          unindexed = ctx.telemetry.count(:records_unindexed)
          return if unindexed <= records * (1 - MIN_RETENTION)

          raise Errors::ValidationError.new(
            "#{unindexed} of #{records} records were written but not indexed — look for " \
            "`Not indexing`/`cannot index` warnings above; for index-v2 they usually " \
            "mean pubid cannot parse",
            field: :index,
          )
        end

        private

        # What is committed right now, read from git as the repository's own crawler
        # reads it — the tree is already empty by the time the yield guard runs, and
        # only counts are compared (the committed names are the old upper-cased ones,
        # the produced names lower-cased, so they must never be matched pairwise).
        #
        # A directory that is not a git repository — a local run, a spec — answers
        # nothing, and the records on disk before the wipe stand in for it.
        def committed_record_count(ctx)
          out, status = Open3.capture2("git", "ls-files", "--", "data/*.yaml",
                                       chdir: ctx.output_dir)
          return out.lines.count if status.success? && !out.empty?

          ctx.store.paths.size
        end

        # An adapter's own flag, by the name it declared it under.
        def option(ctx, name)
          value = ctx.options.extra[name.to_sym] || ctx.options.extra[name.to_s]
          value == true || value.to_s == "true"
        end

        # @param ctx [Context]
        # @return [Array<String>] the curated records under `static/`, sorted
        def static_paths(ctx)
          Dir[File.join(ctx.output_dir, STATIC_GLOB)].sort
        end

        # Only the top-level `docidentifier:` block is read, never the whole record:
        # it is ~5x faster over 180k files, and a record's free text can hold a
        # character Psych rejects (a few draft abstracts carry a form feed) while its
        # identifiers are always plain.
        def primary_docid(path)
          block = File.read(path, encoding: "UTF-8")[/^docidentifier:\n((?:[- ] .*\n)+)/, 1]
          ids = block && YAML.safe_load(block)
          return unless ids.is_a?(Array)

          (ids.find { |id| id["primary"] } || ids.first)&.fetch("content", nil)
        end

        # A crawled record with no readable docidentifier: reported and left out of
        # the legacy index, never fatal (the repository's own builder warns the same
        # way). The index guard turns a corpus-wide failure into a refusal.
        def unindexed_v1_record(ctx, path)
          rel = path.delete_prefix("#{ctx.output_dir}/")
          ctx.telemetry.record(:unindexed, { "file" => rel, "id" => nil,
                                             "error" => "no docidentifier" })
          ctx.telemetry.warn("cannot read #{rel} for index-v1 (no docidentifier); " \
                             "the record is kept and left out of the index")
          nil
        end
      end
    end
  end
end

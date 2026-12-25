# frozen_string_literal: true

require "fileutils"

module Relaton
  module Fetch
    module Adapters
      #
      # The Internet-Drafts, as `relaton-data-ids` publishes them — the IETF flavor's
      # drafts dataset, split out of `relaton-data-ietf` because of its size (174,260
      # records at the 2026-12 census, from the same `bibxml-ids` mirror).
      #
      # A **wrapped** dataset (`mode :passthrough`) over one source, and the fleet's
      # clearest case of a **frozen legacy index**: `index-v1.yaml` is committed, nothing
      # has rewritten it since 2026-11, and it is 2,628 rows behind the corpus — a
      # released consumer pins that file, so `derives_v1` stays false.
      #
      # What `crawler.rb` does today, kept exactly:
      #
      #   system("rsync -avcizxL rsync.ietf.org::bibxml-ids ./bibxml-ids")
      #   FileUtils.rm Dir.glob("index*") ; FileUtils.rm_rf "data"
      #   Relaton::Ietf::DataFetcher.fetch "ietf-internet-drafts"
      #
      # The sync is {#prepare}'s (and it **fails the crawl** when it fails — without the
      # mirror the drafts fetch reads an empty directory and silently produces no
      # drafts). The `rm index*` is not kept: it deleted the frozen `index-v1.yaml` out
      # of the working tree every run, and only the shared workflow's shell glob — which
      # stages files that exist — kept that from ever being committed as a deletion.
      # See docs/adapters/ids.md.
      #
      class Ids < Adapter
        dataset "ids"
        mode :passthrough
        sources "ietf-internet-drafts"
        pubid_flavor :Ietf
        item_class Relaton::Ietf::Item
        display "IETF Internet-Drafts"
        source_url "https://rsync.ietf.org/bibxml-ids/"
        default_prefix "IETF"
        index_name "index-v2"
        # The committed `index-v1.yaml` is frozen: nothing rewrites it, and deriving one
        # from `data/` would republish a different file under the name released
        # consumers read.
        derives_v1 false
        # The crawl is a snapshot: `prepare` empties `data/`, and the fetcher is called
        # with no `prune:`.
        prune :none

        # The mirror is ~167k files: an operator re-running locally (and every spec)
        # needs a way to start from one already in place. The `ietf` dataset declares
        # the same flag — it is the same mirror.
        extra_options({
          "skip_rsync" => {
            type: :boolean,
            desc: "reuse the bibxml-ids/ mirror already in the output root " \
                  "(it is ~167k files, so a re-run while debugging should not re-transfer it)",
          },
        })

        #
        # Sync the drafts mirror and empty `data/`.
        #
        # @param ctx [Context]
        # @return [void]
        # @raise [Errors::Error] the mirror sync failed
        #
        def prepare(ctx)
          return if ctx.options.dry_run

          Ietf::BibxmlMirror.sync(ctx) unless option(ctx, "skip_rsync")
          FileUtils.rm_rf(ctx.store.dir)
        end

        #
        # Harvest the drafts.
        #
        # The fetcher globs `bibxml-ids/` relative to the working directory, as the
        # repository's own crawler runs from the repository root — so the call is made
        # from the output root, whatever directory the crawl was started in.
        #
        # @param record [Record] the synthetic record of the one declared source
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

        private

        # An adapter's own flag, by the name it declared it under.
        def option(ctx, name)
          value = ctx.options.extra[name.to_sym] || ctx.options.extra[name.to_s]
          value == true || value.to_s == "true"
        end
      end
    end
  end
end

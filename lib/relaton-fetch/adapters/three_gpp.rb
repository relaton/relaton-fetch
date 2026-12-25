# frozen_string_literal: true

require "date"

module Relaton
  module Fetch
    module Adapters
      #
      # 3GPP — the Third Generation Partnership Project's specifications, as
      # `relaton-data-3gpp` publishes them.
      #
      # A **wrapped** dataset, and the largest in the fleet: the flavor's own
      # fetcher does the whole crawl — it downloads one CSV
      # (`3GPPBibliography.csv`, about 20 MB, the whole catalogue in a single
      # document), parses a row per specification version into `data/`, and
      # writes the pubid `index-v2` itself (88,464 records at the 2026-12
      # census). This adapter declares what the dataset is, hands the fetcher
      # today's options, and owns the legacy index and the artifacts around the
      # fetch.
      #
      # What `crawler.rb` does today, kept exactly:
      #
      #   mode = ARGV.shift || ""                    # "force" -> "-force"
      #   Relaton::ThreeGpp::DataFetcher.fetch("status-smg-3GPP#{mode}")
      #   ThreeGppIndexBuilder.build_index_v1        # index_builder.rb
      #
      # The `force` argument is the uniform `--force` flag (the workflow's
      # boolean input, which arrives as `args: force`), the legacy index is
      # {#derive_v1_rows}, and the one thing the repository could not express —
      # that the fetcher rewrites `current.yaml` every run and nothing staged it
      # — is `commit_paths`. See docs/adapters/3gpp.md.
      #
      class ThreeGpp < Adapter
        dataset "3gpp"
        mode :passthrough
        # The source is the catalogue's status table. `--force` names its
        # renewal form, `status-smg-3GPP-force` ({#source_for}).
        sources "status-smg-3GPP"
        pubid_flavor :Tgpp
        item_class Relaton::ThreeGpp::Item
        display "3GPP"
        source_url "https://www.3gpp.org/ftp/Information/Databases/3GPPBibliography.csv"
        default_prefix "3GPP"
        index_name "index-v2"
        # Released relaton versions and the legacy `relaton-3gpp` gem still read
        # `index-v1.zip` from this branch, so the run rebuilds it from `data/`.
        derives_v1 true
        # The repository's producer never deletes: `crawler.rb` calls
        # `fetch(source)` with no `prune:`, so the fetcher keeps every file it
        # has ever written and only a `--force` renewal wipes the tree (the
        # fetcher does that itself). Declaring `:none` keeps that, and keeps the
        # `prune: false` the fetcher is handed identical to the call it gets
        # today — a `prune: true` here would ask it to delete the whole corpus
        # on a no-op crawl, which is what an unchanged CSV produces.
        prune :none
        # The fetcher rewrites `current.yaml` (the upstream CSV's
        # `Last-Modified`, which is how a no-op crawl is recognised at all)
        # inside the repository root on every run that downloaded the file. The
        # shared workflow stages `data/` and `index*.yaml` and nothing else, so
        # those updates were silently dropped — the file is tracked and stale.
        # Declaring it puts it in `.relaton-fetch-stage.txt`.
        commit_paths "current.yaml"
        # The repository's hand-owned caller dispatches `args: force` — the
        # workflow's boolean input — so the word arrives bare on the command
        # line, exactly as `crawler.rb` read it off `ARGV`. It is the uniform
        # `--force` under its old name: `flag:` maps it, so the renewal is
        # reachable from the caller that cannot pass a flag.
        positional "force", desc: "the renewal: the legacy name of --force (the caller passes args: force)",
                   match: /\Aforce\z/, flag: :force

        #
        # The catalogue, or the same catalogue in its renewal form.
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
          require "relaton/3gpp/data_fetcher"

          Relaton::ThreeGpp::DataFetcher.fetch(source_for(record, ctx), **ctx.fetch_opts)
        end

        #
        # The source the fetcher is given. `-force` is the renewal: the fetcher
        # wipes `data/` and the index and rebuilds every document from the CSV
        # instead of skipping the rows whose digest it already has. It is the
        # repository's own `force` workflow input, and the uniform `--force`
        # flag is the same operator intent (calconnect's `--force` is its own
        # wipe), so no dataset-specific flag is declared for it.
        #
        # @param record [Record] the synthetic record of the one declared source
        # @param ctx [Context]
        # @return [String] the source name
        #
        def source_for(record, ctx)
          ctx.options.force ? "#{record.raw['source']}-force" : record.raw["source"]
        end

        #
        # The legacy rows: one per record under `data/`, keyed on the record's
        # own `docnumber`.
        #
        # `index-v1` is **rebuilt from `data/`**, exactly as the repository's
        # `index_builder.rb` rebuilds it, and for the same reason: every record
        # stores the v1 id verbatim in `docnumber` (`TR 21.905:REL-99/3.0.0`),
        # so the legacy index has **no pubid dependency at all** — a record
        # whose id pubid rejects is absent from `index-v2` and still present in
        # `index-v1`, which is what a released consumer needs. The rows are
        # ordered by id, so a re-run diffs against the published file rather
        # than reshuffling it.
        #
        # Answering `nil` **declines** when `data/` holds no numbered record:
        # nothing is written and a committed `index-v1.yaml` is left untouched.
        # That is the repository's own `EmptyIndexError`, seen from the pipeline
        # — a crawl that failed partway must not replace a published index with
        # `--- []`, which is still a valid index and which no consumer notices.
        #
        # @param ctx [Context]
        # @return [Array<Array(String, String)>, nil] nil when there is nothing
        #   to derive from
        #
        def derive_v1_rows(ctx)
          rows = ctx.store.paths.filter_map do |path|
          docnumber = begin
            record_docnumber(path)
          rescue StandardError => e
            unreadable_v1_record(ctx, path, e)
            nil
          end
          next unnumbered_v1_record(ctx, path) unless docnumber

          [docnumber, path.delete_prefix("#{ctx.output_dir}/")]
        end
          # Deriving from nothing is destructive rather than useless: see above.
          return nil if rows.empty?

          rows.sort_by!(&:first)
          rows
        end

        #
        # The `index-v1` row id a printed designation derives to: the same
        # reference without the `3GPP ` publisher token, which is what the
        # record's `docnumber` holds and what pubid renders by default (the
        # flavor's `Docidentifier` opts the token back *in* for the printed id,
        # so the two differ by exactly that).
        #
        # @param printed [String] a record's primary docidentifier
        # @return [String] the `index-v1` row id
        #
        def legacy_row_id_for(printed)
          self.class.pubid_class.parse(printed.to_s).to_s
        end

        private

        # The record's `docnumber` — the v1 id, verbatim — read without a model:
        # the legacy index must not depend on the flavor's data model any more
        # than it depends on pubid (the repository's builder reads the same one
        # field, for the same reason).
        #
        # @param path [String] a record under `data/`
        # @return [String, nil] nil when the record carries none
        #
        def record_docnumber(path)
          doc = YAML.safe_load(File.read(path, encoding: "UTF-8"),
                               permitted_classes: [Date, Time], aliases: true)
          number = doc.is_a?(Hash) ? doc["docnumber"] : nil
          number.is_a?(String) && !number.empty? ? number : nil
        end

        #
        # A record with no `docnumber`: reported and left out of the legacy
        # index, never fatal — one such file must not cost the whole index, and
        # the repository's own builder skips it the same way.
        #
        # @param ctx [Context]
        # @param path [String] the record's path
        # @return [nil]
        #
        def unnumbered_v1_record(ctx, path)
          rel = path.delete_prefix("#{ctx.output_dir}/")
          ctx.telemetry.record(:unindexed, { "file" => rel, "id" => nil,
                                             "error" => "no docnumber" })
          ctx.telemetry.warn("cannot read #{rel} for index-v1 (no docnumber); " \
                             "the record is kept and left out of the index")
          nil
        end
      end
    end
  end
end

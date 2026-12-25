# frozen_string_literal: true

require "fileutils"
require "rbconfig"

module Relaton
  module Fetch
    module Adapters
      #
      # ISO — the International Organization for Standardization's publications,
      # as `relaton-data-iso` publishes them: the whole catalogue, from the ISO
      # Open Data programme's bulk JSONL (about 80,000 deliverables at the 2026-12
      # census) plus a hand-kept `static/` tree of documents the feed does not
      # carry.
      #
      # A **wrapped** dataset whose flavor fetcher does a **full replace**: the
      # feed has no delta API, so `Relaton::Iso::DataFetcher.fetch(source)` either
      # skips entirely (the feed's `Last-Modified` is unchanged) or wipes `data/`
      # and the index and rebuilds from scratch — and it answers which of the two
      # it did. This adapter declares what the dataset is, hands the fetcher the
      # source and today's options, and owns the three things the repository's
      # `crawler.rb` did around that call.
      #
      # What `crawler.rb` does today, kept exactly:
      #
      #   source = ARGV.find { |a| a.start_with?("iso-open-data") }
      #   ENV["GITHUB_TOKEN"] = (ARGV - [source]).last
      #   PubidCheck.verify!                     # pubid_check.rb, BEFORE any wipe
      #   rebuilt = Relaton::Iso::DataFetcher.fetch(source)
      #   apply_joint_identifiers               # after every crawl, skipped or not
      #   git add last_modified.txt
      #   build_index_v1.rb in a child process  # only when the fetch rebuilt
      #
      # The two argv words are the declared positionals (`SOURCE`, then the
      # secret `GITHUB_TOKEN`); the pubid smoke test is {#prepare}; the joint
      # designation overlay is {#after_crawl} (post-fetch, pre-index — the point
      # the repository applies it); the cursor file is `commit_paths`; and the
      # legacy index is {#derive_v1_rows}, a pubid-v1 child process that runs
      # only when the fetch rebuilt. See docs/adapters/iso.md.
      #
      class Iso < Adapter
        dataset "iso"
        mode :passthrough
        # The default source: skip when the feed is unchanged. `iso-open-data-all`
        # — the same feed, rebuilt unconditionally — is the `SOURCE` positional.
        sources "iso-open-data"
        pubid_flavor :Iso
        item_class Relaton::Iso::Item
        display "ISO"
        source_url "https://www.iso.org/open-data.html"
        default_prefix "ISO"
        index_name "index-v2"
        # Released relaton-iso and the pubid-v1 `relaton-iso` line still read
        # `index-v1.zip` from this branch: the run rebuilds it, in a child
        # process ({#derive_v1_rows}), only when the fetch rebuilt the data.
        derives_v1 true
        # The repository's crawler calls `fetch(source)` with no `prune:` — the
        # fetcher's full replace *is* the deletion, behind its own
        # short-circuit; a fetcher asked to prune on top of that would be asked
        # to delete what a skipped run did not write.
        prune :none
        # The feed, or its forced renewal. Shaped, so the token alone (the
        # scheduled run's `args` is empty) is not read as the source — the
        # repository's `ARGV.find { iso-open-data* }`.
        positional "SOURCE",
                   desc: "iso-open-data (skip when the feed is unchanged) or " \
                         "iso-open-data-all (rebuild from scratch)",
                   match: /\Aiso-open-data(?:-all)?\z/
        # The token the fetcher's error reporter opens its GitHub issue with
        # (`report_errors`); never logged, never reported.
        positional "GITHUB_TOKEN", desc: "the token unparseable ids are reported to GitHub with",
                   secret: true
        # The feed's `Last-Modified`, which is how a no-op crawl is recognised at
        # all: the shared workflow stages `data/` and `index*.yaml` and nothing
        # else, so without this the short-circuit could never fire.
        commit_paths "last_modified.txt"
        # An unchanged feed writes nothing at all — and an index rebuild over
        # 80,000 records costs 15 to 17 minutes of the run. So a crawl that
        # changed nothing leaves the committed index alone, once the pipeline has
        # proved that index still covers the corpus (`Adapter#unchanged_index?`).
        # `--force` and `relaton-fetch index iso` rebuild it regardless.
        skip_unchanged_index true

        # The repository's own legacy-index builder, run as a child process from
        # the output root: its `index-v1.yaml` rows are pubid-v1 hashes, which
        # cannot be derived beside the pubid v2 this gem runs on.
        LEGACY_SCRIPT = "build_index_v1.rb".freeze

        # What the child writes: the legacy index itself, in the repository root.
        LEGACY_INDEX = "index-v1.yaml".freeze

        # The joint ISO/CIE designations the feed does not carry, keyed by the
        # data file they are appended to — committed in the repository root.
        JOINT_IDENTIFIERS = "joint-identifiers.yaml".freeze

        # Hand-kept records for documents the feed does not carry. The flavor's
        # own fetcher indexes them (`merge_static_files`), after the crawled
        # records, so the index is built over the same two trees in the same
        # order.
        STATIC_GLOB = "static/**/*.yaml".freeze

        # The designations the pubid smoke test parses before anything is wiped
        # (`pubid_check.rb`'s SAMPLES): a plain standard, a joint one, and an
        # amendment.
        PUBID_SAMPLES = Relaton::Shareable.deep_freeze(
          ["ISO 1:2002", "ISO/IEC 27001:2022", "ISO 9001:2015/Amd 1:2024"],
        )

        #
        # Refuse the crawl before the fetcher can wipe anything, unless pubid
        # parses ISO ids — and hand the fetcher its reporting token.
        #
        # The order is the point. The fetcher does a full replace: if pubid is
        # broken (relaton-data-iso#42: a missing parser made every parse raise)
        # every id comes out "unparseable", the index is written empty, the
        # records lose their parsed designations, and the run saves
        # `last_modified.txt` so the next one skips the repair. Parsing three
        # known ids first costs nothing and turns that into a red run.
        #
        # @param ctx [Context]
        # @return [void]
        # @raise [Errors::ValidationError] pubid cannot parse an ISO designation
        #
        def prepare(ctx)
          verify_pubid!
          @token = ENV["GITHUB_TOKEN"]
          token = ctx.positional("GITHUB_TOKEN")
          ENV["GITHUB_TOKEN"] = token if token
        end

        #
        # Fetch the feed.
        #
        # The fetcher writes `last_modified.txt`, `index-v2.yaml` and reads
        # `static/` relative to the working directory, as the repository's own
        # crawler runs from the repository root — so the call is made from the
        # output root, whatever directory the crawl was started in.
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
          require "relaton/iso/data_fetcher"

          Dir.chdir(ctx.output_dir) do
            # `fetch` answers whether it rebuilt: false when the feed's
            # `Last-Modified` was unchanged and the short-circuit fired.
            @rebuilt = !!Relaton::Iso::DataFetcher.fetch(source_for(record, ctx), **ctx.fetch_opts)
          end
        end

        #
        # The source the fetcher is given: the declared one, or the `SOURCE`
        # positional when the dispatch named the forced renewal.
        #
        # @param record [Record] the synthetic record of the one declared source
        # @param ctx [Context]
        # @return [String] the source name
        #
        def source_for(record, ctx)
          ctx.positional("SOURCE") || record.raw["source"]
        end

        #
        # Re-apply the joint-identifier overlay after the crawl — **including a
        # skipped one**, so an ISO Open Data rebuild does not drop the CIE
        # designations the feed does not carry — and put the reporting token
        # back.
        #
        # Runs before the index is built, exactly where the repository applies
        # it, so the rebuilt index keys the records as amended.
        #
        # @param ctx [Context]
        # @return [void]
        #
        def after_crawl(ctx)
          apply_joint_identifiers(ctx) unless ctx.options.dry_run
          ENV["GITHUB_TOKEN"] = @token
        end

        #
        # The indexed records: every crawled document, then the static tree —
        # the fetcher's own order (`merge_static_files` runs after the ingest),
        # which is what makes a static record win where the two name one
        # document.
        #
        # @param ctx [Context]
        # @return [Array<String>] the crawled records, then the static records
        #
        def index_paths(ctx)
          ctx.store.paths + static_paths(ctx)
        end

        #
        # The legacy rows, built by a **pubid-v1 child process** and read back —
        # only when the fetch rebuilt the data.
        #
        # `index-v1.yaml` is the index the released `relaton-iso` line reads, and
        # its rows are the hash pubid **v1** renders. pubid v1 and the pubid v2
        # this gem runs on both define `Pubid::Iso::Identifier`, so the
        # repository's `build_index_v1.rb` runs standalone with its own
        # dependency set (`bundler/inline`), spawned through
        # {Context#run_subprocess} from the output root exactly as `crawler.rb`
        # spawns it. It indexes `data/**` and `static/**` from each record's
        # primary docidentifier string alone, immune to data-model drift between
        # the two gem lines. The rows are handed to the pipeline, which writes
        # the file again from them — one writer for the index's shape, and a
        # rewrite that is byte-identical to the child's.
        #
        # A **skipped** crawl (the feed unchanged) answers `nil` and declines:
        # nothing is written and the committed `index-v1.yaml` stays as it is.
        # That is the repository's own `if rebuilt` — the legacy index is
        # rebuilt from scratch, so rebuilding it against data the run did not
        # touch would only risk republishing a different file. A child that
        # produced no row declines for the same reason a failed crawl must not
        # replace a published index with `--- []`.
        #
        # @param ctx [Context]
        # @return [Array<Array(Hash, String)>, nil] nil when the fetch skipped
        #   or the child wrote no row
        # @raise [Errors::Error] the child process failed
        #
        def derive_v1_rows(ctx)
          return nil unless @rebuilt

          # A stale legacy index would be read back as though the child had just
          # written it, so it goes first — the repository's script does the same.
          FileUtils.rm_f(ctx.stage_path(LEGACY_INDEX))
          ctx.run_subprocess([RbConfig.ruby, LEGACY_SCRIPT])

          rows = legacy_rows(ctx)
          rows.empty? ? nil : rows
        end

        private

        #
        # The pubid smoke test (`pubid_check.rb`): three known designations must
        # parse to themselves, or the crawl stops here.
        #
        def verify_pubid!
          PUBID_SAMPLES.each do |printed|
            parsed = begin
              self.class.pubid_class.parse(printed).to_s
            rescue StandardError => e
              pubid_refused!(printed, "#{e.class}: #{e.message}")
            end
            pubid_refused!(printed, "parsed as `#{parsed}`") unless parsed == printed
          end
        end

        def pubid_refused!(printed, reason)
          raise Errors::ValidationError.new(
            "pubid cannot parse `#{printed}` (#{reason}); aborting before the " \
            "crawl overwrites data/ and the indexes",
            field: :pubid,
          )
        end

        #
        # Append the joint designations the feed does not carry (`joint-
        # identifiers.yaml`, in the repository root) to the records it names.
        #
        # A designation the record already carries is only marked primary, as
        # the overlay says; one it lacks is appended. A record the crawl did
        # not produce is left alone — the overlay names files, never documents.
        # Each record the overlay **changed** is staged, so the workflow commits
        # it, and counted as a written file: the overlay runs on a skipped crawl
        # too, and a designation it added is a change the index must see — while
        # an overlay that changed nothing leaves the run's `files_written` at
        # zero, which is what lets {Adapter#unchanged_index?} skip the rebuild.
        #
        # @param ctx [Context]
        # @return [void]
        #
        def apply_joint_identifiers(ctx)
          path = ctx.stage_path(JOINT_IDENTIFIERS)
          return unless File.exist?(path)

          YAML.safe_load_file(path, permitted_classes: [Date, Time]).each do |file, additions|
            target = File.join(ctx.output_dir, file)
            next unless File.exist?(target)

            written = File.read(target, encoding: "UTF-8")
            item = Relaton::Iso::Item.from_yaml(written)
            Array(additions).each { |addition| merge_designation(item, addition) }
            amended = item.to_yaml
            next if amended == written

            ctx.telemetry.increment(:files_written)
            ctx.stage(ctx.store.write_file(target, amended))
          end
        end

        def merge_designation(item, addition)
          existing = item.docidentifier.find do |did|
            did.type.to_s == addition["type"].to_s && did.content.to_s == addition["content"].to_s
          end
          if existing
            existing.primary = true if addition["primary"]
          else
            item.docidentifier << Relaton::Bib::Docidentifier.new(
              content: addition["content"], type: addition["type"], primary: addition["primary"],
            )
          end
        end

        # The rows the child wrote, as `[pubid-v1 hash, file]` pairs in the
        # child's own order.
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

        # @param ctx [Context]
        # @return [Array<String>] the static records under `static/`, sorted
        def static_paths(ctx)
          Dir[File.join(ctx.output_dir, STATIC_GLOB)].sort
        end
      end
    end
  end
end

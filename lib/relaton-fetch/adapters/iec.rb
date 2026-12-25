# frozen_string_literal: true

require "fileutils"

module Relaton
  module Fetch
    module Adapters
      #
      # IEC — the International Electrotechnical Commission's publications, as
      # `relaton-data-iec` publishes them: the webstore catalogue from the
      # Harmonized API's `/publications` endpoint (about 33,000 records at the
      # 2026-12 census), the in-development projects from `/projects` under
      # `data/projects`, and a hand-kept `static/` tree.
      #
      # A **wrapped** dataset with **two fetchers and one tree**: the flavor's
      # `DataFetcher` writes the publications into `data/` and indexes them, and
      # `ProjectFetcher` — its subclass — writes the projects into `data/projects`
      # *without* indexing them (the publications tree and its machine index stay
      # publications-only; the API ingest picks the subtree up by glob). Both are
      # driven by a change cursor the crawl must commit, and both authenticate
      # with the same OAuth client credential, which the shared workflow passes as
      # **one** `secrets.args` string carrying two words.
      #
      # What `crawler.rb` does today, kept exactly:
      #
      #   mode = ARGV.shift || "latest"
      #   ENV["IEC_HAPI_PROJ_PUBS_KEY"]    = ARGV.shift
      #   ENV["IEC_HAPI_PROJ_PUBS_SECRET"] = ARGV.shift
      #   FileUtils.rm Dir.glob("index-v2*") unless mode == "latest"
      #   Relaton::Iec::DataFetcher.fetch("iec-harmonised-#{mode}")
      #   Relaton::Iec::ProjectFetcher.fetch("iec-projects-#{mode}", output: "data/projects")
      #   Dir["static/*.yaml"].each { |f| index.add_or_update Pubid::Iec::Identifier.parse(…), f }
      #   index.save
      #   BUNDLE_GEMFILE=Gemfile.legacy bundle exec ruby crawler_legacy.rb   # index-v1
      #   git add last_change.txt last_change_projects.txt
      #
      # The argv words are the declared positionals (`MODE`, then the two
      # secrets, applied to the environment in {#prepare} because the fetcher
      # reads them there); the static merge is {#index_paths}; the legacy index is
      # a pubid-v1 child process under the repository's `Gemfile.legacy`
      # ({#derive_v1_rows}); and the two cursors are `commit_paths`. See
      # docs/adapters/iec.md.
      #
      class Iec < Adapter
        dataset "iec"
        mode :passthrough
        # The publications, then the projects — in that order, because an
        # `all`-mode publications fetch wipes `data/` wholesale, and the
        # projects fetch writes into a subdirectory of it. `latest` is the
        # declared source; `all` is the `MODE` positional ({#source_for}).
        sources "iec-harmonised-latest", { "iec-projects-latest" => "data/projects" }
        pubid_flavor :Iec
        item_class Relaton::Iec::Item
        display "IEC"
        source_url "https://api.iec.ch/harmonized/publications"
        default_prefix "IEC"
        index_name "index-v2"
        # Released relaton-iec still reads `index-v1.zip` from this branch, and
        # its rows are pubid-v1 hashes — see {#derive_v1_rows}.
        derives_v1 true
        # The repository's crawler calls both fetchers with no `prune:`: an
        # `all`-mode run wipes `data/` itself (the fetcher's legacy no-prune
        # path), a `latest` run only adds, and nothing is deleted per record.
        prune :none
        positional "MODE", desc: "latest (query from the change cursor) or all (rebuild)"
        positional "HAPI_KEY",
                   desc: "the Harmonized API OAuth client key (IEC_HAPI_PROJ_PUBS_KEY)",
                   secret: true, required: true
        positional "HAPI_SECRET",
                   desc: "the Harmonized API OAuth client secret (IEC_HAPI_PROJ_PUBS_SECRET)",
                   secret: true, required: true
        # The change cursors both fetchers read and write
        # (`DataFetcher#save_last_change`): without them in the stage list every
        # run re-queries from the same committed cursor.
        commit_paths "last_change.txt", "last_change_projects.txt"

        # The two crawl modes the source names carry.
        MODES = Relaton::Shareable.deep_freeze(%w[latest all])

        # The environment the fetcher reads its OAuth client credential from:
        # the two secret positionals, by the names `crawler.rb` sets.
        KEY_ENV = "IEC_HAPI_PROJ_PUBS_KEY".freeze
        SECRET_ENV = "IEC_HAPI_PROJ_PUBS_SECRET".freeze

        # The repository's own legacy-index builder and the Gemfile it runs
        # under: pubid v1's `Pubid::Iec::Identifier` collides with the v2
        # constant this gem loads, so `crawler_legacy.rb` carries its own
        # dependency set and runs in a child process.
        LEGACY_SCRIPT = "crawler_legacy.rb".freeze
        LEGACY_GEMFILE = "Gemfile.legacy".freeze
        LEGACY_INDEX = "index-v1.yaml".freeze

        # Hand-kept records indexed beside the publications. The projects tree
        # is deliberately **not** indexed: the repository's own index covers
        # `data/*.yaml` and `static/*.yaml`, and nothing under `data/projects`.
        STATIC_GLOB = "static/*.yaml".freeze

        #
        # Hand the fetchers their credential, and start an `all` run from an
        # empty index.
        #
        # The credential is set in the environment because that is where the
        # flavor's fetcher reads it (`ENV.fetch` in `#access_token`); the
        # values are the two secret positionals, and what was there before is
        # put back in {#after_crawl}.
        #
        # The index wipe is the repository's own, and only for `all`: the
        # fetcher rebuilds its index from the files it finds, and an `all` run
        # has just emptied the tree they named.
        #
        # @param ctx [Context]
        # @return [void]
        # @raise [Errors::ValidationError] the `MODE` positional is not a mode
        #
        def prepare(ctx)
          mode = mode(ctx) # refuse an unknown mode before anything is touched
          @env = { KEY_ENV => ENV[KEY_ENV], SECRET_ENV => ENV[SECRET_ENV] }
          ENV[KEY_ENV] = ctx.positional("HAPI_KEY")
          ENV[SECRET_ENV] = ctx.positional("HAPI_SECRET")
          return if ctx.options.dry_run || mode != "all"

          FileUtils.rm_f(Dir[File.join(ctx.output_dir, "index-v2*")])
        end

        #
        # Fetch one source with the fetcher class that owns it: the
        # publications with `Relaton::Iec::DataFetcher`, the projects with its
        # subclass `Relaton::Iec::ProjectFetcher`.
        #
        # Both write their cursor, and the publications fetcher its index,
        # relative to the working directory, as the repository's own crawler
        # runs from the repository root — so the call is made from the output
        # root, whatever directory the crawl was started in.
        #
        # @param record [Record] the synthetic record of one declared source
        # @param ctx [Context]
        # @return [Object] whatever the flavor's fetcher answers
        #
        def fetch(record, ctx)
          # `relaton` lazy-loads a flavor's fetcher: its processor requires the
          # file inside `fetch_data`, so nothing has loaded it by the time a
          # crawl gets here — and `relaton-fetch list`, which reads every
          # adapter's declarations, must not load ten crawlers to do it. The
          # projects fetcher is the publications fetcher's subclass, so it
          # loads after it.
          require "relaton/iec/data_fetcher"
          require "relaton/iec/project_fetcher"

          Dir.chdir(ctx.output_dir) do
            fetcher_for(record).fetch(source_for(record, ctx), **ctx.fetch_opts(record.raw["output_subdir"]))
          end
        end

        #
        # The source the fetcher is given: the declared one, with the `MODE`
        # positional in place of `latest` when the dispatch named `all`.
        #
        # @param record [Record] the synthetic record of one declared source
        # @param ctx [Context]
        # @return [String] the source name
        #
        def source_for(record, ctx)
          record.raw["source"].sub(/-latest\z/, "-#{mode(ctx)}")
        end

        #
        # Put the credential back.
        #
        # @param ctx [Context]
        # @return [void]
        #
        def after_crawl(ctx)
          @env&.each { |name, value| ENV[name] = value }
        end

        #
        # The indexed records: the publications, then the static tree — the
        # fetcher's own `rebuild_index` order. The projects subtree is left out
        # on purpose (see {STATIC_GLOB}).
        #
        # @param ctx [Context]
        # @return [Array<String>] the publication records, then the static records
        #
        def index_paths(ctx)
          Dir[File.join(ctx.store.dir, "*.yaml")].sort + static_paths(ctx)
        end

        #
        # The second index row every consolidated publication has always carried.
        #
        # `index-v2` holds **two** rows for each publication whose designation
        # wraps a consolidated edition — a VAP over one (`CISPR
        # 11:2015+AMD1:2016+AMD2:2019 CSV`), or a corrigendum over that VAP
        # (`IEC 60335-1:2001+AMD1:2004 CSV/COR1:2005`); 1,897 records at the
        # 2026-12 census: the row the designation parses to today, whose
        # consolidated base states the `consolidates` edge pubid derives from the
        # `+AMD` chain (pubid#806), and an older row whose base carries the
        # `identifiers` and no edge at all — the shape the same designation
        # parsed to before that key existed. Nothing ever removed the older one:
        # `Relaton::Index` files a row under its raw hash, which the derived edge
        # changes, and a `latest` run keeps the index it adds to. So a consumer
        # that reads either form resolves the designation to the consolidated
        # file.
        #
        # The first rebuild from scratch — one row per record, keyed on the
        # designation's parse — dropped all 1,897 (relaton-data-iec `fc2dae86`:
        # 35,046 rows to 33,149, the same 33,149 files). This hook puts them
        # back: the alias is the same parsed identifier with the derived edge
        # removed, which is exactly what a stored row that predates the graph
        # key round-trips as (`derive_relations!` never re-derives a row read
        # back off the wire, so the alias survives the index's own
        # materialization). Records whose VAP wraps a single document (`IEC CA
        # 01:2020 CSV`) never had a second row, and get none.
        #
        # @param item [Relaton::Iec::Item] the stored record
        # @return [Array<Pubid::Iec::Identifier>] the legacy alias row's id, or
        #   none for a record that never had one
        #
        def index_aliases(item)
          docid = item.docidentifier.find(&:primary) || item.docidentifier.first
          pubid = parse_pubid(docid.content.to_s) if docid
          consolidated = consolidated_identifier(pubid)
          return [] unless consolidated

          consolidated.relations = nil
          [pubid]
        rescue Pubid::Errors::Error
          # A designation pubid cannot read is already reported once, as a record
          # left out of the index; it has no alias row to lose as well.
          []
        end

        #
        # The legacy rows, built by a **pubid-v1 child process** and read back.
        #
        # `index-v1.yaml` is the index the released `relaton-iec` line reads, and
        # its rows are the flat hash pubid **v1** renders
        # (`{publisher: "IEC", number: "60034", part: "1", year: 2022}`). pubid v1
        # and the pubid v2 this gem runs on both define `Pubid::Iec::Identifier`,
        # so the repository's `crawler_legacy.rb` runs under its own
        # `Gemfile.legacy`, in a child process — exactly the two commands
        # `crawler.rb` issues: the legacy bundle installed (it is not the
        # bundle the crawl runs in), then the script under `bundle exec`
        # ({Context#run_subprocess} sets `BUNDLE_GEMFILE` and unrolls the
        # parent's bundle). The child reads only each record's primary
        # docidentifier string, over `data/*.yaml` and `static/*.yaml` — the
        # same two trees {#index_paths} names.
        #
        # Answering `nil` **declines** when the child wrote no row: a published
        # `index-v1.yaml` stays published rather than being replaced by `--- []`.
        #
        # @param ctx [Context]
        # @return [Array<Array(Hash, String)>, nil] nil when the child wrote none
        # @raise [Errors::Error] the child process failed
        #
        def derive_v1_rows(ctx)
          # A stale legacy index would be read back as though the child had just
          # written it, so it goes first — the repository's script does the same.
          FileUtils.rm_f(ctx.stage_path(LEGACY_INDEX))
          ctx.run_subprocess(%w[bundle install --quiet], gemfile: LEGACY_GEMFILE)
          ctx.run_subprocess(%w[bundle exec ruby] + [LEGACY_SCRIPT], gemfile: LEGACY_GEMFILE)

          rows = legacy_rows(ctx)
          rows.empty? ? nil : rows
        end

        private

        #
        # The consolidated edition a parsed designation wraps, when it states the
        # edge the legacy alias drops — the one thing that makes a record two
        # rows. Everything else — a plain standard, a project, a VAP over a
        # single document, a designation that would not parse — is one row per
        # record, as it always was.
        #
        # The walk is the designation's own: `CISPR 11:2015+AMD1:2016 CSV` is a
        # VAP over the consolidated edition, and `IEC 60335-1:2001+AMD1:2004
        # CSV/COR1:2005` a corrigendum over that VAP, so the edge sits one level
        # deeper and both shapes own the same alias.
        #
        # @param pubid [Pubid::Iec::Identifier, nil] the primary docidentifier, parsed
        # @return [Pubid::Iec::Identifiers::ConsolidatedIdentifier, nil]
        #
        def consolidated_identifier(pubid)
          node = pubid
          while node
            return node if states_consolidates_edge?(node)

            node = wrapper?(node) ? node.base : nil
          end
          nil
        end

        # @param node [Pubid::Iec::Identifier]
        # @return [Boolean] whether this is the consolidated edition with its edge
        def states_consolidates_edge?(node)
          node.is_a?(Pubid::Iec::Identifiers::ConsolidatedIdentifier) && node.relations&.any?
        end

        # @param node [Pubid::Iec::Identifier]
        # @return [Boolean] whether the designation wraps another identifier
        def wrapper?(node)
          node.is_a?(Pubid::Iec::Identifiers::VapIdentifier) ||
            node.is_a?(Pubid::Iec::SupplementIdentifier)
        end

        #
        # The fetcher class that owns a source: the publications fetcher, or
        # its subclass for the source that writes into a subdirectory.
        #
        # @param record [Record] the synthetic record of one declared source
        # @return [Class]
        #
        def fetcher_for(record)
          record.raw["output_subdir"] ? Relaton::Iec::ProjectFetcher : Relaton::Iec::DataFetcher
        end

        # The crawl mode: the `MODE` positional, or the repository's default.
        #
        # @param ctx [Context]
        # @return [String] "latest" or "all"
        # @raise [Errors::ValidationError] the positional names no mode
        #
        def mode(ctx)
          value = ctx.positional("MODE") || MODES.first
          return value if MODES.include?(value)

          raise Errors::ValidationError.new(
            "unknown IEC crawl mode `#{value}`; expected one of #{MODES.join(', ')}",
            field: :mode,
          )
        end

        # The rows the child wrote, as `[pubid-v1 hash, file]` pairs in the
        # child's own order (pubid v1's sort by document number — kept, since a
        # pubid-less index preserves insertion order).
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

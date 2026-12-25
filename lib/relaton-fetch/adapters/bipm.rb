# frozen_string_literal: true

require "date"
require "fileutils"
require "open3"
require "rbconfig"
require "yaml"

module Relaton
  module Fetch
    module Adapters
      #
      # BIPM — the International Bureau of Weights and Measures' publications, as
      # `relaton-data-bipm` publishes them in one **nested** `data/`: the
      # committee documents and meetings of the CGPM, the CIPM, the consultative
      # committees and the JCRB (`data/<committee>/meeting/[<type>/]…`), the
      # Metrologia journal articles, volumes and issues (`data/metrologia-*.yaml`)
      # and the SI Brochure (`data/si-brochure.yaml`) — 7,920 records at the
      # 2026-12 census, one `pubid:bipm` index for all of them, plus one curated
      # record under `static/`.
      #
      # A **wrapped** dataset with **three sources and one tree**: ONE
      # `Relaton::Bipm::DataFetcher` instance reads three sibling checkouts —
      # `bipm-data-outcomes`, `bipm-si-brochure` and the **private**
      # `rawdata-bipm-metrologia` — and writes all three into the same `data/`,
      # which is kept between crawls. That is why this adapter declares no
      # `sources`: the run is one bulk unit (the pipeline's instance-API shape),
      # and {#fetch} runs the three fetches on one instance.
      #
      # What `crawler.rb` does today, kept exactly:
      #
      #   pat = ARGV.shift
      #   clone the three checkouts (the private one with the PAT in the URL)
      #   rewrite bipm-si-brochure/metanorma.yml (inline the collection entries)
      #   bundle update ; bundle exec ruby build_rxl_only.rb      # RXL-only site build
      #   fetcher = Relaton::Bipm::DataFetcher.new('data', 'yaml')
      #   fetcher.fetch 'bipm-data-outcomes' ; … 'bipm-si-brochure' ; … 'rawdata-bipm-metrologia'
      #   BipmIndexBuilder.add_static_to_index_v2 fetcher ; fetcher.index.save
      #   fetcher.prune_unwritten
      #   BipmIndexBuilder.build_index_v1
      #
      # The PAT is the `RELATON_CI_PAT` positional — shaped and `secret:`, so
      # git's own output cannot leak it (the crawler's `label:`). The clone and
      # the brochure build are {#prepare}'s; the static merge is {#index_paths}
      # (the pipeline rebuilds the index from scratch, so merging into the pooled
      # index would be undone); the prune is the pipeline's `prune_unwritten`,
      # against the fetcher's own ledger ({#written_paths}); and the legacy index
      # is {#derive_v1_rows}, keyed with the retained `Relaton::Bipm::Id` parser.
      # The `rm index-*` before the fetch is gone by design. See
      # docs/adapters/bipm.md.
      #
      class Bipm < Adapter
        dataset "bipm"
        mode :passthrough
        pubid_flavor :Bipm
        item_class Relaton::Bipm::Item
        display "BIPM"
        source_url "https://www.bipm.org/"
        default_prefix "BIPM"
        index_name "index-v2"
        # Released consumers still read the legacy bespoke index from this branch.
        derives_v1 true
        # The repository's own 90% ratio guard is the pipeline's `:guard`.
        prune :guard
        # The three sources write one tree that is kept between crawls: the
        # pipeline deletes what the run did not write, once, after all three.
        prune_unwritten true
        # A PAT that can read the private Metrologia dataset, shaped the way a
        # GitHub token looks: a word that is not one is nobody's, so the crawl
        # fails on "no token" rather than on a clone with a credential garbage
        # in its URL. Not `required:` — a checkout already in the output root
        # needs no token (how a local run reads the sources).
        positional "RELATON_CI_PAT",
                   desc: "a GitHub PAT that can read relaton/rawdata-bipm-metrologia " \
                         "(RELATON_CI_PAT); needed only when the checkout is absent",
                   secret: true,
                   match: /\A(?:gh[pousr]_|github_pat_)\w+\z/

        # The three sibling checkouts, in the order the crawler fetches them.
        OUTCOMES = "bipm-data-outcomes".freeze
        BROCHURE = "bipm-si-brochure".freeze
        METROLOGIA = "rawdata-bipm-metrologia".freeze
        SOURCES = Relaton::Shareable.deep_freeze([OUTCOMES, BROCHURE, METROLOGIA])

        # Where each checkout comes from. The Metrologia data is the **private**
        # repository, cloned at the snapshot its NISO/JATS parser reads.
        SOURCE_URLS = Relaton::Shareable.deep_freeze(
          OUTCOMES => "https://github.com/metanorma/bipm-data-outcomes.git",
          BROCHURE => "https://github.com/metanorma/bipm-si-brochure.git",
          METROLOGIA => "https://github.com/relaton/rawdata-bipm-metrologia.git",
        )
        METROLOGIA_BRANCH = "2023-04-23".freeze

        # How a clone authenticates against GitHub over HTTPS.
        AUTHENTICATED = "https://%s@".freeze

        # The SI brochure's site build, inside its clone.
        SITE_CONFIG = "metanorma.yml".freeze
        BUILD_SCRIPT = "build_rxl_only.rb".freeze

        # Only RXL is consumed downstream (`SiBrochureParser` reads
        # `_site/documents/**/*.rxl`). A full-format build blows past GitHub
        # Actions' 6h job limit, so the repository drops a tiny script into the
        # clone that forces `extensions: rxl`, then runs `site generate`
        # (metanorma/metanorma-cli#418). Kept verbatim.
        BUILD_SOURCE = <<~'RUBY'.freeze
          require "bundler/setup"
          require "metanorma/cli"

          module Metanorma::Cli
            class Compiler
              orig_init = instance_method(:initialize)
              define_method(:initialize) do |file, options|
                options = (options.is_a?(Hash) ? options : {}).dup
                options[:extensions] ||= "rxl" unless options["extensions"]
                options[:novalid] = true
                orig_init.bind(self).call(file, options)
              end
            end
          end

          Metanorma::Cli.start(["site", "generate", "--agree-to-terms"])
        RUBY

        # The curated records the repository keeps beside the crawled ones.
        STATIC_GLOB = "static/**/*.yaml".freeze

        # The fetcher's output directory, relative to the repository root.
        DATA = "data".freeze

        # The wire type of the one identifier that owns two rows per record.
        SI_BROCHURE_TYPE = "pubid:bipm:si-brochure".freeze

        #
        # Obtain the three checkouts, then build the brochure's RXLs.
        #
        # A checkout already in the output root is used as it is — built
        # included — and nothing is cloned: that is the crawler's `unless
        # Dir.exist?`, and how a local run reads the sources without a token
        # (the checkouts are gitignored, so CI always starts without them and
        # the build always runs there). `data/` is **not** touched: the tree is
        # kept between crawls and pruned at the end.
        #
        # The order is the crawler's: sources first, then the brochure build
        # (it reads the clone it just got), each step failing the crawl when it
        # fails.
        #
        # @param ctx [Context]
        # @return [void]
        # @raise [Errors::ValidationError] the private checkout is absent and no
        #   PAT was given
        # @raise [Errors::Error] a clone or the build failed
        #
        def prepare(ctx)
          return if ctx.options.dry_run

          cloned = SOURCES.filter_map do |source|
            next if checkout?(ctx, source)

            clone_source(ctx, source)
            source
          end
          build_brochure(ctx) if cloned.include?(BROCHURE)
        end

        #
        # Run the three fetches on one fetcher instance.
        #
        # One instance is the point: it tracks every file the three parsers
        # write, which is the ledger the prune at the end reads ({#written_paths})
        # — a fetcher per source would see the other sources' records as
        # unwritten. Each `fetch` is the flavor's own (harvest, then `index.save`
        # and `report_errors`), called with the source string the crawler passes.
        #
        # The fetcher writes relative to the working directory, as the
        # repository's own crawler runs from the repository root — so the whole
        # sequence runs from the output root, whatever directory the crawl was
        # started in.
        #
        # @param _record [Record] the one synthetic record of the bulk crawl —
        #   the unit is the whole harvest, so it names no source
        # @param ctx [Context]
        # @return [Object] whatever the last fetch answers
        #
        def fetch(_record, ctx)
          # `relaton` lazy-loads a flavor's fetcher: its processor requires the
          # file inside `fetch_data`, so nothing has loaded it by the time a
          # crawl gets here — and `relaton-fetch list`, which reads every
          # adapter's declarations, must not load ten crawlers to do it.
          require "relaton/bipm/data_fetcher"

          Dir.chdir(ctx.output_dir) do
            fetcher = Relaton::Bipm::DataFetcher.new(DATA, Context::RECORD_FORMAT)
            SOURCES.each { |source| fetcher.fetch(source) }
            # The crawler's last save, after it appended `static/**` to the
            # pooled index. The static rows are the pipeline's now
            # ({#index_paths}); the save stays, so the pooled index the three
            # fetches filled is on disk before the pipeline rebuilds it.
            fetcher.index.save
            # Every path the parsers processed — a byte-identical record
            # included: the fetcher skips the write and keeps the file, so its
            # mtime says "stale" and its ledger says "seen".
            @written = fetcher.files.to_a
          end
        end

        #
        # A harvest that produced nothing is never publishable: an empty `data/`
        # would be committed beside a full index. The repository's crawler has
        # no such guard (its three sources raise on a missing checkout); this is
        # the one deliberate addition, and the rule the rest of the fleet keeps.
        #
        # @param ctx [Context]
        # @return [void]
        # @raise [Errors::ValidationError] the crawl produced no record
        #
        def validate_corpus(ctx)
          return unless ctx.store.paths.empty?

          raise Errors::ValidationError.new(
            "the three sources produced no record; refusing to publish an empty corpus",
            field: :corpus,
          )
        end

        #
        # The indexed records: every crawled publication, then the curated ones.
        #
        # The repository's crawler appended `static/**` to the pooled index
        # after the three fetches (`add_static_to_index_v2`, through the
        # fetcher's own guarded `add_to_index`). Here the index is rebuilt from
        # scratch after `after_crawl`, so the tree is named where the build
        # reads its paths — and last, because `add_or_update` replaces the row of
        # an equal key and a curated record wins over a crawled twin.
        #
        # @param ctx [Context]
        # @return [Array<String>] the crawled records, then the static records
        #
        def index_paths(ctx)
          ctx.store.paths + static_paths(ctx)
        end

        #
        # The index key of a record: its **docnumber** whenever the grammar
        # reads it, and the parsed primary docidentifier otherwise.
        #
        # That is what the crawl keys on. `DataOutcomesParser#add_to_index`
        # passes the `docnumber` of every committee document and meeting — the
        # same string as the record's first primary docidentifier, so the two
        # agree — and the Metrologia parser passes the first docidentifier
        # because Metrologia records carry no docnumber at all. The SI Brochure's
        # docnumber (`SI Brochure 9e v3.01 (2019/2024, E)`) is the key its E row
        # is filed under; its F row is an alias ({#index_aliases}).
        #
        # @param pubid [Pubid::Identifier] the primary docidentifier, parsed
        # @param item [Object] the stored record
        # @return [Pubid::Identifier] the index key of the record
        #
        def index_pubid(pubid, item)
          docnumber = item.docnumber.to_s
          return pubid if docnumber.empty?

          self.class.pubid_class.parse(docnumber)
        rescue StandardError
          pubid
        end

        #
        # The extra rows of the one record that owns two: the SI Brochure.
        #
        # `SiBrochureParser` indexes once per language file it reads (the E and
        # the F RXL, merged into one `data/si-brochure.yaml`), which is why that
        # file owns two rows. Every other record is one row per document: the
        # `fr` and combined "en / fr" docidentifiers of the committee documents
        # and meetings are deliberately left out, exactly as the crawl leaves
        # them.
        #
        # @param item [Object] the stored record
        # @return [Array<Pubid::Identifier>] the language variants of an SI
        #   Brochure record, empty for every other record
        #
        def index_aliases(item)
          primaries = item.docidentifier.select(&:primary).filter_map do |docid|
            self.class.pubid_class.parse(docid.content.to_s)
          rescue StandardError
            nil
          end
          return [] unless primaries.any? { |pubid| pubid.to_hash["_type"] == SI_BROCHURE_TYPE }

          primaries.select { |pubid| pubid.to_hash["_type"] == SI_BROCHURE_TYPE }
        end

        #
        # The paths this run processed, from the fetcher's own ledger — so a
        # byte-identical record the fetcher did not rewrite is kept, and only a
        # document the three sources no longer carry is pruned ({Adapter#prune_unwritten}).
        #
        # @param ctx [Context]
        # @return [Array<String>, nil] absolute paths; nil before a fetch ran
        #
        def written_paths(ctx)
          return nil unless @written

          @written.map { |path| File.expand_path(path, ctx.output_dir) }
        end

        #
        # The legacy rows (`index-v1`): one per record under `data/` and
        # `static/`, keyed with the bespoke `{group, type, number, year}` hash
        # the retained `Relaton::Bipm::Id` parser derives from the record's
        # designations — the shape released consumers of this branch still read.
        #
        # A record none of whose candidates that grammar reads is skipped with a
        # warning (the repository's own rule: the "not supported" CIPM MRA
        # document under `static/`), never fatal. In-process: this parser is
        # relaton's, not pubid v1's, so nothing collides.
        #
        # @param ctx [Context]
        # @return [Array<Array(Hash, String)>] `[key, file]`, in record order
        #
        def derive_v1_rows(ctx)
          index_paths(ctx).filter_map do |path|
            doc = YAML.safe_load(File.read(path, encoding: "UTF-8"),
                                 permitted_classes: [Date, Time], aliases: true)
            key = legacy_key(legacy_candidates(doc))
            next [key, path.delete_prefix("#{ctx.output_dir}/")] if key

            skip_legacy(ctx, path, doc)
          rescue StandardError => e
            unreadable_v1_record(ctx, path, e)
            nil
          end
        end

        #
        # The `index-v1` row id a printed designation derives to, for the shared
        # examples: the bespoke hash of the designation itself, or of the same
        # without its `BIPM ` prefix.
        #
        # @param printed [String] a record's primary docidentifier
        # @return [Hash] the `index-v1` row id
        #
        def legacy_row_id_for(printed)
          key = legacy_key([printed])
          raise Errors::IndexBuildError, "#{printed}: the legacy Id grammar reads no candidate" unless key

          key
        end

        private

        # @param ctx [Context]
        # @param source [String] a checkout's name
        # @return [Boolean] whether the output root already holds the checkout
        def checkout?(ctx, source)
          File.exist?(File.join(ctx.output_dir, source))
        end

        #
        # Clone one checkout into the output root, one commit deep (the fetches
        # read only the files of the checkout). The private one authenticates
        # with the PAT and is pinned to the snapshot its parser reads.
        #
        # The token travels in the URL, which git prints when it fails — so the
        # command is never logged with it (the public URL is), and git's own
        # output goes through {Context#mask} before it reaches the log.
        #
        # @param ctx [Context]
        # @param source [String] a checkout's name
        # @return [void]
        # @raise [Errors::ValidationError] the private checkout needs a token
        #   and none was given
        # @raise [Errors::Error] the clone failed
        #
        def clone_source(ctx, source)
          url, branch = SOURCE_URLS[source], nil
          token = nil
          if source == METROLOGIA
            token = ctx.positional("RELATON_CI_PAT").to_s
            unless token.match?(self.class.settings[:positionals].first[:match])
              raise Errors::ValidationError.new(
                "no #{METROLOGIA} token: the RELATON_CI_PAT argument is missing or is " \
                "not a GitHub PAT (secret RELATON_CI_PAT)",
                field: :token,
              )
            end

            url = url.sub("https://", format(AUTHENTICATED, token))
            branch = METROLOGIA_BRANCH
          end

          ctx.logger.info { "cloning #{SOURCE_URLS[source]} into #{source}/" }
          args = ["git", "clone", "--depth", "1", "--quiet"]
          args.concat(["-b", branch]) if branch
          output, status = Open3.capture2e(*args, url, source, chdir: ctx.output_dir)
          ctx.logger.info { ctx.mask(output) } unless output.to_s.empty?
          return if status.success?

          # only git can have made it: it did not exist before
          FileUtils.rm_rf(File.join(ctx.output_dir, source))
          raise Errors::Error, "cannot clone #{SOURCE_URLS[source]} (#{status.exitstatus})"
        end

        #
        # The SI brochure's RXL-only site build, in its clone, unbundled: the
        # clone carries its own Gemfile (metanorma-bipm and the PDF toolchain),
        # which this gem must never resolve.
        #
        # The collection entries of `metanorma.yml` are expanded to their child
        # `.adoc` files first: the collection render path uses
        # `Metanorma::Compile` directly, so the RXL-only patch never reaches it,
        # and it needs the presentation XML an RXL-only build does not write.
        #
        # @param ctx [Context]
        # @return [void]
        # @raise [Errors::Error] a step failed
        #
        def build_brochure(ctx)
          dir = File.join(ctx.output_dir, BROCHURE)
          expand_site_config(ctx, dir)
          File.write(File.join(dir, BUILD_SCRIPT), BUILD_SOURCE)
          ctx.run_subprocess(%w[bundle update], cwd: dir)
          ctx.run_subprocess([RbConfig.ruby, BUILD_SCRIPT], cwd: dir)
        end

        # Inline every collection entry of the site config as its docref files.
        #
        # @param ctx [Context]
        # @param dir [String] the brochure checkout
        # @return [void]
        def expand_site_config(ctx, dir)
          path = File.join(dir, SITE_CONFIG)
          config = YAML.load_file(path)
          files = Array(config.dig("metanorma", "source", "files")).flat_map do |entry|
            next [] if entry.nil?
            next [entry] unless entry.end_with?(".yml", ".yaml")

            collection = YAML.load_file(File.join(dir, entry))
            Array(collection.dig("manifest", "docref")).map { |docref| File.join(File.dirname(entry), docref["file"]) }
          end
          config["metanorma"]["source"]["files"] = files
          File.write(path, config.to_yaml)
        rescue StandardError => e
          raise Errors::Error, "cannot prepare #{BROCHURE}/#{SITE_CONFIG}: #{e.message}"
        end

        # @param ctx [Context]
        # @return [Array<String>] the curated records under `static/`, sorted
        def static_paths(ctx)
          Dir[File.join(ctx.output_dir, STATIC_GLOB)].sort
        end

        #
        # The ids to try for one record, in the repository's order: the first
        # docidentifier, then every BIPM docidentifier and the docnumber — each
        # also without its leading `BIPM ` (as `Bibliography.search` strips it),
        # because the SI Brochure's first docidentifier is its French one.
        #
        # @param doc [Hash, nil] a record, read without a model
        # @return [Array<String>]
        #
        def legacy_candidates(doc)
          entries = Array(doc.is_a?(Hash) ? doc["docidentifier"] : nil)
          ids = entries.select { |d| d.is_a?(Hash) && d["type"] == "BIPM" }.map { |d| d["content"] }
          ids.unshift(entries.first.is_a?(Hash) ? entries.first["content"] : nil)
          ids << (doc.is_a?(Hash) ? doc["docnumber"] : nil)
          ids.grep(String).flat_map { |id| [id, id.sub(/\ABIPM\s/, "")] }.uniq
        end

        # A record the legacy grammar reads no candidate of: warned and left
        # out of `index-v1`, exactly as the repository skips it — never dropped
        # from `data/` or from the structured index.
        #
        # @param ctx [Context]
        # @param path [String] the record's path
        # @param doc [Hash, nil] the record, read without a model
        # @return [nil]
        def skip_legacy(ctx, path, doc)
          rel = path.delete_prefix("#{ctx.output_dir}/")
          ctx.telemetry.warn("index-v1: no legacy id for #{rel} (#{legacy_candidates(doc).first}); " \
                             "the record is kept in data/ and in index-v2")
          nil
        end

        # The bespoke Id hash of the first candidate the legacy grammar accepts,
        # or nil when it accepts none.
        #
        # @param candidates [Array<String>]
        # @return [Hash, nil]
        def legacy_key(candidates)
          candidates.each do |id|
            return Relaton::Bipm::Id.new.parse(id).to_hash
          rescue Relaton::RequestError
            next
          end
          nil
        end
      end
    end
  end
end

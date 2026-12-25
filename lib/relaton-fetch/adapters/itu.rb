# frozen_string_literal: true

require "fileutils"
require "open3"

module Relaton
  module Fetch
    module Adapters
      #
      # ITU — the International Telecommunication Union's publications for both
      # sectors, as `relaton-data-itu` publishes them in one flat `data/`:
      # ITU-R Recommendations, Reports, Questions, Resolutions and Handbooks
      # (`data/{itu-r,report-itu-r,resolution-itu-r}-*.yaml`, crawled from the
      # `/pub` + `/rec` pages ITU still renders) and ITU-T Recommendations
      # (`data/itu-t-*.yaml`, harvested from the `searchRecs` index) — about
      # 21,800 records at the 2026-12 census, one `pubid:itu` index for both.
      #
      # A **wrapped** dataset with no `fetch(source)` to wrap:
      # `Relaton::Itu::DataFetcher` is driven through its **instance API** —
      # `index_files` (a top-up only), `fetch_publications`, then
      # `fetch_recommendations` on ONE instance, then `index.save` and
      # `report_errors` — which is why this adapter declares no `sources`: the
      # run is one bulk unit, and {#fetch} runs the whole sequence.
      #
      # Two modes, because a full crawl is ~3.5 h and a top-up ~0.6 h:
      #
      #   full (default)  wipe both sectors and re-derive every record — the
      #                   only run that prunes (a top-up only ever adds);
      #   top_up          deep-fetch only what the dataset lacks, so neither
      #                   half may be wiped, and the index rows of every record
      #                   it skips are re-derived from disk (`index_files`).
      #
      # What `crawler.rb` does today, kept exactly:
      #
      #   ENV["RELATON_ITU_MODE"] = ARGV[0]              # full | top_up, abort on anything else
      #   guard_report_seed ; guard_resolution_seed      # BEFORE the harvest
      #   rm index-v2.yaml ; on full, rm both sectors' files ; mkdir data
      #   fetcher = Relaton::Itu::DataFetcher.new("data", "yaml")
      #   fetcher.index_files(glob) × 2                 # top-up only
      #   fetcher.fetch_publications ; fetcher.fetch_recommendations
      #   fetcher.index.save ; fetcher.report_errors
      #   write_zip ; guard_itut_harvest ; guard_itur_harvest ; guard_enrichment ; stage
      #
      # The mode is the `MODE` positional ({#prepare} turns it into the
      # environment the flavor reads, and puts the previous value back in
      # {#after_crawl}); the seed guards are `prepare`'s, the three verdict
      # guards are {#validate_corpus}; the zip and the staging are the
      # pipeline's. See docs/adapters/itu.md.
      #
      class Itu < Adapter
        dataset "itu"
        mode :passthrough
        pubid_flavor :Itu
        item_class Relaton::Itu::Item
        display "ITU"
        source_url "https://www.itu.int/"
        default_prefix "ITU"
        index_name "index-v2"
        # There is no `index-v1`: the repository publishes the combined pubid
        # index only.
        derives_v1 false
        # The repository's producer never deletes per record: `prepare` wipes
        # both sectors' files on a full run ({#prepare}) and a top-up only adds.
        prune :none
        positional "MODE", desc: "full (wipe both sectors and re-derive every record, ~3.5 h) " \
                               "or top_up (deep-fetch only what the dataset lacks, ~0.6 h); " \
                               "default full"

        # The crawl modes the workflow spells — deliberately the same two
        # spellings `RELATON_ITU_MODE` takes, so there is one vocabulary.
        MODES = Relaton::Shareable.deep_freeze(%w[full top_up])

        # The environment the flavor's fetcher reads its mode from
        # (`DataFetcher.mode`), set from the positional in {#prepare}: the mode
        # has to reach relaton through the environment, and the shared workflow
        # has no env input — only arguments.
        MODE_ENV = "RELATON_ITU_MODE".freeze

        # The fetcher's output directory, relative to the repository root.
        DATA = "data".freeze

        # Both sectors live in one flat `data/`, split only by filename prefix.
        # A Report's docid leads with "Report " and a Resolution's with
        # "Resolution ", which is why the ITU-R glob needs three spellings: a
        # narrower one would miss those files twice over (the full-run wipe
        # would leave them stale, and a top-up's `index_files` would drop their
        # rows while `data/` still held them).
        DATA_R_GLOB = "data/{itu-r,report-itu-r,resolution-itu-r}-*.yaml".freeze
        DATA_T_GLOB = "data/itu-t-*.yaml".freeze

        # The same ITU-R files, as the plain globs `git ls-files` takes (git
        # pathspecs do not expand `{a,b}`).
        COMMITTED_R_GLOBS = Relaton::Shareable.deep_freeze(
          ["data/itu-r-*.yaml", "data/report-itu-r-*.yaml", "data/resolution-itu-r-*.yaml"],
        )

        # A harvest that kept less than this fraction of what is committed
        # collapsed (the crawler allows a >50% drop to be refused).
        COLLAPSE_RATIO = 0.5

        # The share of ITU-T records that must carry their enrichment: the ITU
        # publisher contributor is added unconditionally whenever enrichment
        # succeeds, so `contributor:` is the marker for a record that kept it.
        ENRICHMENT_RATIO = 0.9

        #
        # Apply the mode, refuse a top-up onto a dataset it would double, and —
        # on a full run — start from an empty index and an empty tree.
        #
        # The mode reaches the flavor through the environment, as the
        # repository's own crawler passes it; the wipe decision and the harvest
        # then read the same reader (`DataFetcher.mode`) and cannot disagree. An
        # explicit argument wins over an inherited environment value; no
        # argument leaves the environment untouched, so `RELATON_ITU_MODE=top_up
        # relaton-fetch itu` keeps working and the default stays defined in one
        # place (relaton's).
        #
        # Anything else aborts rather than being ignored: a typo would otherwise
        # silently run the ~3.5 h full crawl six days a week.
        #
        # @param ctx [Context]
        # @return [void]
        # @raise [Errors::ValidationError] the `MODE` positional is not a mode,
        #   or a top-up would run against a dataset it would double
        #
        def prepare(ctx)
          # The mode reader the wipe decision and the harvest share lives on the
          # flavor's fetcher (see {#fetch} for why it is required here and not
          # at load time).
          require "relaton/itu/data_fetcher"

          @mode_env = ENV[MODE_ENV]
          apply_mode(ctx)
          return if ctx.options.dry_run

          # The two seed guards run FIRST, before anything is touched: they are
          # preconditions on the dataset the harvest READS, not verdicts on
          # what it produced, and the states they reject take ~3.5 h to
          # discover any other way.
          guard_report_seed(ctx)
          guard_resolution_seed(ctx)
          # Each run rebuilds the index from scratch; a top-up keeps every file
          # (it decides what to fetch with File.exist?), a full run wipes both
          # sectors — which is the only thing that retires a withdrawn edition.
          FileUtils.rm_f(ctx.index_path)
          if full?
            FileUtils.rm_f(sector_paths(ctx, DATA_T_GLOB))
            FileUtils.rm_f(sector_paths(ctx, DATA_R_GLOB))
          end
          FileUtils.mkdir_p(File.join(ctx.output_dir, DATA))
        end

        #
        # Run the whole harvest through one fetcher instance.
        #
        # Both sectors are driven off ONE `DataFetcher`, which is what keeps
        # them consistent: every id goes through the same pubid guard into the
        # same index, and the unparseable ids are reported once, for the whole
        # run. The two harvests are called directly rather than through
        # `DataFetcher#fetch`, which is harvest + index.save + report_errors:
        # called twice it would save the index twice and report twice.
        #
        # A top-up skips what is already on disk *before* parsing it — so the
        # index rows of every record it skips are re-derived from the files
        # first (`index_files`, once per sector), or a quiet day publishes an
        # index holding only the day's new editions while ~21k files sit on disk.
        #
        # The fetcher writes relative to the working directory, as the
        # repository's own crawler runs from the repository root — so the whole
        # sequence runs from the output root, whatever directory the crawl was
        # started in.
        #
        # @param _record [Record] the one synthetic record of the bulk crawl —
        #   the unit is the whole harvest, so it names no source
        # @param ctx [Context]
        # @return [Object] whatever the fetcher's last step answers
        #
        def fetch(_record, ctx)
          # `relaton` lazy-loads a flavor's fetcher: its processor requires the
          # file inside `fetch_data`, so nothing has loaded it by the time a
          # crawl gets here — and `relaton-fetch list`, which reads every
          # adapter's declarations, must not load ten crawlers to do it.
          require "relaton/itu/data_fetcher"

          Dir.chdir(ctx.output_dir) do
            fetcher = Relaton::Itu::DataFetcher.new(DATA, Context::RECORD_FORMAT)
            unless full?
              fetcher.index_files(DATA_R_GLOB)
              fetcher.index_files(DATA_T_GLOB)
            end
            fetcher.fetch_publications
            fetcher.fetch_recommendations
            fetcher.index.save
            fetcher.report_errors
          end
        end

        #
        # Put the mode environment back.
        #
        # @param ctx [Context]
        # @return [void]
        #
        def after_crawl(ctx)
          ENV[MODE_ENV] = @mode_env if defined?(@mode_env)
        end

        #
        # The verdicts on what the harvest produced. Each aborts the run (a
        # non-zero exit fails the workflow's fetch step, which stages nothing
        # from a failed step) rather than publish a hole or a thin corpus as a
        # green run.
        #
        # The repository's three guards compare against what is committed, so a
        # crawl that reached ITU and came back with nothing on a fresh checkout
        # has nothing to compare against and would sail through. An empty corpus
        # is never publishable whatever the baseline (the ietf rule), so that
        # one case is refused here first — the one deliberate addition to the
        # repository's own guards.
        #
        # @param ctx [Context]
        # @return [void]
        # @raise [Errors::ValidationError] the harvest produced nothing, a
        #   harvest collapsed, or the ITU-T enrichment did not reach the records
        #
        def validate_corpus(ctx)
          if ctx.store.paths.empty?
            raise Errors::ValidationError.new(
              "the harvest produced no record; refusing to publish an empty corpus",
              field: :corpus,
            )
          end
          guard_itut_harvest(ctx)
          guard_itur_harvest(ctx)
          guard_enrichment(ctx)
        end

        #
        # The index key of a record, under the fetcher's own pubid guard: a
        # designation is indexed only if it parses **and** round-trips losslessly
        # through the index's own serialization — the acceptance test the index
        # loader applies, mirrored at write time (`DataFetcher#pubid`). Raising
        # here is how the pipeline's builder "skips and lists" it, so the
        # rebuilt index and the fetcher's own agree on every record.
        #
        # @param printed [String] a record's primary docidentifier
        # @return [Pubid::Itu::Identifier]
        # @raise [Errors::ValidationError] the designation does not round-trip
        #
        def parse_pubid(printed)
          pubid = super
          return pubid unless pubid

          hash = pubid.to_hash
          return pubid if self.class.pubid_class.from_hash(hash).to_hash == hash

          raise Errors::ValidationError.new("#{printed}: does not round-trip through #{self.class.pubid_class}",
                                            field: :pubid)
        end

        private

        #
        # The `MODE` positional into the environment, refused by name when it is
        # not one of the two spellings.
        #
        # @param ctx [Context]
        # @return [void]
        # @raise [Errors::ValidationError] the positional names no mode
        #
        def apply_mode(ctx)
          mode = ctx.positional("MODE")
          return if mode.nil? || mode.empty?

          unless MODES.include?(mode)
            raise Errors::ValidationError.new(
              "unknown ITU crawl mode `#{mode}`; expected one of #{MODES.join(', ')} " \
              "(a typo would otherwise run the #{MODES.first} crawl)",
              field: :mode,
            )
          end
          ENV[MODE_ENV] = mode
        end

        #
        # Whether this run re-derives the whole corpus — read from relaton's own
        # `RELATON_ITU_MODE` reader, so the wipe and the mode the harvest runs
        # in cannot disagree.
        #
        # @return [Boolean]
        #
        def full?
          Relaton::Itu::DataFetcher.mode == :full
        end

        #
        # Refuse a top-up onto a pre-relaton#110 dataset: `itu-r-*` populated
        # with `report-itu-r-*` empty is its signature — Reports are still filed
        # under their old names, a top-up decides what to fetch with File.exist?
        # on the NEW name, and would write every Report again beside its
        # old-named copy. Nothing but a full run retires the old names.
        #
        # @param ctx [Context]
        # @return [void]
        # @raise [Errors::ValidationError] the dataset is a pre-#110 one
        #
        def guard_report_seed(ctx)
          return if full?
          return if sector_paths(ctx, "data/itu-r-*.yaml").empty?
          return unless sector_paths(ctx, "data/report-itu-r-*.yaml").empty?

          raise Errors::ValidationError.new(
            "top-up refused: #{sector_paths(ctx, 'data/itu-r-*.yaml').size} data/itu-r-* files " \
            "and no data/report-itu-r-* — a pre-relaton#110 dataset, where Reports are " \
            "still filed under their old names. A top-up would re-fetch every Report " \
            "under its new `Report …` name and write it beside the old-named copy, " \
            "doubling the sector. Seed the dataset with one full crawl; only a full " \
            "run retires the old names.",
            field: :corpus,
          )
        end

        #
        # The twin of {#guard_report_seed}, for Resolutions (pre-relaton#402,
        # when they were filed as series R of the Recommendations).
        #
        # @param ctx [Context]
        # @return [void]
        # @raise [Errors::ValidationError] the dataset is a pre-#402 one
        #
        def guard_resolution_seed(ctx)
          return if full?
          return if sector_paths(ctx, "data/itu-r-r-*.yaml").empty?
          return unless sector_paths(ctx, "data/resolution-itu-r-*.yaml").empty?

          raise Errors::ValidationError.new(
            "top-up refused: #{sector_paths(ctx, 'data/itu-r-r-*.yaml').size} data/itu-r-r-* " \
            "files and no data/resolution-itu-r-* — a pre-relaton#402 dataset, where " \
            "Resolutions are still filed under their old names. A top-up would re-fetch " \
            "every Resolution under its new `Resolution ITU-R …` name beside the " \
            "old-named copy. Seed the dataset with one full crawl; only a full run " \
            "retires the old names.",
            field: :corpus,
          )
        end

        #
        # Refuse to republish a truncated corpus: the `searchRecs` producer
        # answers `json["Data"] || []`, so an API drift that still yields HTTP
        # 200 with no populated "Data" key harvests **zero** rows and does not
        # raise — an index save would persist ITU-R-only rows and the commit
        # would stage the deletion of every published ITU-T file. Inert in
        # top-up mode, where nothing is wiped and the count only rises.
        #
        # @param ctx [Context]
        # @return [void]
        # @raise [Errors::ValidationError] the ITU-T harvest collapsed
        #
        def guard_itut_harvest(ctx)
          had = committed_paths(ctx, DATA_T_GLOB).size
          now = sector_paths(ctx, DATA_T_GLOB).size
          return if had.zero? # nothing published to protect yet
          return if now >= had * COLLAPSE_RATIO

          raise Errors::ValidationError.new(
            "ITU-T harvest collapsed: #{now} data/itu-t-* files vs #{had} committed. " \
            "Refusing to republish a truncated index (likely an empty searchRecs " \
            "response). Investigate before re-running.",
            field: :corpus,
          )
        end

        #
        # The ITU-R half, **per family**: ITU throttles by path root (503 on
        # `/rec`, a 302 to notfound.aspx on `/pub`), and the harvester rescues
        # per series and per family and only logs — so a WAF block yields a
        # partial corpus on an otherwise green run, which a healthy
        # Recommendation count would mask if the families were counted together.
        #
        # @param ctx [Context]
        # @return [void]
        # @raise [Errors::ValidationError] an ITU-R family collapsed
        #
        def guard_itur_harvest(ctx)
          now = classify_r(sector_paths(ctx, DATA_R_GLOB))
          had = classify_r(COMMITTED_R_GLOBS.flat_map { |glob| committed_paths(ctx, glob) })

          had.each do |family, before|
            after = now[family].to_i
            next if before.zero? # nothing published to protect yet
            next if after >= before * COLLAPSE_RATIO

            raise Errors::ValidationError.new(
              "ITU-R harvest collapsed: #{after} #{family} files vs #{before} committed. " \
              "Likely a WAF block (503 on /rec, a 302 to notfound.aspx on /pub), or a " \
              "family whose series was skipped after exhausting its retries — grep the " \
              "log for 'skipped:'. Investigate before re-running.",
              field: :corpus,
            )
          end
        end

        #
        # Refuse a metadata-thin corpus: ITU-T enrichment (abstract, ISO co-id,
        # status, edition, contributors, relations) is best-effort and rescues
        # any failure, so a WAF block part-way through degrades records silently
        # while the file count stays whole. The ITU publisher contributor is
        # added whenever enrichment succeeds, so `contributor:` is the marker.
        #
        # Weak in top-up mode by design: it counts across all `data/itu-t-*`,
        # which on a top-up are overwhelmingly untouched files from the last
        # full run.
        #
        # @param ctx [Context]
        # @return [void]
        # @raise [Errors::ValidationError] too few records carry enrichment
        #
        def guard_enrichment(ctx)
          files = sector_paths(ctx, DATA_T_GLOB)
          return if files.empty?

          enriched = files.count { |f| File.foreach(f).any? { |line| line.start_with?("contributor:") } }
          return if enriched >= files.size * ENRICHMENT_RATIO

          raise Errors::ValidationError.new(
            "ITU-T enrichment collapsed: only #{enriched}/#{files.size} records carry " \
            "contributors. Likely www.itu.int throttling — investigate before republishing.",
            field: :corpus,
          )
        end

        # Which ITU-R family a data file belongs to, by filename: the only cheap
        # discriminator (before relaton#402 a Resolution serialized as
        # `pubid:itu:recommendation` with `series: R`, so `_type` did not
        # separate the families). Both Resolution spellings are one family, or
        # the rename would read as a collapse and abort the run that repairs it.
        # Handbooks land in `:question`, harmlessly.
        #
        # @param files [Array<String>]
        # @return [Hash{Symbol => Integer}]
        def classify_r(files)
          files.each_with_object(Hash.new(0)) do |file, families|
            base = File.basename(file)
            family = case base
                     when /\Areport-itu-r-/ then :report
                     when /\Aresolution-itu-r-/ then :resolution
                     when /\Aitu-r-r-/ then :resolution # pre-#402 name: series "R"
                     when /\Aitu-r-\d/ then :question # + the preserved handbooks
                     else :recommendation
                     end
            families[family] += 1
          end
        end

        # Files matching `glob` that are tracked at HEAD — what is committed,
        # which the collapse guards compare against. Empty outside a git work
        # tree (a local run, a spec), where there is nothing published to
        # protect yet. Single-quoted by git itself, not the shell.
        #
        # @param ctx [Context]
        # @param glob [String] a plain `*` glob, never a brace one
        # @return [Array<String>]
        def committed_paths(ctx, glob)
          out, status = Open3.capture2("git", "ls-files", "--", glob, chdir: ctx.output_dir)
          return out.lines.map(&:chomp) if status.success?

          []
        end

        # @param ctx [Context]
        # @param glob [String] a glob relative to the repository root
        # @return [Array<String>] the files it matches, sorted
        def sector_paths(ctx, glob)
          Dir[File.join(ctx.output_dir, glob)].sort
        end
      end
    end
  end
end

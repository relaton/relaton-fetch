# frozen_string_literal: true

require "fileutils"

module Relaton
  module Fetch
    module Adapters
      #
      # EU — the European Union's regulations, directives and decisions, as
      # `relaton-data-eu` publishes them: every act from the Publications
      # Office's CELLAR SPARQL endpoint (CELEX sector 3; about 185,000 records at
      # the 2026-12 census).
      #
      # A **wrapped** dataset with **one source per run, chosen by the mode**:
      # `eu-cellar` is the full crawl — every year from 1952, about 1.5 to 4
      # hours — and it is the only run that prunes (an act CELLAR dropped loses
      # its file, behind the fetcher's own 90% guard); `eu-cellar-updates` is the
      # daily run — only the works CELLAR changed since the last one — and it
      # **refuses** `prune: true`, because it writes only the changed acts.
      #
      # What `crawler.rb` does today, kept exactly:
      #
      #   mode = ARGV.first                              # "full" | "updates" | auto
      #   mode = :full if mode.nil? && (!File.exist?("cellar-since.txt") || Time.now.utc.day == 1)
      #   FileUtils.rm Dir.glob("index-v*.{yaml,zip}") if mode == :full
      #   mode == :full ? fetch("eu-cellar", prune: true) : fetch("eu-cellar-updates")
      #   system "git", "add", "--", "cellar-since.txt"
      #
      # The argument is the `MODE` positional; the auto rule is {#full_run?};
      # the index wipe is {#prepare}'s — narrowed to the index the dataset
      # publishes, since the pipeline never deletes a committed `index-v1`; the
      # prune that reaches the fetcher is decided in {#fetch} (and an updates run
      # is never a complete crawl, {#complete?}); and the cursor file is
      # `commit_paths`. The `data-eu` workflow template's `full` checkbox becomes
      # a plain `args: full`, which the auto rule makes redundant on a schedule.
      # See docs/adapters/eu.md.
      #
      class Eu < Adapter
        dataset "eu"
        mode :passthrough
        # The full crawl. The updates source (`eu-cellar-updates`) is the same
        # dataset read the other way: {#source_for} names it for an updates run.
        sources "eu-cellar"
        pubid_flavor :Eu
        # EU items are plain `Relaton::Bib::ItemData`: the flavor has no Item of
        # its own, and its processor reads a record through `Relaton::Bib::Item`.
        item_class Relaton::Bib::Item
        display "EU"
        source_url "https://publications.europa.eu/webapi/rdf/sparql"
        default_prefix "EU"
        index_name "index-v2"
        # There is no `index-v1`: the repository postdates the pubid migration.
        derives_v1 false
        # Only a full run prunes, and the flavor's fetcher does it (`prune: true`
        # reaches it, behind its own ratio guard). An updates run is handed
        # `prune: false` whatever the flag says — see {#fetch}.
        prune :guard
        positional "MODE", desc: "full (every act, with prune), updates (only the " \
                                 "works CELLAR changed), or nothing: full on the first " \
                                 "day of the month (UTC) or with no cellar-since.txt, " \
                                 "else updates"
        # The start time of the last finished run, which the next update run reads
        # from seven days before: the shared workflow stages `data/` and
        # `index*.yaml` and nothing else, so `crawler.rb` ran `git add` itself.
        commit_paths "cellar-since.txt"

        # The two modes the workflow spells, and what each names.
        FULL = "full".freeze
        UPDATES = "updates".freeze
        MODES = Relaton::Shareable.deep_freeze([FULL, UPDATES])

        # The updates source (the full one is the declared `sources` entry).
        UPDATES_SOURCE = "eu-cellar-updates".freeze

        # The cursor the fetcher writes at the root of the output repository
        # (`Relaton::Eu::DataFetcher::SINCE_FILE`, relative to the working
        # directory), and what makes an argument-less run a full one: a new
        # repository has none, and the first day of a month (UTC) re-derives the
        # whole corpus — so the daily cron gives a monthly full crawl with daily
        # updates between, and needs no per-repo workflow template.
        SINCE_FILE = "cellar-since.txt".freeze
        FULL_CRAWL_DAY = 1

        # The docidentifier type the flavor's parser files an act's ELI under
        # (`Relaton::Eu::Parser#docidentifier`): the one place a record states the
        # ELI type subtype its printed designation leaves out.
        ELI_DOCID_TYPE = "ELI".freeze

        #
        # Start a full run from no index; an updates run keeps the index it adds
        # to.
        #
        # Only the index this dataset publishes, in the two forms the pipeline
        # rewrites. `crawler.rb` removed `index-v*.{yaml,zip}` — narrower than
        # `index*`, which also matches a Ruby source named `index*.rb` next to
        # the crawler (relaton-data-bipm hit that bug) — and this is narrower
        # still: the pipeline never deletes a committed `index-v1`, whatever a
        # repository's glob would have matched (this one commits none).
        #
        # @param ctx [Context]
        # @return [void]
        # @raise [Errors::ValidationError] the `MODE` positional names no mode
        #
        def prepare(ctx)
          @full = full_run?(ctx)
          return if ctx.options.dry_run || !@full

          FileUtils.rm_f(Dir[File.join(ctx.output_dir, "#{ctx.index_name}.{yaml,zip}")])
        end

        #
        # Fetch this run's source.
        #
        # A full run is handed `prune: true` (the flag's own value): the fetcher
        # deletes the files it did not write, but only when it wrote at least 90%
        # of the existing corpus, and a page that keeps failing raises before the
        # index and the cursor are written — so a failed crawl leaves `data/` as
        # it was. An updates run is handed `prune: false` whatever `--prune`
        # says: it writes only the changed acts, and the fetcher raises
        # `ArgumentError` on `prune: true` because pruning would delete every
        # other act.
        #
        # The fetcher writes `index-v2.yaml` and `cellar-since.txt` relative to
        # the working directory, as the repository's own crawler runs from the
        # repository root — so the call is made from the output root, whatever
        # directory the crawl was started in.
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
          require "relaton/eu/data_fetcher"

          Dir.chdir(ctx.output_dir) do
            Relaton::Eu::DataFetcher.fetch(source_for(record, ctx),
                                           **ctx.fetch_opts.merge(prune: ctx.options.prune && full_run?(ctx)))
          end
        end

        #
        # The source of this run: the full crawl, or the works CELLAR changed
        # since the last one.
        #
        # @param record [Record] the synthetic record of the one declared source
        # @param ctx [Context]
        # @return [String] the source name
        #
        def source_for(record, ctx)
          full_run?(ctx) ? record.raw["source"] : UPDATES_SOURCE
        end

        #
        # The index key of an act: its printed designation, with the ELI type
        # subtype the designation does not print.
        #
        # CELLAR gives sector-3 works an ELI whose type segment carries a
        # subtype — `reg_impl`, `reg_del`, `reg_financ`, `dir_impl`, `dec_del` —
        # and `Pubid::Eu` reads it off the ELI (`subtype`, pubid >= 2.0.46). The
        # flavor's own parser keys the record on **that** parse, so the published
        # row carries the subtype; but the subtype is not identity (an
        # implementing act is numbered with its type, and the Official Journal
        # cites it as "Commission Implementing Regulation (EU) 2016/1356"), so it
        # never reaches the printed designation and `==` ignores it. A rebuild
        # from the printed designations alone therefore files every one of those
        # acts under a subtype-less row — 19,393 of 184,775 rows lost their
        # `subtype` at the first `relaton-fetch` crawl (relaton-data-eu
        # `3c2ab595`), every other key byte-identical.
        #
        # The record still states it: `Relaton::Eu::Parser` writes the ELI it
        # parsed into a `type: ELI` docidentifier beside the printed one. So the
        # subtype is read back off that, with pubid — the same reader that wrote
        # it — and copied onto the printed parse, which is otherwise the key the
        # fetcher wrote (the print order, `number_first`, is the title's and
        # stays the printed parse's own).
        #
        # @param pubid [Pubid::Eu::Identifier] the printed designation, parsed
        # @param item [Object] the stored record
        # @return [Pubid::Eu::Identifier] the index key of the record
        #
        def index_pubid(pubid, item)
          subtype = eli_subtype(item)
          pubid.subtype = subtype if subtype
          pubid
        end

        #
        # An updates run is not a complete crawl: it saw the works CELLAR
        # changed, not the catalogue. Nothing in the pipeline may delete on its
        # account.
        #
        # @param ctx [Context]
        # @return [Boolean]
        #
        def complete?(ctx)
          super && full_run?(ctx)
        end

        private

        # The ELI type subtype the record states, or nil: an act with no `ELI`
        # docidentifier, and an ELI pubid cannot read (a subtype it does not
        # know, which the crawl reports as an error of its own), both index as
        # the printed designation alone.
        #
        # @param item [Object] the stored record
        # @return [String, nil] "impl", "del" or "financ"
        #
        def eli_subtype(item)
          eli = item.docidentifier.find { |docid| docid.type.to_s == ELI_DOCID_TYPE }
          return unless eli

          self.class.pubid_class.parse(eli.content.to_s).subtype
        rescue Pubid::Errors::Error, ArgumentError
          nil
        end

        #
        # Whether this run is the full crawl: the `MODE` positional says, or —
        # with no argument, which is what the daily cron passes — the dataset
        # does: a full crawl when `cellar-since.txt` is missing (a new
        # repository) or on the first day of the month (UTC), an update run on
        # every other day.
        #
        # Decided once per run ({#prepare} remembers it), because the fetch
        # itself writes the cursor the rule reads.
        #
        # @param ctx [Context]
        # @return [Boolean]
        # @raise [Errors::ValidationError] the `MODE` positional names no mode
        #
        def full_run?(ctx)
          return @full unless @full.nil?

          mode = ctx.positional("MODE")
          mode = nil if mode.to_s.empty?
          unless mode.nil? || MODES.include?(mode)
            raise Errors::ValidationError.new(
              "unknown EU crawl mode `#{mode}`; expected one of #{MODES.join(', ')}",
              field: :mode,
            )
          end

          @full = if mode == FULL then true
                  elsif mode == UPDATES then false
                  else !File.exist?(File.join(ctx.output_dir, SINCE_FILE)) ||
                       Time.now.utc.day == FULL_CRAWL_DAY
                  end
        end
      end
    end
  end
end

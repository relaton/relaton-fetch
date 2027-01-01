# frozen_string_literal: true

require "date"
require "digest"
require "json"
require "yaml"
require "relaton/shareable"

module Relaton
  module Fetch
    #
    # The abstract base class every dataset's adapter inherits.
    #
    # An adapter declares *what* its dataset is and implements *how* to read
    # its standards body; the pipeline — pacing, workers, the store, pruning,
    # tombstones, the index, telemetry — is here, once, and is never edited for
    # a flavor (that is the Open/Closed rule this gem is built around: adding a
    # dataset is one file plus one `autoload` line).
    #
    #   module Relaton
    #     module Fetch
    #       module Adapters
    #         class Cen < Adapter
    #           dataset "cen"
    #           pubid_flavor :CenCenelec
    #           display "CEN"
    #           source_url "https://standards.cencenelec.eu"
    #           extra_options({ "committee" => "restrict to one TC_CODE_LIST value" })
    #
    #           def enumerate(ctx)   # -> Enumerable of Record
    #             Search::Client.new(ctx.http).each_row
    #           end
    #
    #           def fetch(record, ctx)  # -> Document
    #             page = ctx.http.get(record.url)
    #             Document.new(item: Scraper.parse_page(page.body), ...)
    #           end
    #         end
    #       end
    #     end
    #   end
    #
    # == The three modes
    #
    # A dataset is crawled one of three ways, because that is how the fleet
    # actually splits (docs/architecture.md, "Modes"):
    #
    #   :enumerable (default)  record at a time: `enumerate` yields catalogue
    #                          rows, `fetch` builds one document, the pipeline
    #                          validates and stores it (CEN, BSI, GB, WMO, …).
    #   :passthrough           bulk: `sources "a", "b"` declares the dataset's
    #                          sources, `enumerate` yields one synthetic Record
    #                          per source, and `fetch` calls the flavor's
    #                          `DataFetcher.fetch(source, **ctx.fetch_opts)`.
    #                          The fetcher writes `data/` itself, so the
    #                          pipeline counts what landed from the filesystem
    #                          and never assumes a per-record write. ~20 flavors
    #                          expose nothing finer than `fetch(source)`, so
    #                          this is the mode that makes WRAP possible.
    #                          A dataset whose flavor fetcher is driven through
    #                          its **instance API** instead (itu: one fetcher
    #                          instance, several harvest methods, then
    #                          `index.save`) declares **no** sources: the run is
    #                          then one bulk unit, and `fetch` runs the whole
    #                          sequence.
    #   :index_only            no crawl at all: `enumerate` yields nothing by
    #                          design and the run is an index build (IHO, EASC,
    #                          GOST, IALA, OIML, Adobe — the crawl is a separate
    #                          tool, the index is what this gem owns).
    #
    # `crawl false` goes one step further than :index_only: even `prepare` and
    # `after_crawl` do not run (relaton-data-bsh, ten hand-curated records).
    #
    # == The template method
    #
    # {#run} is the pipeline and **subclasses never override it**. A subclass
    # overrides the steps it needs; every step has a default that is correct
    # for a dataset whose records are already complete when enumerated.
    #
    #   prepare(ctx)           open sessions, clone an input repo, read a cache
    #   enumerate(ctx)         -> Enumerable<Record>
    #   fetch(record, ctx)     -> Document (enumerable) or anything (passthrough)
    #   validate(doc, ctx)     default: the item round-trips through its own
    #                          flavor model, is the document its row named, and
    #                          its primary docidentifier parses
    #   validate_corpus(ctx)   passthrough's whole-corpus check (abort on an
    #                          empty or shrunken corpus)
    #   validate_index(ctx)    the built index against the corpus (abort on an
    #                          index that does not cover it)
    #   complete?(ctx)        whether the enumeration saw the whole catalogue —
    #                          the precondition for pruning
    #   written_paths(ctx)    the records this run wrote, for `prune_unwritten`
    #                          (default: whatever is newer than the run)
    #   file_name_for(doc)     default: a stable slug of the printed id
    #   before_write(doc,ctx)  last look at a document before it is stored
    #   after_crawl(ctx)       close sessions, merge a static tree, stage a file
    #   index_paths(ctx)       the records the index is built over: data/, plus a
    #                          curated static tree where the dataset keeps one
    #   index_pubid(pubid,item) the index key of a record, from its parsed
    #                          printed id (default: that id, unchanged)
    #   index_aliases(item)    -> the extra keys a record is indexed under
    #                          (default: none)
    #   derive_v1_rows(ctx)    -> [[printed id, file]] for the legacy index
    #
    # == The promises
    #
    # * **One bad record never stops a crawl.** A step that raises for one
    #   record has that record counted and listed, and the crawl continues.
    # * **Nothing is written outside the output directory** (see {Store}).
    # * **A partial crawl deletes nothing.** Pruning runs only after a complete
    #   enumeration, and the `:guard` policy refuses to delete more than 10% of
    #   the existing corpus without `--force`.
    # * **Secrets stay secret.** A `positional …, secret: true` value is
    #   replaced by `***` in every log line, annotation and report the context
    #   writes ({Context#mask}).
    #
    class Adapter
      # A record the adapter chose not to store: the catalogue listed it, and
      # `fetch` answered `nil` because it is not a document (evs: a newsletter
      # issue or a committee registration that the shop lists beside its
      # publications). Counted as skipped — never as a failure, because nothing
      # went wrong — and never written.
      Skipped = Struct.new(:record, keyword_init: true)

      # A record the pipeline could not turn into a stored document: which
      # record, what raised, and during which step. Counted and listed, never
      # raised.
      Failure = Struct.new(:record, :error, :phase, keyword_init: true) do
        # @param ctx [Context, nil] masks a declared secret out of the message
        # @return [Hash] the entry the run report carries
        def entry(ctx = nil)
          {
            "id" => record&.printed_id.to_s,
            "url" => record&.url.to_s,
            "phase" => phase.to_s,
            "error" => error.class.name.split("::").last,
            "message" => ctx ? ctx.mask(error.message.to_s) : error.message.to_s,
          }
        end
      end

      # The crawl modes, in the order the docs explain them.
      MODES = %i[enumerable passthrough index_only].freeze

      # The prune policies an adapter may declare.
      #
      #   :guard   (default) delete what a complete crawl did not see, but
      #            refuse to delete more than PRUNE_GUARD_RATIO of the existing
      #            corpus without --force
      #   :always  delete what the crawl did not see, no guard rail
      #   :none    never delete: a dataset whose enumeration is known to be
      #            partial (a catalogue that only lists what is for sale)
      PRUNE_POLICIES = %i[guard always none].freeze

      # The fraction of the existing corpus the :guard policy will delete
      # without asking. A crawl that saw less than 90% of what is on disk
      # probably failed to enumerate, and deleting the rest would throw away
      # the corpus.
      PRUNE_GUARD_RATIO = 0.1

      # The longest record base name, in bytes. NAME_MAX is 255 on ext4/APFS
      # and the store appends ".yaml" plus the ".<pid>.tmp" of the atomic
      # write, and a collision suffix "-<digest8>" adds nine more. A catalogue
      # handle can be a whole product title (relaton-fetch#45: a BSI handle
      # over 255 bytes raised Errno::ENAMETOOLONG from Store#write and
      # crashed the crawl); a longer name is cut and suffixed with a digest
      # of the full name, which keeps it stable and unique.
      MAX_FILE_NAME_BYTES = 180

      # The declarations an adapter may make, in the order the CLI and the docs
      # show them.
      DECLARATIONS = %i[dataset mode crawl pubid_flavor pubid_class item_class
                        display source_url default_prefix index_name derives_v1
                        prune prune_unwritten tombstones spec_only delay sources
                        positionals commit_paths extra_options].freeze

      # What an adapter gets when it declares nothing.
      DEFAULT_SETTINGS = {
        mode: :enumerable,
        crawl: true,
        derives_v1: false,
        prune: :guard,
        prune_unwritten: false,
        skip_unchanged_index: false,
        tombstones: true,
        spec_only: false,
        repo_slugs: [].freeze,
        sources: [].freeze,
        positionals: [].freeze,
        commit_paths: [].freeze,
        extra_options: {}.freeze,
      }.freeze

      class << self
        # This adapter's declarations, frozen and shareable. The memo is a
        # class instance variable the DSL writes while the main Ractor loads
        # the adapter's file; a worker can read it only when the value it
        # holds is shareable, which is why every declaration goes through
        # {Relaton::Shareable.deep_freeze} and not plain `freeze` — a
        # `dataset "cen"` puts a mutable String in the hash otherwise, and
        # the first worker to ask an adapter what it declares raises
        # `Ractor::IsolationError` (relaton/relaton#902).
        #
        # @return [Hash] this adapter's declarations, frozen
        def settings
          @settings || DEFAULT_SETTINGS
        end

        # `dataset "cen"` — the `relaton-data-<slug>` this adapter populates.
        # @return [String, nil] the slug when no argument is given
        def dataset(slug = nil)
          declare(:dataset, slug) { slug&.to_s }
        end

        # `repo_slug "rawdata-bipm-metrologia"` — a repository this adapter
        # populates whose name is **not** `relaton-data-<dataset>`.
        #
        # The shared crawler workflow derives its dataset from the repository
        # name (`${GITHUB_REPOSITORY#*/}`), which for a repository named any
        # other way is the whole name — and a run that names it names a dataset
        # that does not exist. Declaring the repository's own slug makes that
        # word resolve to this adapter.
        #
        # A declared slug must be a dataset-shaped slug (`/\A[a-z0-9-]+\z/`) and
        # must not be another adapter's dataset or repo slug ({Registry.validate!}).
        #
        # @param slugs [Array<String>] the repository slugs, beside the dataset's
        # @return [Array<String>] every repo slug declared
        def repo_slug(*slugs)
          declared = declare(:repo_slugs, slugs) do |value|
            (settings[:repo_slugs] + value.map(&:to_s).map(&:freeze)).freeze
          end
          declared || settings[:repo_slugs]
        end

        # `mode :passthrough` — see {MODES}.
        # @return [Symbol]
        def mode(value = nil)
          declared = declare(:mode, value) { value&.to_sym }
          declared.nil? ? :enumerable : declared
        end

        # `crawl false` — this dataset has no crawl at all: neither `prepare`
        # nor `enumerate` nor `after_crawl` runs, only the index build.
        # @return [Boolean]
        def crawl(flag = nil)
          declared = declare(:crawl, flag) { !!flag }
          declared.nil? ? true : declared
        end

        # `pubid_flavor :CenCenelec` — the Pubid flavor whose Identifier parses
        # this dataset's printed designations into the structured id an
        # index-v2 row carries. Optional: a dataset with no identifiers to
        # parse (a raw-data extractor) declares none, and then no index is
        # built and no id is parsed.
        # @return [Symbol, nil]
        def pubid_flavor(flavor = nil)
          declare(:pubid_flavor, flavor) { flavor&.to_sym }
        end

        # `item_class Relaton::Cen::Item` — the flavor model a record
        # round-trips through. Defaults to `Relaton::<Camelized dataset>`
        # (cen -> Relaton::Cen); declare it when the dataset slug is not its
        # flavor name (itu-r -> Relaton::Itu).
        # @return [Class, nil]
        def item_class(klass = nil)
          declare(:item_class, klass) { klass }
        end

        # `display "CEN"` — the human name the CLI's `list` shows.
        # @return [String, nil]
        def display(name = nil)
          declare(:display, name) { name&.to_s }
        end

        # `source_url "..."` — the upstream this adapter reads.
        # @return [String, nil]
        def source_url(url = nil)
          declare(:source_url, url) { url&.to_s }
        end

        # `default_prefix "CEN"` — the docidentifier type a record's primary
        # docidentifier carries when the flavor does not say otherwise.
        # @return [String, nil]
        def default_prefix(prefix = nil)
          declare(:default_prefix, prefix) { prefix&.to_s }
        end

        # `index_name "index-v2"` — the base name (no extension) of the index
        # this dataset publishes. Optional: nil means the dataset publishes no
        # `Relaton::Index` index of its own.
        # @return [String, nil]
        def index_name(name = nil)
          declare(:index_name, name) { name&.to_s }
        end

        # `derives_v1 false` — whether the run also builds the legacy
        # string-id index (`index-v1`) beside the structured one.
        #
        # Leave it **false** on a dataset whose `index-v1.yaml` is committed
        # and frozen (cie, itu-r, nist, ids): the builder never deletes a
        # committed v1, and re-deriving one from data/ would republish a file
        # the released consumers pin.
        # @return [Boolean]
        def derives_v1(flag = nil)
          value = declare(:derives_v1, flag) { !!flag }
          value.nil? ? false : value
        end

        # `prune :guard` — see PRUNE_POLICIES.
        # @return [Symbol]
        def prune(policy = nil)
          value = declare(:prune, policy) { policy&.to_sym }
          value.nil? ? :guard : value
        end

        # Whether this adapter's policy allows pruning at all.
        # @return [Boolean]
        def prune?
          prune != :none
        end

        # `prune_unwritten true` — passthrough's prune: delete the data files
        # this run did not write (a multi-source dataset whose sources were
        # pruned individually, and whose leftovers are stale).
        # @return [Boolean]
        def prune_unwritten(flag = nil)
          value = declare(:prune_unwritten, flag) { !!flag }
          value.nil? ? false : value
        end

        # `tombstones true` — whether documents that disappeared get a
        # `tombstones.yaml` entry.
        # @return [Boolean]
        def tombstones(flag = nil)
          value = declare(:tombstones, flag) { !!flag }
          value.nil? ? true : value
        end

        # `spec_only true` — an adapter that exists for the pipeline's own
        # specs: the CLI's `list` hides it unless `--all` is given.
        # @return [Boolean]
        def spec_only(flag = nil)
          value = declare(:spec_only, flag) { !!flag }
          value.nil? ? false : value
        end

        # `delay 1.2` — the crawl's default `--delay`, for a host that throttles
        # the pipeline's own rate.
        # @param seconds [Numeric, nil]
        # @return [Float, nil] nil when the pipeline's default applies
        def delay(seconds = nil)
          declare(:delay, seconds) { |value| Float(value) }
        end

        # `skip_unchanged_index true` — a crawl that changed nothing may leave
        # the committed index as it is.
        #
        # For a dataset whose flavor fetcher **short-circuits an unchanged
        # source** (iso: the feed's `Last-Modified`, so a scheduled run writes
        # nothing at all) and whose index rebuild costs minutes over a corpus the
        # crawl did not touch. The pipeline skips the build only where it can
        # prove the committed index still covers the corpus — see
        # {Adapter#build_index}. `--force` rebuilds whatever the crawl did, and
        # `relaton-fetch index <DATASET>` always rebuilds.
        #
        # @return [Boolean]
        def skip_unchanged_index(flag = nil)
          value = declare(:skip_unchanged_index, flag) { !!flag }
          value.nil? ? false : value
        end

        #
        # `sources "standards", "projects"` — the dataset's sources, in the
        # order they are crawled. A passthrough adapter's `enumerate` yields one
        # synthetic {Record} per source and its `fetch` hands that source to the
        # flavor's `DataFetcher.fetch`.
        #
        # An entry may be a Hash to give one source its own output subdirectory
        # (iec writes one fetcher's output under `data/projects`):
        #
        #   sources "publications", { "projects" => "data/projects" }
        #
        # **No sources at all** is the instance-API shape: the flavor fetcher is
        # driven through several methods on one instance rather than one
        # `fetch(source)` (itu's `index_files`, `fetch_publications` and
        # `fetch_recommendations`, then `index.save`), so `enumerate` yields ONE
        # synthetic record — named after the dataset — and `fetch` runs the whole
        # sequence for it. What the sequence wrote is counted the same way, from
        # the `data/` snapshot around it.
        #
        # @return [Array<String, Hash>] frozen
        #
        def sources(*list)
          declare(:sources, list.empty? ? nil : list) do |value|
            value.flatten.compact.map(&:freeze).freeze
          end || self.settings[:sources]
        end

        #
        # `positional "TOKEN", secret: true` — a positional argument the crawl
        # takes (ordered), reached through `ctx.positional("TOKEN")`.
        #
        # Four datasets read positional argv today — ieee and bipm take a PAT,
        # iso an optional source name then a token, iec a mode then *two*
        # space-separated secrets — and the shared workflow passes
        # `secrets.args` as one raw string, so the order and the masking have to
        # be declared rather than re-implemented per adapter.
        #
        #   positional "MODE", desc: "top_up|full"
        #   positional "PROJECTS_KEY", secret: true
        #   positional "PROJECTS_SECRET", secret: true
        #
        # `match:` declares the **shape** of the value, and does two jobs the
        # data repositories' crawlers did by hand:
        #
        # * an **optional** positional is passed over by a word that does not
        #   match it, and the word goes to the next declared argument instead —
        #   iso's scheduled run passes the token alone, which must not be read
        #   as its optional source name (`ARGV.find { iso-open-data* }`);
        # * a word that claims to be a shaped argument and does not match is
        #   **not** one: it is never mapped, so a `required:` argument stays
        #   missing and the crawl refuses to start — ieee's PAT check
        #   (`abort unless token.match?(TOKEN)`), as a declaration.
        #
        # `flag:` declares that the word is a dataset's **legacy spelling of one
        # of the uniform flags**: its hand-owned workflow passes the word as an
        # argument (`args: force`), the word is what its `crawler.rb` read off
        # `ARGV`, and the flag is what it always meant. The CLI maps it, so
        # `ctx.options.force` is set and nothing downstream — the pipeline, the
        # report, the adapter — has to know the word.
        #
        #   positional "force", desc: "the legacy name of --force", flag: :force
        #
        # @param name [String] the argument's name, as `ctx.positional` takes it
        # @param desc [String, nil] what it is, for `--help`
        # @param secret [Boolean] masked in every log line and report
        # @param required [Boolean] the crawl refuses to start without it
        # @param match [Regexp, String, nil] the shape of the value
        # @param flag [Symbol, nil] the uniform flag the word stands for
        # @return [Array<Hash>] the declared positionals, frozen
        #
        def positional(name, desc: nil, secret: false, required: false, match: nil,
                       flag: nil)
          pattern = match && (match.is_a?(Regexp) ? match : Regexp.new(match.to_s))
          entry = { name: name.to_s.freeze, desc: desc.to_s.freeze,
                    secret: !!secret, required: !!required, match: pattern,
                    flag: flag&.to_sym }.freeze
          declare(:positionals, entry) do |value|
            (settings[:positionals] + [value]).freeze
          end
          settings[:positionals]
        end

        #
        # `commit_paths "last_modified.txt", "cellar-since.txt"` — files the
        # crawl writes that the shared crawler workflow must stage besides
        # `data/`, the index and the run's own artifacts. The gem adds them to
        # `.relaton-fetch-stage.txt`, which the workflow can `xargs git add`.
        #
        # @return [Array<String>] frozen
        #
        def commit_paths(*list)
          declare(:commit_paths, list.empty? ? nil : list.flatten) do |value|
            (settings[:commit_paths] + value.map(&:freeze)).freeze
          end || settings[:commit_paths]
        end

        # `extra_options({ "committee" => "..." })` — the adapter's own CLI
        # flags: a name to a description (or to `{ type:, desc:, default: }`).
        # Their values reach the adapter as `ctx.options.extra`.
        # @return [Hash]
        def extra_options(hash = nil)
          declare(:extra_options, hash) { hash&.freeze }
        end

        #
        # `pubid_class ::Pubid::Identifier` — the Pubid Identifier class
        # directly, for a dataset whose index rows mix flavors and therefore
        # publish under the base class:
        #
        #   niso indexes both `Pubid::Niso` RP/TR ids and `Pubid::Ansi` joint
        #   ANSI/NISO designations, so its producer builds the index with
        #   `pubid_class: ::Pubid::Identifier` (which deserializes a hash across
        #   flavors) and parses each designation with the grammar that reads it
        #   — see {Adapter#parse_pubid}.
        #
        # With no argument this is the reader: the declared class, or the one
        # `pubid_flavor` names.
        #
        # @param klass [Class, nil]
        # @return [Class, nil] nil when the adapter declares neither
        # @raise [Errors::Error] the declared flavor does not resolve
        #
        def pubid_class(klass = nil)
          declared = declare(:pubid_class, klass) { klass }
          return declared unless declared.nil?

          flavor = settings[:pubid_flavor]
          return nil unless flavor

          ::Pubid.const_get(flavor)::Identifier
        end

        # The flavor model class a record round-trips through: the declared
        # one, or `Relaton::<Camelized dataset>`.
        #
        # @return [Class, nil] nil when neither resolves and none is declared
        def resolved_item_class
          settings[:item_class] || begin
            slug = settings[:dataset]
            return nil unless slug

            relaton = ::Relaton.const_get(camelize(slug))
            relaton.const_defined?(:Item, false) ? relaton::Item : nil
          rescue NameError
            # A dataset with no flavor model of its own — a raw-data extractor
            # (bipm-metrologia): there is no `Relaton::<Flavor>` to ask.
            nil
          end
        end

        # @return [Boolean] whether the adapter declares a pubid flavor
        def pubid?
          !pubid_class.nil?
        end

        # @return [Boolean] whether this dataset is crawled at all
        def crawls?
          crawl
        end

        # @return [Boolean] whether the dataset is crawled in bulk
        def passthrough?
          mode == :passthrough
        end

        # A subclass inherits its parent's declarations and can override any
        # of them; each class's settings stay frozen.
        def inherited(subclass)
          super
          subclass.instance_variable_set(:@settings, settings)
        end

        private

        # Read a declaration when no value is given; replace the settings hash
        # with a new deep-frozen one when a value is. Nothing is mutated in
        # place, so a reader (the CLI's help, the registry's validation) can
        # never observe a half-declared adapter.
        def declare(name, value)
          return settings[name] if value.nil?

          @settings = Relaton::Shareable.deep_freeze(settings.merge(name => yield(value)))
          settings[name]
        end

        def camelize(slug)
          slug.to_s.split("-").map { |part| part.empty? ? part : part.capitalize }.join
        end
      end

      #
      # Run the pipeline. **Subclasses never override this.**
      #
      #   prepare → enumerate → filter (--limit, --since) → pace → fetch
      #   (Workers::Pool) → validate → store (resume / skip-existing / force)
      #   → prune (guard policy, tombstones) → after_crawl → IndexBuilder
      #   (unless --no-index) → provenance, stage list, telemetry report
      #
      # @param ctx [Context]
      # @return [Telemetry] the run's counters
      #
      def run(ctx)
        ctx.telemetry.start!
        ctx.telemetry.time(:total) do
          if self.class.crawls?
            prepare(ctx)
            records = records_for(ctx)
            if self.class.passthrough?
              passthrough(records, ctx)
            else
              write_documents(fetch_documents(records, ctx), ctx).tap do |seen|
                prune_documents(ctx, seen)
              end
            end
            after_crawl(ctx)
          end
          build_index(ctx)
          # `--dry-run` writes nothing at all — not a record, not an index, not
          # a report — so "what would this crawl do?" is answerable from the
          # log without touching the repository.
          unless ctx.options.dry_run
            Provenance.from_context(ctx).write(ctx.provenance_path)
            ctx.telemetry.write_report(ctx)
            stage_artifacts(ctx)
            write_stage_file(ctx)
          end
        end
        ctx.telemetry
      end

      # ---- lifecycle steps (override these, never #run) ------------------

      #
      # Called once before enumeration: open a session, clone an input repo,
      # read a rows cache, resolve a token.
      #
      # @param ctx [Context]
      # @return [void]
      def prepare(ctx); end

      #
      # The catalogue walk.
      #
      # * :enumerable — the one step an adapter must implement: the rows.
      # * :passthrough — one synthetic {Record} per declared source (the
      #   default below is that, so a passthrough adapter implements only
      #   `fetch`); a dataset that declares **no** sources gets ONE record for
      #   the whole bulk crawl, because its flavor fetcher is driven through its
      #   instance API rather than `fetch(source)` ({Adapter.sources}).
      # * :index_only — nothing, by design.
      #
      # @param ctx [Context]
      # @return [Enumerable<Record>]
      #
      def enumerate(ctx)
        return [] if self.class.mode == :index_only
        return bulk_records if self.class.passthrough?

        raise NotImplementedError, "#{self.class.name} implements no enumerate(ctx)"
      end

      #
      # Turn one catalogue row into a document. The default wraps a record that
      # already carries its item in `raw[:item]` — a dataset whose enumeration
      # builds the whole record (the BSI and WMO catalogue walks).
      #
      # A passthrough adapter overrides this to hand the record's source to the
      # flavor's bulk fetcher instead:
      #
      #   def fetch(record, ctx)
      #     Relaton::Cie::DataFetcher.fetch(record.raw["source"], **ctx.fetch_opts)
      #   end
      #
      # Answering **`nil`** skips the record: it is counted as skipped, not
      # failed, and nothing is written. That is how a dataset drops a catalogue
      # entry that is not a document at all (evs's non-publication pages)
      # without reporting it as an error.
      #
      # @param record [Record]
      # @param ctx [Context]
      # @return [Document, nil] in :enumerable mode, nil to skip; anything in
      #   :passthrough
      #
      def fetch(record, ctx)
        item = record.raw.is_a?(Hash) ? record.raw[:item] : nil
        raise NotImplementedError,
              "#{self.class.name} implements no fetch(record, ctx)" unless item

        Document.new(item: item, fetched_at: Date.today, source_url: record.url,
                                   provenance: { "record_id" => record.printed_id })
      end

      #
      # Whether a document may be stored. The default checks three things:
      #
      # 1. the item round-trips through its own flavor model — a record that
      #    cannot re-read itself is worse than a missing one;
      # 2. it has a docidentifier, and the designation its catalogue row named
      #    is among them — a scraper that answered with the *wrong* page is the
      #    failure no other step catches;
      # 3. its primary docidentifier parses with the declared pubid class. A
      #    parse miss is *reported* (warned, and left out of the index), never a
      #    reason to drop a record. Skipped when the adapter declares no
      #    pubid flavor.
      #
      # @param doc [Document]
      # @param ctx [Context]
      # @return [Boolean]
      # @raise [Errors::ValidationError] the item does not round-trip, has no
      #   docidentifier, or is not the document its catalogue row named
      #
      def validate(doc, ctx)
        item_class = self.class.resolved_item_class
        yaml = doc.item.to_yaml
        round_tripped = item_class.from_yaml(yaml).to_yaml
        unless round_tripped == yaml
          raise Errors::ValidationError.new("#{doc.printed_id}: does not round-trip through " \
                                             "#{item_class}",
                                             field: diff_field(yaml, round_tripped))
        end

        docid = doc.primary_docid
        raise Errors::ValidationError.new("#{doc.file_name}: no docidentifier",
                                          field: :docidentifier) unless docid

        check_record_id(doc, ctx)
        parse_docid(docid.content, ctx)
        true
      end

      #
      # A passthrough dataset's whole-corpus check, after every source has
      # been fetched: abort on an empty corpus or one that shrank (JIS and XSF
      # verify they yielded anything at all; ITU checks its collapse guards).
      # The default does nothing — a source that raised is already a failure.
      #
      # @param ctx [Context]
      # @return [void]
      # @raise [Errors::ValidationError] the corpus is not publishable
      #
      def validate_corpus(ctx); end

      #
      # The index the run just built, against the corpus it was built over: refuse
      # to publish an index that does not cover the records.
      #
      # The default does nothing — every index is already checked record by record,
      # and a record whose id will not parse is listed rather than fatal. A dataset
      # that has been burned by an index which covered *nothing* (ietf: pubid could
      # not load its parser on 2026-09-27, the fetch logged `Not indexing` for every
      # record, and an empty `index-v2` was committed beside a full corpus) refuses
      # the corpus here instead, from the run's own `records_unindexed` count.
      #
      # Runs after {#build_index}, so an index that does not cover the corpus is
      # already on disk when this raises — the crawl fails and the shared workflow
      # stages nothing from a failed step.
      #
      # @param ctx [Context]
      # @return [void]
      # @raise [Errors::ValidationError] the index does not cover the corpus
      #
      def validate_index(ctx); end

      #
      # Whether this run's enumeration saw the whole catalogue — the
      # precondition for pruning and for `prune_unwritten`.
      #
      # The default is the pipeline's own answer: a `--limit` or `--since`
      # crawl is partial. An adapter whose **own** option bounds the crawl
      # overrides it (cen's `--committee` restricts the walk to one committee,
      # gb's `--types` to some types), so such a run never reaches the prune
      # step at all — rather than being stopped there by the guard, with a
      # message that invites `--force`, which for a restricted crawl would
      # delete most of the corpus.
      #
      # @param ctx [Context]
      # @return [Boolean]
      #
      def complete?(ctx)
        ctx.complete?
      end

      #
      # The `data/` paths this run wrote — what {#prune_unwritten} deletes
      # against.
      #
      # The default is the file system's answer: nil, meaning "a record whose
      # modification time predates the run was not written". That is wrong for a
      # flavor fetcher that **skips a byte-identical write** and leaves the old
      # file in place (the core `DataFetcher#force_write`, which the bipm parsers
      # write through): on a no-op crawl every unchanged record keeps its old
      # mtime, so the whole tree reads as stale, the guard refuses, and a crawl
      # that really did retire one document never prunes it. Such a dataset
      # overrides this and answers the fetcher's own ledger of the paths it
      # processed.
      #
      # @param ctx [Context]
      # @return [Enumerable<String>, nil] absolute record paths; nil keeps the
      #   modification-time rule
      #
      def written_paths(ctx); end

      #
      # The record's base file name, without extension: stable (the same
      # designation always maps to the same name), deterministic, and unique
      # across the corpus. The default slugs the printed id the way the CEN
      # fetcher does — `"EN 285:2015+A1:2021"` becomes
      # `en-285-2015-plus-a1-2021`, so a consolidated identifier cannot collide
      # with the `/A1` amendment of the same base document.
      #
      # Override it for a corpus whose printed ids are not injective under
      # slugging (see docs/adding-a-flavor.md).
      #
      # @param doc [Document]
      # @return [String]
      #
      def file_name_for(doc)
        self.class.slug_for(doc.printed_id.to_s)
      end

      #
      # Last look at a document before it is stored: stamp a status, drop a
      # field the corpus does not publish, attach the run's provenance.
      #
      # @param doc [Document]
      # @param ctx [Context]
      # @return [Document]
      def before_write(doc, ctx)
        doc
      end

      #
      # Called once after the crawl, before the index is built: close a
      # session, merge a static tree into the index, stage a cursor file
      # (`ctx.stage "last_modified.txt"`).
      #
      # @param ctx [Context]
      # @return [void]
      def after_crawl(ctx); end

      #
      # The record paths the index is built over, in the order they are indexed.
      #
      # The default is every record under `data/`. A dataset that publishes a
      # **curated static tree** beside its crawled records overrides it to name
      # those records too: jcgm indexes its hand-maintained guides
      # (`static/**`), nist two dataset-level records (`static/*.yaml`), ietf the
      # records for documents no upstream source carries any more. Their
      # repositories' own crawlers merged such a tree into the pooled index
      # after the fetch; here the index is rebuilt from scratch *after*
      # {#after_crawl}, so the tree has to be named where the build reads its
      # paths — merging into a pooled index would be undone by the rebuild.
      #
      # Order is load-bearing for a dataset whose static and crawled records can
      # name one document: the index replaces the row of an equal key, so the
      # record that must win is indexed last (ietf's crawled record wins over its
      # hand-written copy).
      #
      # @param ctx [Context]
      # @return [Array<String>] absolute record paths
      #
      def index_paths(ctx)
        ctx.store.paths
      end

      #
      # The legacy string-id rows (`index-v1`) this dataset publishes beside
      # the structured index, as `[printed id, file]` pairs. Used when
      # `derives_v1` is on; the default reads each stored record's own primary
      # docidentifier, so the v1 index never depends on pubid.
      #
      # Answering `nil` **declines**: no `index-v1` is written and a committed
      # one is left untouched — the shape a dataset whose v1 is derived from
      # something the run may not have produced wants (ecma derives it from the
      # `index-v2` the fetch just wrote). A dataset that must *fail* instead of
      # publishing a short legacy index raises here, or refuses the corpus in
      # {#validate_corpus} (jis, xsf).
      #
      # A dataset that needs pubid **v1** to render those ids cannot load it
      # here — its constants collide with the v2 ones already loaded. It spawns
      # a child process instead:
      #
      #   def derive_v1_rows(ctx)
      #     ctx.run_subprocess("bundle exec ruby derive_v1.rb", gemfile: "Gemfile.legacy")
      #     YAML.safe_load_file(ctx.stage_path("index-v1-rows.yaml"))
      #   end
      #
      # @param ctx [Context]
      # @return [Enumerable<Array(String, String)>, nil] nil to decline
      #
      def derive_v1_rows(ctx)
        ctx.store.paths.filter_map do |path|
          docid = begin
            record_docid(path)
          rescue StandardError => e
            unreadable_v1_record(ctx, path, e)
            nil
          end
          next unless docid

          [docid, path.delete_prefix("#{ctx.output_dir}/")]
        end
      end

      #
      # The identifier a record's own index row carries, from the pubid its
      # printed designation parsed to.
      #
      # The parse is the whole answer for every dataset whose printed designation
      # says everything the record says. It is not the whole answer where the
      # printed id **omits a component the record carries**: ECMA prints a bare
      # `ECMA-100` on every edition of the standard and keeps the edition (and,
      # for `ECMA-269`, the volume) in the record's own fields, so a rebuild from
      # the printed ids alone files four editions under one key — 809 rows
      # collapse to 423, and the corpus is published short of itself. Such a
      # dataset overrides this hook to copy the missing components onto the
      # parsed identifier, exactly as the flavor's own fetcher builds the key it
      # writes.
      #
      # The identifier handed in is the parse's own object, free to mutate: no
      # other row, alias or legacy derivation reads it afterwards.
      #
      # @param pubid [Pubid::Identifier] the record's printed designation, parsed
      # @param item [Object] the stored record, read through the flavor model
      # @return [Pubid::Identifier] the index key of the record
      #
      def index_pubid(pubid, item)
        pubid
      end

      #
      # The extra identifier keys a stored record is indexed under, besides the
      # one its primary docidentifier parses to.
      #
      # Most datasets are one row per record. A dataset whose records carry an
      # alias designation overrides it: WMO indexes a GAW report under its
      # `WMO/TD-No.` alias as well, so either series spelling resolves to the
      # same file; IEC indexes a consolidated edition under the shape its
      # designation parsed to before pubid derived the `consolidates` edge, so
      # the row the repository has always published is still there. Each alias
      # is already a parsed Pubid identifier — an alias that will not parse is
      # dropped by the adapter, exactly as the dataset's own producer drops it,
      # and never fails the build.
      #
      # An alias row is **written beside** its record's own row, never merged
      # into the index: `Relaton::Index` keys a row on the designation's
      # rendered string, and an alias that renders the same designation as its
      # primary — a second shape of one id — would replace it.
      #
      # @param item [Object] the stored record, read through the flavor model
      # @return [Array<Object>] parsed Pubid identifiers, empty by default
      #
      def index_aliases(item)
        []
      end

      #
      # The `index-v1` row id a record's printed designation derives to.
      #
      # The designation itself for every dataset whose legacy rows key on the
      # printed form. A dataset whose v1 rows **decompose** the reference
      # overrides it — w3c's `index-v1` carries `{code:, stage:, date:, suff:}`
      # rather than a string, because `Relaton::W3c::PubId` and pubid split a
      # reference differently — and the shared examples read the published file
      # back through this, so a spec never re-derives a dataset's legacy shape.
      #
      # @param printed [String] a record's primary docidentifier
      # @return [Object] the `index-v1` row id
      #
      def legacy_row_id_for(printed)
        printed
      end

      #
      # The same walk as {#derive_v1_rows}, refusing a record whose primary
      # docidentifier cannot be read instead of leaving it out of the legacy
      # index. A dataset that rebuilds `index-v1` from `data/` and publishes it
      # to released consumers (ogc, etsi) wants the refusal: an index quietly
      # one record short is the divergence behind metanorma/metanorma-pdfa#95,
      # where a row named a data file the crawl had deleted and every lookup
      # answered "not found". A red crawl is cheaper to notice than that.
      #
      # @param ctx [Context]
      # @return [Array<Array(String, String)>] `[printed id, file]`, in file order
      # @raise [Errors::IndexBuildError] a record under `data/` yields no id
      #
      def complete_v1_rows(ctx)
        found = ctx.store.paths.to_h do |path|
          [path, begin
            record_docid(path)
          rescue StandardError => e
            unreadable_v1_record(ctx, path, e)
            nil
          end]
        end

        lost = found.select { |_path, id| id.to_s.empty? }.keys
        if lost.any?
          raise Errors::IndexBuildError,
                "index-v1: #{lost.size} record(s) under data/ yielded no primary " \
                "docidentifier, so the index would publish short of the corpus:\n" \
                "#{lost.first(20).map { |p| "  #{p.delete_prefix("#{ctx.output_dir}/")}" }.join("\n")}"
        end

        found.map { |path, id| [id, path.delete_prefix("#{ctx.output_dir}/")] }
      end

      #
      # The rows of the structured index this run just wrote, read back the way
      # the index itself reads them — for a legacy index **derived** from it
      # (ecma) or cross-checked against it (oasis). The pool entry is closed
      # again, so a later build of the same dataset starts from the file rather
      # than from an object this read filled.
      #
      # @param ctx [Context]
      # @return [Array<Hash>] rows of `{ id: <Pubid identifier>, file: String }`
      #
      def structured_index_rows(ctx)
        index = Relaton::Index.find_or_create(dataset, file: ctx.index_path,
                                                       pubid_class: self.class.pubid_class)
        rows = index.index
        Relaton::Index.close(dataset)
        rows
      end

      # ---- helpers an adapter may use ------------------------------------

      #
      # The Pubid identifier an index row carries, from a printed designation.
      #
      # The default is the adapter's declared class's own parse. A dataset whose
      # designations span **grammars** overrides it: niso indexes both
      # `Pubid::Niso` RP/TR ids and `Pubid::Ansi` joint ANSI/NISO designations,
      # so it builds its index with the base class and parses each designation
      # with the grammar that reads it. A caller that gets nil has a dataset with
      # no identifiers to parse, and an id that will not parse raises here (the
      # callers report it: {#parse_docid} warns, the IndexBuilder lists it).
      #
      # @param printed [String] a record's primary docidentifier
      # @return [Pubid::Identifier, nil]
      # @raise [Pubid::Errors::Error, ArgumentError] the designation does not parse
      #
      def parse_pubid(printed)
        klass = self.class.pubid_class
        return nil unless klass

        klass.parse(printed.to_s)
      end

      # Whether `printed` is a curated non-designation catalogue product the
      # dataset's index intentionally leaves out (a flavour's
      # `index_exceptions`, e.g. `Relaton::Bsi::INDEX_EXCEPTIONS`): the index
      # builder skips such a row without listing it as unindexed. The default
      # is false; only a dataset that publishes catalogue products overrides it.
      #
      # @param printed [String] a record's primary docidentifier
      # @return [Boolean]
      def index_exception?(_printed)
        false
      end

      # @return [String] the dataset slug
      def dataset
        self.class.settings[:dataset]
      end

      # @return [String, nil] the index base name this adapter declares
      def index_name
        self.class.settings[:index_name]
      end

      # @return [String] a stable slug of a printed designation
      # @param code [String]
      def self.slug_for(code)
        code.to_s.downcase
            .gsub("+", "-plus-")
            .gsub(/[^a-z0-9]+/, "-")
            .gsub(/\A-+|-+\z/, "")
      end

      private

      # The records this run will crawl: the enumeration, filtered by
      # `--since` and cut by `--limit`. Materialized on purpose — a catalogue
      # row is small and the pipeline needs the count for its own accounting.
      def records_for(ctx)
        records = Array(enumerate(ctx))
        records.each { |record| ctx.telemetry.increment(:records_enumerated) }
        records = records.select { |r| r.updated_since?(ctx.options.since_date) } if ctx.options.since
        records = records.first(ctx.options.limit) if ctx.options.limit
        records
      end

      # The bulk units of a passthrough run. A dataset that declares no sources
      # gets one record for the whole bulk crawl, named after the dataset: its
      # flavor fetcher is driven through its instance API by `fetch`, which is
      # one unit of work the pipeline counts around.
      def bulk_records
        sources = self.class.settings[:sources]
        sources.empty? ? [source_record(dataset)] : sources.map { |source| source_record(source) }
      end

      # One synthetic record per declared source, for the passthrough mode. A
      # Hash source carries its own output subdirectory.
      def source_record(source)
        name, subdir = source.is_a?(Hash) ? source.first : [source, nil]
        Record.new(
          id: name.to_s,
          url: self.class.settings[:source_url],
          raw: { "source" => name.to_s, "output_subdir" => subdir },
        )
      end

      # ---- :passthrough ---------------------------------------------------

      #
      # Crawl source by source. The flavor's fetcher writes `data/` itself, so
      # nothing here writes a record or assumes one record per file: what the
      # run wrote is read back from the filesystem, per source.
      #
      def passthrough(records, ctx)
        records.each do |record|
          ctx.telemetry.increment(:records_seen)
          # Said before the dry-run check on purpose: "which sources, into which
          # directory, with which options" is exactly what a dry run is for.
          ctx.logger.info { "source #{record.printed_id}: fetching in bulk " \
                            "(prune: #{ctx.options.prune}, " \
                            "output: #{ctx.fetch_opts(record.raw['output_subdir'])[:output]})" }
          # `--dry-run` writes nothing at all — and a passthrough source writes
          # its whole tree itself, because the flavor's fetcher has no dry-run
          # of its own. Not running it is the only way to keep that promise, so
          # a dry run answers the line above and stops.
          next if ctx.options.dry_run

          before = ctx.store.snapshot
          begin
            fetch(record, ctx)
            written = ctx.store.snapshot.keys - before.keys
            changed = ctx.store.snapshot.count { |path, mtime| before[path] && before[path] != mtime }
            ctx.telemetry.increment(:files_written, written.size + changed)
            written.each { |path| ctx.stage(path) }
            ctx.telemetry.increment(:sources_fetched)
          rescue StandardError => e
            ctx.telemetry.upstream_error(e)
            ctx.telemetry.record(:failed,
                                 Failure.new(record: record, error: e, phase: :fetch).entry(ctx))
            ctx.telemetry.warn("failed source #{record.printed_id}: #{ctx.mask(e.message)}")
          end
        end
        # A dry run produced no corpus, so there is none to validate.
        validate_corpus(ctx) unless ctx.options.dry_run
        prune_unwritten(ctx)
      end

      # `prune_unwritten`: the data files this run did not touch are stale (the
      # sources prune individually; this catches what they left behind).
      def prune_unwritten(ctx)
        return unless self.class.settings[:prune_unwritten]
        # `--no-prune` is the operator's word, over the declaration: the flag
        # promises "never deletes", and a pipeline that pruned the unwritten
        # files anyway would break that promise on the one dataset that prunes
        # this way (plateau).
        return unless ctx.options.prune
        return unless complete?(ctx) && !ctx.options.dry_run

        stale = stale_paths(ctx)
        return if stale.empty?

        if self.class.settings[:prune] == :guard && !ctx.options.force &&
           stale.size > ctx.store.paths.size * PRUNE_GUARD_RATIO
          ctx.telemetry.increment(:prune_refused)
          ctx.telemetry.error("prune refused: #{stale.size} of #{ctx.store.paths.size} " \
                              "records were not written this run; re-run with --force")
          return
        end

        stale.each do |path|
          ctx.store.delete_path(path)
          name = File.basename(path, ".yaml")
          ctx.telemetry.record(:pruned, { "file" => name })
          ctx.store.tombstone!(name, id: name, run_id: ctx.run_id,
                                     file: path.delete_prefix("#{ctx.output_dir}/")) if self.class.settings[:tombstones]
        end
      end

      # What this run did not write: the file system's answer (a record older
      # than the run) unless the adapter names the paths its fetcher processed
      # ({#written_paths}).
      #
      # @param ctx [Context]
      # @return [Array<String>] the stale record paths, sorted
      #
      def stale_paths(ctx)
        written = written_paths(ctx)
        return ctx.store.paths.select { |path| File.mtime(path) < ctx.started_at } if written.nil?

        (ctx.store.paths - written.to_a).sort
      end

      # ---- :enumerable ----------------------------------------------------

      # Fetch + validate on the pool; the caller writes. A record that raises
      # anywhere in its own step is counted and the crawl goes on.
      def fetch_documents(records, ctx)
        pool = Workers::Pool.new(ctx.options.workers_count)
        adapter = self
        pool.map(records) do |record|
          ctx.telemetry.increment(:records_seen)
          begin
            doc = adapter.fetch(record, ctx)
            unless doc
              ctx.telemetry.increment(:records_skipped)
              next Skipped.new(record: record)
            end
            doc.file_name ||= adapter.file_name_for(doc)
            doc.fetched_at ||= Date.today
            doc.source_url ||= record.url
            doc.provenance = { "record_id" => record.printed_id, "run_id" => ctx.run_id }
                            .merge(doc.provenance || {})
            adapter.validate(doc, ctx) or
              raise(Errors::ValidationError.new("#{doc.printed_id}: rejected", field: :item))
            doc
          rescue StandardError => e
            ctx.telemetry.upstream_error(e)
            Failure.new(record: record, error: e, phase: :fetch)
          end
        end
      end

      #
      # The store writes happen here, on the calling thread: serialized, so the
      # file names a run claims are handed out in one place and a collision is
      # resolved deterministically.
      #
      # @return [Array<String>] the base names this run saw — what pruning may
      #   not touch
      #
      def write_documents(results, ctx)
        claimed = {}
        seen = []
        results.each do |result|
          if result.is_a?(Skipped)
            # A skipped record still counts as seen: its stored record, when it
            # has one, must not be pruned away for not being fetched.
            seen << self.class.slug_for(result.record.printed_id.to_s)
            next
          end

          if result.is_a?(Failure)
            failed(result, ctx)
            # A record that failed to fetch still counts as seen: a transient
            # failure must not let prune delete its stored record.
            seen << self.class.slug_for(result.record.printed_id.to_s)
            next
          end

          doc = before_write(result, ctx)
          # before_write may have changed the item's identity, so the name is
          # settled here and not on the worker.
          doc.file_name = file_name_for(doc)
          proposed = doc.file_name.to_s
          name = unique_name_for(doc, ctx, claimed)
          seen << name
          store_document(name, doc, ctx)
          remove_superseded_file(proposed, name, doc, ctx)
        end
        seen
      end

      #
      # Delete the file a rename supersedes (relaton-fetch#53). A record
      # written under a new name — a bounded cut, a collision suffix — leaves
      # the file it was stored at before in `data/` unless it is removed here:
      # the store never deletes, and the index build walks every file, so the
      # superseded copy is indexed beside the record (and reported as
      # unindexable when a later rule cannot read it). The old file is deleted
      # only when it carries this record's own designation, so a name that
      # belongs to another document is never removed.
      #
      def remove_superseded_file(original, name, doc, ctx)
        return if original.empty? || original == name || ctx.options.dry_run
        return unless ctx.store.exist?(original)

        old_docid = record_docid(ctx.store.path_for(original))
        return unless old_docid && normalize_id(old_docid) == normalize_id(doc.printed_id.to_s)

        ctx.store.delete(original)
        ctx.telemetry.warn("removed the superseded file #{original} for #{doc.printed_id} (written as #{name})")
      rescue StandardError
        nil
      end

      def store_document(name, doc, ctx)
        decision = ctx.store.writable?(
          name, doc.item.to_yaml,
          resume: ctx.options.resume,
          skip_existing: ctx.options.skip_existing,
          force: ctx.options.force,
        )
        case decision
        when :skip_existing, :resume, :unchanged
          ctx.telemetry.increment(:records_skipped)
        when :force, :write
          unless ctx.options.dry_run
            ctx.stage(ctx.store.write(name, doc.item.to_yaml))
            ctx.telemetry.increment(:records_written)
          end
          ctx.telemetry.increment(:records_fetched)
        end
        decision
      end

      # The first claim takes the bare name; a later document whose printed id
      # differs but slugs the same takes a digest of its own id, so neither
      # file can overwrite the other. Deterministic per document; a corpus
      # with colliding slugs should override #file_name_for to be injective.
      #
      # A base name longer than the file system allows is cut and suffixed
      # with a digest of the full name (relaton-fetch#45).
      #
      # @return [String] the name the document was given
      #
      def unique_name_for(doc, ctx, claimed)
        base = bounded_name(doc.file_name.to_s)
        doc.file_name = base if base != doc.file_name
        owner = claimed[base]
        if owner.nil? || owner == doc.printed_id
          claimed[base] = doc.printed_id
          return base
        end

        digest = Digest::SHA256.hexdigest(doc.printed_id.to_s)[0, 8]
        name = "#{base}-#{digest}"
        ctx.telemetry.record(:collisions,
                             { "file" => name, "id" => doc.printed_id.to_s,
                               "with" => owner.to_s })
        doc.file_name = name
        claimed[name] = doc.printed_id
        name
      end

      # @param name [String] a record's base name
      # @return [String] the name, cut with a digest suffix when it is longer
      #   than {MAX_FILE_NAME_BYTES}
      def bounded_name(name)
        return name if name.bytesize <= MAX_FILE_NAME_BYTES

        digest = Digest::SHA256.hexdigest(name)[0, 8]
        head = name.byteslice(0, MAX_FILE_NAME_BYTES - digest.bytesize - 1)
        head = head.byteslice(0, head.bytesize - 1) until head.empty? || head.valid_encoding?
        "#{head}-#{digest}"
      end

      def failed(failure, ctx)
        entry = failure.entry(ctx)
        ctx.telemetry.record(:failed, entry)
        ctx.telemetry.warn("failed #{entry['id']} (#{entry['phase']}): #{entry['message']}")
      end

      #
      # Delete what a complete crawl did not see. `:guard` refuses to delete
      # more than PRUNE_GUARD_RATIO of the existing corpus without `--force` —
      # a crawl that lost a third of its catalogue probably failed to
      # enumerate, and deleting the rest would throw the corpus away.
      #
      # @param seen [Array<String>] the base names this run saw
      #
      def prune_documents(ctx, seen)
        # An index-only run enumerated nothing by design: every record on disk
        # would read as an orphan. The index is what the run owns; `data/`
        # is the separate crawl tool's.
        return if self.class.mode == :index_only

        policy = self.class.settings[:prune]
        return unless ctx.options.prune && policy != :none
        return unless complete?(ctx)
        return if ctx.options.dry_run

        existing = ctx.store.names
        orphans = existing - seen
        return if orphans.empty?

        if policy == :guard && !ctx.options.force &&
           orphans.size > existing.size * PRUNE_GUARD_RATIO
          ctx.telemetry.increment(:prune_refused)
          ctx.telemetry.error(format("prune refused: %d of %d records were not seen " \
                                     "(more than %d%%); re-run with --force to delete them",
                                     orphans.size, existing.size,
                                     (PRUNE_GUARD_RATIO * 100).round))
          return
        end

        orphans.each do |name|
          ctx.store.delete(name)
          ctx.telemetry.record(:pruned, { "file" => name })
          if self.class.settings[:tombstones]
            ctx.store.tombstone!(name, id: name, run_id: ctx.run_id)
          end
        end
      end

      # Build the index over the corpus the crawl left behind — unless the run
      # can prove the committed one already covers it ({#unchanged_index?}).
      def build_index(ctx)
        return if ctx.options.no_index || ctx.options.dry_run
        # A dataset that publishes no `Relaton::Index` index (a raw-data
        # extractor) declares no index_name.
        return unless self.class.settings[:index_name]
        return if unchanged_index?(ctx)

        IndexBuilder.new(self, ctx).build.tap { validate_index(ctx) }
      rescue Errors::Error => e
        ctx.telemetry.error("index build failed: #{e.message}")
        raise
      end

      #
      # Whether this run may leave the committed index as it is — the
      # `skip_unchanged_index` declaration, and only on a proof.
      #
      # Two things have to hold. **The crawl changed nothing**: no record was
      # written (by the pipeline or by a source, counted in `files_written` and
      # `records_written`), nothing was pruned or refused, and no record failed
      # — a failed source may have emptied the tree it was rebuilding. And **the
      # committed index covers the corpus as it stands now**: the release
      # manifest agrees with the yaml beside it, and the files the yaml names are
      # exactly the records the adapter indexes ({#index_paths}) — so a record
      # added, removed or renamed since the last build is caught, and so is a
      # committed index that was never written or was truncated.
      #
      # What the proof cannot see is a designation that stopped parsing since
      # the last build (a pubid change, with the corpus byte-identical): that
      # costs one `relaton-fetch index <DATASET>` to settle, and `--force` says
      # so in the log line.
      #
      # @param ctx [Context]
      # @return [Boolean]
      #
      def unchanged_index?(ctx)
        return false unless self.class.settings[:skip_unchanged_index]
        # `--force` is the operator's word: it rebuilds whatever the crawl did.
        return false if ctx.options.force
        return false unless crawl_changed_nothing?(ctx)

        # One read of the committed index: the corpus walk is cheap, this is not
        # (a published yaml is tens of megabytes), so the proof reads it once.
        rows = committed_index_rows(ctx)
        return false unless rows && index_covers?(ctx, rows)

        ctx.telemetry.info(
          "index not rebuilt: the crawl wrote and pruned nothing, and the " \
          "committed #{ctx.index_name}.yaml already covers the corpus " \
          "(#{rows.size} rows); --force or `relaton-fetch index #{dataset}` rebuilds it",
        )
        true
      end

      # @param ctx [Context]
      # @return [Boolean] whether nothing this run wrote, pruned, collided or lost
      def crawl_changed_nothing?(ctx)
        %i[files_written records_written records_pruned prune_refused collisions records_failed]
          .all? { |counter| ctx.telemetry.count(counter).zero? }
      end

      # @param ctx [Context]
      # @param rows [Array<Hash>] the committed index's rows
      # @return [Boolean] whether those rows name the corpus, exactly
      def index_covers?(ctx, rows)
        return false unless manifest_count(ctx) == rows.size

        indexed = rows.filter_map { |row| row[:file] if row.is_a?(Hash) }
                      .map { |file| file.to_s.delete_prefix("#{ctx.output_dir}/") }
                      .uniq.sort
        indexed == index_paths(ctx).map { |path| path.delete_prefix("#{ctx.output_dir}/") }.sort
      end

      # The rows of the committed index yaml, or nil when there is none a crawl
      # could lean on (missing, unreadable, not a row list).
      #
      # @param ctx [Context]
      # @return [Array<Hash>, nil]
      def committed_index_rows(ctx)
        return unless File.file?(ctx.index_path)

        rows = YAML.safe_load_file(ctx.index_path, permitted_classes: [Symbol, Date, Time])
        rows.is_a?(Array) ? rows : nil
      rescue StandardError
        nil
      end

      # @param ctx [Context]
      # @return [Integer, nil] the row count the release manifest records
      def manifest_count(ctx)
        return unless File.file?(ctx.release_manifest_path)

        JSON.parse(File.read(ctx.release_manifest_path))["count"]
      rescue StandardError
        nil
      end

      # The run's own artifacts: provenance, the report, the index and its
      # zip and manifest, any index-v1, and the tombstones.
      def stage_artifacts(ctx)
        candidates = [ctx.provenance_path, ctx.report_path,
                      ctx.store.root_path_for(Store::TOMBSTONES_FILE)]
        if ctx.index_name
          candidates += [ctx.index_path, ctx.index_zip_path, ctx.release_manifest_path,
                         File.join(ctx.output_dir, "#{IndexBuilder::V1_NAME}.yaml"),
                         File.join(ctx.output_dir, "#{IndexBuilder::V1_NAME}.zip")]
        end
        candidates.each { |path| ctx.stage(path) }
      end

      #
      # Write `.relaton-fetch-stage.txt`: every path this run produced, one per
      # line — the records, the index and its artifacts, provenance, tombstones,
      # the report, and whatever the adapter staged in `after_crawl`. The shared
      # crawler workflow can `xargs git add` it, which is how a file outside
      # `data/` and `index*.yaml` (iso's `last_modified.txt`, eu's
      # `cellar-since.txt`, 3gpp's `current.yaml`, the core digest ledger
      # `data/.digests.yaml` that `echo data/*` cannot see) gets committed.
      #
      def write_stage_file(ctx)
        paths = ctx.staged_paths + self.class.settings[:commit_paths]
                     .map { |rel| File.join(ctx.output_dir, rel) }
        existing = paths.select { |path| File.exist?(path) }
                        .map { |path| path.delete_prefix("#{ctx.output_dir}/") }
                        .uniq.sort
        ctx.store.write_file(ctx.stage_file,
                             existing.map { |rel| "#{rel}\n" }.join)
        ctx.stage_file
      end

      # A docidentifier the declared pubid class cannot read stays out of the
      # index (the IndexBuilder lists it); the record itself is kept.
      def parse_docid(content, ctx)
        return true unless parse_pubid(content)

        true
      rescue StandardError => e
        ctx.logger.warn("#{content} does not parse as a " \
                        "#{self.class.settings[:pubid_flavor]} id (#{e.message}); " \
                        "the record is kept and left out of the index")
        false
      end

      # The designation the catalogue row named must be one of the fetched
      # document's docidentifiers. Spelling that differs only in whitespace or
      # case is the same designation: a catalogue that prints "ISO 9001:2015"
      # and a page that prints "ISO 9001:2015(E)" are the same record, and the
      # page's own spelling is the primary. A designation the adapter's grammar
      # reads is also compared by its canonical pubid render, because the
      # catalogue id can be a spelling variant the grammar normalises
      # (`PD CLC IEC/TR 61508-0:2019` renders `PD CLC IEC TR 61508-0:2019`,
      # `BIP 2044:2020` renders `BS 2044:2020`, `ASIS/BSI BCM.01:2010` renders
      # `BS BCM.01:2010` — relaton-fetch#59) while the document's docidentifier
      # carries the rendered form. What this catches is a fetch that came back
      # with a different document altogether.
      def check_record_id(doc, ctx)
        record_id = doc.provenance && doc.provenance["record_id"]
        return unless record_id

        printed = doc.item.docidentifier.map { |d| d.content.to_s }
        return if printed.any? { |content| same_designation?(content, record_id) }

        raise Errors::ValidationError.new(
          "#{record_id}: the fetched document does not carry that designation " \
          "(it carries #{printed.inspect})",
          field: :docidentifier,
        )
      end

      # Whether `content` and `record_id` name the same designation: equal
      # after whitespace/case normalisation, or equal in the canonical render
      # of the adapter's pubid parse (the spelling this record's grammar
      # normalises to).
      #
      # @param content [String] a docidentifier the document carries
      # @param record_id [String] the designation the catalogue row named
      # @return [Boolean]
      def same_designation?(content, record_id)
        return true if normalize_id(content) == normalize_id(record_id)

        record_keys = designation_keys(record_id)
        designation_keys(content).any? { |key| record_keys.include?(key) }
      end

      # The canonical forms a designation answers to: its whitespace/case
      # normalised string, plus the normalised pubid render when the adapter's
      # grammar reads it. A designation no grammar reads keeps only the string
      # form.
      #
      # @param content [String]
      # @return [Array<String>]
      def designation_keys(content)
        keys = [normalize_id(content)]
        parsed = parse_pubid(content)
        keys << normalize_id(parsed.to_s) if parsed
        keys.uniq
      rescue StandardError
        keys
      end

      def normalize_id(content)
        content.to_s.gsub(/\s+/, " ").strip.downcase
      end

      # The primary docidentifier of a stored record, read without a model: the
      # v1 derivation must not depend on pubid.
      def record_docid(path)
        yaml = File.read(path, encoding: "UTF-8")
        docid = YAML.safe_load(yaml, permitted_classes: [Date, Time], aliases: true)
                    &.dig("docidentifier")
        entries = Array(docid)
        printed = entries.find { |d| d.is_a?(Hash) && d["primary"] } || entries.first
        content = printed.is_a?(Hash) ? printed["content"] : printed
        content&.to_s
      end

      #
      # A record under `data/` the legacy-index derivation could not read — a
      # YAML file the parser rejects (a raw control character in a title), a
      # file truncated by a crash. The record stays in `data/`, is left out of
      # `index-v1`, and is **listed**: one unreadable record must not turn a
      # finished crawl into a fatal index build (relaton-data-evs run
      # 51732703156 wrote its records and then lost the run to two).
      #
      # @param ctx [Context]
      # @param path [String] the record's path
      # @param error [StandardError] what the read raised
      # @return [nil]
      #
      def unreadable_v1_record(ctx, path, error)
        rel = path.delete_prefix("#{ctx.output_dir}/")
        message = "#{error.class.name.split('::').last}: #{error.message}"
        ctx.telemetry.record(:unindexed, { "file" => rel, "id" => nil, "error" => message })
        ctx.telemetry.warn("cannot read #{rel} for index-v1 (#{message}); " \
                           "the record is kept and left out of the index")
        nil
      end

      # The YAML key of the first line where two serializations differ — the
      # "field" a validation failure reports.
      def diff_field(before, after)
        before.lines.zip(after.lines).each do |a, b|
          next if a == b

          return a[/^\s*([\w-]+):/, 1]&.to_s&.to_sym || :item
        end
        :item
      end
    end
  end
end

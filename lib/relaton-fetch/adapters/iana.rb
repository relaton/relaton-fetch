# frozen_string_literal: true

require "date"
require "fileutils"

module Relaton
  module Fetch
    module Adapters
      #
      # IANA — the Internet Assigned Numbers Authority's registries, as
      # `relaton-data-iana` publishes them.
      #
      # A **wrapped** dataset over a cloned source: `Relaton::Iana::DataFetcher`
      # reads every registry XML under `iana-registries/` (the `ietf-tools` mirror
      # of the registries), writes `data/` and the pubid `index-v2` itself, and
      # **aliases** a registry that carries no record of its own onto the file of
      # the registry that holds its records. This adapter declares what the dataset
      # is, clones the source, and owns both indexes' extra rules.
      #
      # What `crawler.rb` does today, kept exactly:
      #
      #   FileUtils.rm Dir.glob("index-*")
      #   git clone https://github.com/ietf-tools/iana-registries.git iana-registries
      #   FileUtils.rm_rf "data"
      #   Relaton::Iana::DataFetcher.fetch
      #   IanaIndexBuilder.build_index_v1          # index_builder.rb
      #
      # The index wipe is gone by design (the pipeline rebuilds both indexes from
      # what the run produced) — and with it the bare `index*` glob that would
      # have deleted the repository's own `index_builder.rb`. The `RELATON_CI_PAT`
      # the workflow passes is dead: nothing here reads it, so no `positional` is
      # declared for it. See docs/adapters/iana.md.
      #
      class Iana < Adapter
        dataset "iana"
        mode :passthrough
        # The fetcher takes no source name (`fetch(_source = nil)` — it reads the
        # checkout); this is the pipeline's name for the one bulk source it crawls.
        sources "iana"
        pubid_flavor :Iana
        item_class Relaton::Iana::Item
        display "IANA"
        source_url "https://github.com/ietf-tools/iana-registries"
        default_prefix "IANA"
        index_name "index-v2"
        derives_v1 true
        # The repository's producer never deletes per record: `crawler.rb` wipes
        # `data/` wholesale before the fetch ({#prepare}) and calls `fetch` with no
        # `prune:`, so the fetcher keeps every file it writes.
        prune :none

        # The registry mirror, cloned into the output root.
        SOURCE_URL = "https://github.com/ietf-tools/iana-registries.git".freeze
        CHECKOUT = "iana-registries".freeze

        #
        # Clone the registry mirror and empty `data/`.
        #
        # The clone **fails the crawl** when it fails, rather than fetching against
        # a missing or stale checkout: `data/` and the reference index would come
        # out short *together*, so the cross-check in {#derive_v1_rows} would pass
        # and publish the truncated result. An existing checkout is left alone
        # (what makes a local rerun safe — a bare re-clone over one exits 128).
        #
        # `data/` is emptied because the crawl is a snapshot of the mirror: a
        # registry that went away must not survive as a stale record.
        #
        # @param ctx [Context]
        # @return [void]
        # @raise [Errors::Error] the clone failed
        #
        def prepare(ctx)
          return if ctx.options.dry_run

          unless Dir.exist?(File.join(ctx.output_dir, CHECKOUT))
            ctx.logger.info { "cloning #{SOURCE_URL} into #{CHECKOUT}/" }
            ctx.run_subprocess(%w[git clone].push(SOURCE_URL, CHECKOUT))
          end
          FileUtils.rm_rf(ctx.store.dir)
        end

        #
        # Harvest the registries.
        #
        # The fetcher reads its checkout and writes its records relative to the
        # working directory, as the repository's own crawler runs from the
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
          require "relaton/iana/data_fetcher"

          Dir.chdir(ctx.output_dir) do
            Relaton::Iana::DataFetcher.fetch(record.raw["source"], **ctx.fetch_opts)
          end
        end

        #
        # Remember the index the fetcher just wrote, whose **alias rows** the
        # pipeline's rebuild cannot derive from `data/`.
        #
        # A registry element with no `<record>` children never becomes a document
        # (relaton-iana#8, #9): when a record-bearing document of the same registry
        # id exists, the fetcher files the record-less slug as an *alias* onto that
        # document's file. An alias is not a record, so a rebuild from `data/` alone
        # would drop it — {#index_aliases} puts it back, from this snapshot.
        #
        # @param ctx [Context]
        # @return [void]
        #
        def after_crawl(ctx)
          @aliases = fetched_aliases(ctx)
        end

        #
        # The extra keys a stored record is indexed under: the record-less
        # registries the fetcher aliased onto it (`rpki-signed-objects` onto
        # `rpki/signed-objects`'s file).
        #
        # @param item [Relaton::Iana::ItemData] the stored record
        # @return [Array<Pubid::Iana::Identifier>] the aliased identifiers
        #
        def index_aliases(item)
          return [] unless @aliases

          @aliases[item.docnumber.to_s] || []
        end

        #
        # The legacy rows, and the cross-check that makes them trustworthy.
        #
        # `index-v1` is keyed on the registry slug (`rpki/signed-objects`) — the
        # record's own `docnumber`, read without a model, exactly as the
        # repository's `IanaIndexBuilder` reads it, so the legacy index depends on
        # neither pubid nor the flavor's data model. A `data/` walk sees one
        # docnumber per file, though, and the fetcher aliases several registries
        # onto one file, so the index the fetch just wrote is the authoritative id
        # set:
        #
        # * an alias id — a slug the data tree carries only through another
        #   document's file — is **appended**, so a released-v2 consumer resolves
        #   either spelling to the same document;
        # * a reference id that names a data file the crawl did not produce is an
        #   id **lost** to the crawl, and that raises: the alternative is a legacy
        #   index quietly one registry short, which is the divergence nothing
        #   downstream notices.
        #
        # @param ctx [Context]
        # @return [Array<Array(String, String)>, nil] nil when `data/` holds nothing
        # @raise [Errors::IndexBuildError] a reference id names a file the crawl
        #   did not produce
        #
        def derive_v1_rows(ctx)
          data_rows = data_rows(ctx)
          return nil if data_rows.empty?

          reference = reference_rows(ctx)
          check_lost!(ctx, data_rows, reference)

          data_rows + alias_rows(data_rows, reference)
        end

        #
        # The `index-v1` row id of a printed designation: the registry slug, which
        # is pubid's `number` joined to its optional `sub_registry`. IANA ids carry
        # no document number, so the slug *is* the id — and it is what the record's
        # `docnumber` holds.
        #
        # @param printed [String] a record's primary docidentifier
        # @return [String] the `index-v1` row id
        #
        def legacy_row_id_for(printed)
          legacy_id(self.class.pubid_class.parse(printed.to_s))
        end

        private

        # `[docnumber, path]` for every record under `data/`, in file order. A
        # record with no docnumber, or one the parser rejects, is reported and
        # skipped: one bad file must not cost the whole legacy index, and the
        # cross-check turns the resulting gap into a failure that names the lost id.
        def data_rows(ctx)
          ctx.store.paths.filter_map do |path|
            number = begin
              record_docnumber(path)
            rescue StandardError => e
              unreadable_v1_record(ctx, path, e)
              nil
            end
            next unnumbered_v1_record(ctx, path) unless number

            [number, path.delete_prefix("#{ctx.output_dir}/")]
          end
        end

        # The rows of the index the fetch just wrote, as `[slug, file]`, with
        # `file` back inside the repository.
        def reference_rows(ctx)
          fetched_rows(ctx).map { |id, file| [legacy_id(id), file] }
        end

        # Reference ids the data tree carries only through another document's file.
        def alias_rows(data_rows, reference)
          numbers = data_rows.map(&:first)
          files = data_rows.map(&:last)
          reference.reject { |slug, file| numbers.include?(slug) }
                   .select { |_slug, file| files.include?(file) }
        end

        # Reference rows whose file the crawl did not produce: an id lost, not an
        # alias, because a shared file is the design and a missing one is not.
        def check_lost!(ctx, data_rows, reference)
          files = data_rows.map(&:last)
          lost = reference.reject { |_slug, file| files.include?(file) }
          return if lost.empty?

          detail = lost.map { |slug, file| "  #{slug} -> #{file}" }.join("\n")
          raise Errors::IndexBuildError,
                "index-v1: #{lost.size} reference id(s) name data files the crawl " \
                "did not produce:\n#{detail}\nThe ids are lost, not aliases — " \
                "diagnose the crawl, then re-run it."
        end

        # `{record docnumber => [aliased pubids]}`, from the index the fetcher
        # wrote. Keyed on `docnumber` because that is the registry slug, which is
        # both the record's own index id and what {#index_aliases} reads back.: a file with more than one row carries its own record's slug plus
        # the slugs aliased onto it.
        def fetched_aliases(ctx)
          by_file = Hash.new { |hash, key| hash[key] = [] }
          fetched_rows(ctx).each { |id, file| by_file[file] << id }
          by_file.each_with_object({}) do |(file, ids), out|
            next unless ids.size > 1

            numbers = ids.map { |id| legacy_id(id) }
            own = record_docnumber(File.join(ctx.output_dir, file))
            out[own] = ids.zip(numbers).reject { |_id, slug| slug == own }.map(&:first)
          end
        end

        #
        # The rows of the index the fetch just wrote, as `[pubid, file]` pairs
        # with `file` relative to the output root.
        #
        # The fetcher files the `output:` directory it was handed into each row
        # verbatim, and that directory is **absolute** — `Context#fetch_opts`
        # names `<root>/data`, which is where the records go. So a row's path has
        # to be made relative again before it is joined to the output root: the
        # join doubles it
        # (`…/relaton-data-iana/home/runner/…/data/rpki-signed-objects.yaml`,
        # the ENOENT that failed run 51791141060), exactly as {#data_rows} does
        # with the paths it walks.
        #
        # @param ctx [Context]
        # @return [Array<Array(Object, String)>]
        #
        def fetched_rows(ctx)
          structured_index_rows(ctx).map do |row|
            [row[:id], row[:file].to_s.delete_prefix("#{ctx.output_dir}/")]
          end
        end

        # The registry slug of a pubid identifier: `number`, and `sub_registry`
        # after a `/` when the registry has one.
        def legacy_id(pubid)
          [pubid.number.to_s, pubid.sub_registry].compact.join("/")
        end

        # The record's `docnumber` — the registry slug, verbatim — read without a
        # model, so neither index depends on the flavor's data model.
        def record_docnumber(path)
          doc = YAML.safe_load(File.read(path, encoding: "UTF-8"),
                               permitted_classes: [Date, Time], aliases: true)
          number = doc.is_a?(Hash) ? doc["docnumber"] : nil
          number.is_a?(String) && !number.empty? ? number : nil
        end

        # A record with no `docnumber`: reported and left out of the legacy index,
        # never fatal (the repository's own builder skips it the same way).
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

# frozen_string_literal: true

module Relaton
  module Fetch
    module Adapters
      #
      # OGC — the Open Geospatial Consortium's document register, as
      # `relaton-data-ogc` publishes it.
      #
      # A **wrapped** dataset: the flavor's own fetcher does the whole crawl (it
      # reads the Naming Authority register's `docs.json` — one conditional GET
      # whose list entries carry each record's whole payload — and writes
      # `data/` plus `index-v2.yaml` itself). This adapter declares what the
      # dataset is, hands the fetcher today's options, and owns the artifacts
      # around it.
      #
      # What `crawler.rb` does today, kept exactly:
      #
      #   FileUtils.rm Dir.glob("index-*")
      #   Relaton::Ogc::DataFetcher.fetch(prune: true)
      #   OgcIndexBuilder.build_index_v1
      #
      # The index wipe is gone by design: the pipeline rebuilds
      # `index-v2.yaml` from `data/` and `index-v1.yaml` from the rows below,
      # so there is no stale index to delete (and no glob that can take a
      # helper's own source file with it). `prune: true` keeps `data/` and lets
      # the fetcher delete what this run did not write, behind its own 90%
      # ratio guard.
      #
      # `index-v1.yaml` is **derived here**, from the `data/` tree and nothing
      # else: every released relaton line still reads `index-v1.zip` from this
      # repository. See docs/adapters/ogc.md.
      #
      class Ogc < Adapter
        dataset "ogc"
        mode :passthrough
        # The fetcher takes no source name (`fetch(_source = nil)`); this is the
        # pipeline's name for the one bulk source it crawls — the register's
        # `docs.json`.
        sources "ogc"
        pubid_flavor :Ogc
        item_class Relaton::Ogc::Item
        display "OGC"
        source_url "https://raw.githubusercontent.com/opengeospatial/NamingAuthority/master/definitions/docs/docs.json"
        default_prefix "OGC"
        index_name "index-v2"
        derives_v1 true
        prune :guard

        # @param record [Record] the synthetic record of one declared source
        # @param ctx [Context]
        # @return [Object] whatever the flavor's fetcher answers
        def fetch(record, ctx)
          # `relaton` lazy-loads a flavor's fetcher: its processor requires the
          # file inside `fetch_data`, so nothing has loaded it by the time a
          # crawl gets here — and `relaton-fetch list`, which reads every
          # adapter's declarations, must not load ten crawlers to do it.
          require "relaton/ogc/data_fetcher"

          Relaton::Ogc::DataFetcher.fetch(record.raw["source"], **ctx.fetch_opts)
        end

        #
        # The legacy string-id rows, with the two guards the repository's own
        # `OgcIndexBuilder` applies, because both are the difference between a
        # red crawl and an index that is quietly short:
        #
        # * every document in `data/` must reach the index — one whose primary
        #   docidentifier cannot be read is the divergence behind
        #   metanorma/metanorma-pdfa#95, where a row named a data file the crawl
        #   had deleted and every lookup answered "not found";
        # * two rows may not share an id — the fetcher indexed through
        #   `Relaton::Index::Type#add_or_update`, which overwrites, so a plain
        #   walk of `data/` would publish duplicate rows that resolve to
        #   whichever file a client's scan reaches first.
        #
        # An id is the document's primary docidentifier **verbatim** (the corpus
        # holds `11-038R2` and `20-001r2 ` with a trailing space): the released
        # client searches for that string, and pubid's canonical form is a v2
        # concern that must not leak back into v1.
        #
        # @param ctx [Context]
        # @return [Array<Array(String, String)>]
        # @raise [Errors::IndexBuildError] a document yields no id, or two share one
        #
        def derive_v1_rows(ctx)
          found = ctx.store.paths.to_h do |path|
            [path, begin
              record_docid(path)
            rescue StandardError => e
              ctx.logger.warn("index-v1: cannot read the docidentifier of #{path}: " \
                              "#{e.class}: #{e.message}")
              nil
            end]
          end

          lost = found.select { |_path, id| id.to_s.empty? }.keys
          unless lost.empty?
            raise Errors::IndexBuildError,
                  "index-v1: #{lost.size} document(s) under data/ yielded no primary " \
                  "docidentifier, so the index would publish short of the corpus:\n" \
                  "#{lost.first(20).map { |p| "  #{p.delete_prefix("#{ctx.output_dir}/")}" }.join("\n")}"
          end

          rows = found.map { |path, id| [id, path.delete_prefix("#{ctx.output_dir}/")] }
          duplicates = rows.group_by(&:first).select { |_id, pairs| pairs.size > 1 }
          return rows if duplicates.empty?

          detail = duplicates.first(20).map { |id, pairs| "  #{id}: #{pairs.map(&:last).join(', ')}" }
          raise Errors::IndexBuildError,
                "index-v1: #{duplicates.size} duplicated id(s) under data/:\n#{detail.join("\n")}"
        end
      end
    end
  end
end

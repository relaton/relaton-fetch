# frozen_string_literal: true

require "fileutils"
require "rbconfig"
require "yaml"

module Relaton
  module Fetch
    module Adapters
      #
      # IHO — the International Hydrographic Organization's standards and
      # publications, as `relaton-data-iho` publishes them in one flat `data/`:
      # the S-series standards (S-4, S-100 and its separately published parts,
      # annexes, appendices and supplements; S-44, S-66 …), the bathymetric and
      # miscellaneous publications and the IHO resolutions — 223 records at the
      # 2026-12 census.
      #
      # An **index-only** dataset: the repository's `crawler.rb` crawls nothing
      # (its records are authored by the `generate_*.rb` scripts in the
      # repository, which stay there — the data is the organisation's, not a
      # catalogue walk's). What the repository publishes is a **tri-index**,
      # and this adapter owns all three:
      #
      #   index-v3  the pubid **v2** index (`pubid:iho:*`), built in-process
      #             over `data/` — the index the relaton IHO flavor reads
      #             (`Relaton::Iho::INDEXFILE`)
      #   index-v1  the legacy string index (`"DOCID EDITION"`)
      #   index-v2  the legacy flat pubid-**v1** hash (`{publisher: IHO, number:
      #             "1", type: "B", version: "5.0.0"}`)
      #
      # What `crawler.rb` does today, kept exactly:
      #
      #   rm index-v3*
      #   idx_v3 = Relaton::Index … file: "index-v3.yaml", pubid_class: ::Pubid::Iho::Identifier
      #   Dir['data/*.yaml'].each do |f|
      #     item = Relaton::Iho::Item.from_yaml …; ed = item.edition&.content
      #     pubid = item.docidentifier.find(&:primary).pubid
      #     slot = component_edition_slot(pubid)          # part/supplement/annex/appendix/volume
      #     ed && pubid ? (slot ? pubid.public_send("#{slot}=", ed) : pubid.edition = ed) : nil
      #     idx_v3.add_or_update pubid, f
      #   end
      #   idx_v3.save
      #   BUNDLE_GEMFILE=Gemfile.legacy bundle install --quiet
      #   BUNDLE_GEMFILE=Gemfile.legacy bundle exec ruby crawler_legacy.rb   # index-v1 + index-v2
      #
      # pubid-iho (pubid v1) defines the same `Pubid::Iho::Identifier` constant
      # as the unified pubid this gem runs on, so the legacy pair cannot be
      # built in-process: the repository's `crawler_legacy.rb` runs as a child
      # under `Gemfile.legacy` ({Context#run_subprocess}), writes both files,
      # and this adapter publishes `index-v2`'s artifacts from them (the rows
      # are pubid-v1 hashes no code here can deserialize) and hands the
      # `index-v1` rows back to the pipeline, which writes that index itself.
      #
      # The repository's `rm index-v3*` is not kept — the pipeline rebuilds the
      # index from scratch — and the child's own `rm index-v1* index-v2*` is
      # the child's. See docs/adapters/iho.md.
      #
      class Iho < Adapter
        dataset "iho"
        mode :index_only
        # The repository's crawler never fetches a record: it is an index
        # build and nothing else, so neither `prepare` nor `after_crawl` runs.
        crawl false
        pubid_flavor :Iho
        item_class Relaton::Iho::Item
        display "IHO"
        source_url "https://iho.int/"
        default_prefix "IHO"
        # The pubid v2 index — the one the flavor reads. `index-v2` is a legacy
        # pubid-v1 index this adapter publishes beside it.
        index_name "index-v3"
        derives_v1 true
        # Nothing is ever deleted: the records are the repository's own, not a
        # crawl's.
        prune :none

        # The legacy pair's builder, run as a child process from the output
        # root. Its name is part of the dataset's contract with its repository:
        # the file carries the pubid-v1 dependency set this gem must never load.
        LEGACY_SCRIPT = "crawler_legacy.rb".freeze
        LEGACY_GEMFILE = "Gemfile.legacy".freeze
        LEGACY_V1 = "index-v1.yaml".freeze
        LEGACY_V2 = "index-v2.yaml".freeze

        # The separately-publishable components whose records carry their own
        # edition (mirrors `Pubid::Iho::Builder::COMPONENT_EDITIONS`): a
        # component record is published on its own, so its edition lands on the
        # component's own edition attribute — the same slot parsing the printed
        # form (`S-100 Part 5 5.2.0`) produces, which is what consumer matching
        # compares against. Only a component-less record takes the base edition.
        COMPONENT_EDITION_SLOTS = Relaton::Shareable.deep_freeze(
          part: :part_edition,
          supplement: :supplement_edition,
          annex: :annex_edition,
          appendix: :appendix_edition,
          volume: :volume_edition,
        )

        #
        # The index key of a record: the parsed primary docidentifier with the
        # record's own `edition` placed on the edition slot its component
        # dictates.
        #
        # The printed designation never carries the edition (`S-100 Part 0`
        # with edition `5.2.0` is keyed `{number: "100", part: "0",
        # part_edition: "5.2.0"}`), so the parse alone is half the key — the
        # pipeline hands the parsed identifier in, and the record says the rest
        # (the `ecma` shape of this hook).
        #
        # A spec citation (`pubid.spec` — "S-4 Part B, Section 400") rides its
        # publication's base edition, never a component slot (pubid#691,
        # relaton-data-iho#55).
        #
        # @param pubid [Pubid::Iho::Identifier] the primary docidentifier, parsed
        # @param item [Object] the stored record
        # @return [Pubid::Iho::Identifier] the index key of the record
        #
        def index_pubid(pubid, item)
          edition = item.edition&.content
          return pubid unless edition

          slot = component_edition_slot(pubid)
          slot ? pubid.public_send(:"#{slot}=", edition) : pubid.edition = edition
          pubid
        end

        #
        # The legacy rows: `crawler_legacy.rb` builds `index-v1` and `index-v2`
        # under `Gemfile.legacy` (pubid v1 cannot load beside the v2 this gem
        # runs on). The child writes both files in the output root; this method
        # publishes `index-v2`'s artifacts from what the child wrote — its rows
        # are pubid-v1 hashes, which nothing here can deserialize — and hands
        # the `index-v1` rows to the pipeline, which writes `index-v1.yaml` (and
        # its zip) itself.
        #
        # The child's own first step removes a stale `index-v1*`/`index-v2*`;
        # the legacy `index-v2.yaml` is removed here too before the child runs,
        # so a child that writes nothing cannot leave yesterday's file to be
        # published as today's. A child that wrote `index-v2` but no `index-v1`
        # row has found nothing: it declines like any other empty legacy build,
        # and `index-v2` is removed rather than published half a pair.
        #
        # The rows are read back from the child's `index-v1.yaml`, in the
        # child's order; the pipeline rewrites the file from them — not a
        # redundant pass, it keeps one writer for the index's shape, and the
        # rewrite is byte-identical to what the child wrote.
        #
        # @param ctx [Context]
        # @return [Array<Array(String, String)>, nil] nil when the child wrote
        #   no row (declines, leaving a committed `index-v1.yaml` untouched)
        # @raise [Errors::Error] the child process failed
        #
        def derive_v1_rows(ctx)
          FileUtils.rm_f(ctx.stage_path(LEGACY_V2))
          run_legacy(ctx)
          rows = legacy_v1_rows(ctx)
          unless rows.empty?
            publish_legacy_v2(ctx)
            return rows
          end

          FileUtils.rm_f(ctx.stage_path(LEGACY_V2))
          nil
        end

        private

        #
        # Run the repository's legacy builder as a child process — with its own
        # bundle installed first, as the repository's crawler does (the main
        # bundle never carries pubid v1).
        #
        # @param ctx [Context]
        # @return [void]
        #
        def run_legacy(ctx)
          ctx.run_subprocess(%w[bundle install --quiet], gemfile: LEGACY_GEMFILE)
          ctx.run_subprocess(%w[bundle exec ruby crawler_legacy.rb], gemfile: LEGACY_GEMFILE)
        end

        # The `index-v1` rows the child wrote, as `[id, file]` pairs.
        #
        # @param ctx [Context]
        # @return [Array<Array(String, String)>]
        def legacy_v1_rows(ctx)
          path = ctx.stage_path(LEGACY_V1)
          return [] unless File.exist?(path)

          YAML.safe_load_file(path, permitted_classes: [Symbol, Date, Time])
              .filter_map { |row| [row[:id], row[:file]] if row[:id] && row[:file] }
        end

        #
        # Publish the child's `index-v2` — the pubid-v1 hash index — as the
        # pipeline publishes its own: yaml, zip and release manifest, all
        # staged. Its row count is read from the yaml (the rows are plain
        # `{publisher:, number:, type:, version:}` hashes).
        #
        # @param ctx [Context]
        # @return [void]
        def publish_legacy_v2(ctx)
          path = ctx.stage_path(LEGACY_V2)
          return unless File.exist?(path)

          rows = YAML.safe_load_file(path, permitted_classes: [Symbol, Date, Time])
          return unless rows.is_a?(Array) && rows.any?

          IndexBuilder.new(self, ctx).publish(path, count: rows.size).each { |p| ctx.stage(p) }
        end

        # The component-edition slot a record's identifier names, or nil for a
        # component-less record (the base edition) or a spec citation (the
        # citation rides its publication's base edition).
        #
        # @param pubid [Pubid::Iho::Identifier]
        # @return [Symbol, nil]
        def component_edition_slot(pubid)
          return if pubid.spec

          COMPONENT_EDITION_SLOTS.find { |component, _| pubid.public_send(component) }&.last
        end
      end
    end
  end
end

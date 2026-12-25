# frozen_string_literal: true

require "digest"
require "json"
require "zip"

module Relaton
  module Fetch
    #
    # Builds the machine index a data repository publishes, from the records a
    # crawl just wrote:
    #
    #   index-v2.yaml          the rows (`{id: <pubid hash>, file: data/x.yaml}`),
    #                          built through `Relaton::Index` with the adapter's
    #                          declared `pubid_class`
    #   index-v2.zip           the artifact a consumer downloads
    #   index-v2.release.json  the release manifest — content address, row
    #                          count, when, from which revision
    #   index-v1.yaml/.zip     the legacy string-id index, when the adapter
    #                          declares `derives_v1`
    #
    # The manifest mirrors the step relaton/support's shared crawler workflow
    # performs, so a repo produced by `relaton-fetch` and one produced by a
    # data repo's own crawler carry the same record beside the same artifact.
    #
    # One rule the data-repository format is emphatic about, and this class
    # keeps: **an id the pubid class cannot parse is warned about and listed,
    # never fatal.** The record stays in `data/`, unindexed — but a build that
    # could not write an index at all raises {IndexBuildError}, because then
    # there is no publishable artifact.
    #
    class IndexBuilder
      # The release manifest's schema version, and the artifact it describes.
      MANIFEST_VERSION = 1

      # The legacy string-id index's base name, without extension.
      V1_NAME = "index-v1"

      # @return [Array<Hash>] the records that stayed out of an index — the
      #   ones this builder skipped, and the ones the adapter's own legacy-row
      #   derivation could not read (both are listed in the crawl report)
      def unindexed
        @unindexed | ctx.telemetry.list(:unindexed)
      end

      # @return [Integer] rows written to the structured index
      attr_reader :count

      # @return [Adapter] the adapter whose dataset is indexed
      attr_reader :adapter

      # @return [Context] the run this build belongs to
      attr_reader :ctx

      # @param adapter [Adapter]
      # @param ctx [Context]
      def initialize(adapter, ctx)
        @adapter = adapter
        @ctx = ctx
        @unindexed = []
        @count = 0
      end

      #
      # Build everything the run publishes.
      #
      # @return [self]
      # @raise [IndexBuildError] no index could be written
      #
      def build
        # A committed `index-v1.yaml` is never deleted: a dataset that froze its
        # v1 (cie, itu-r, nist, ids) declares `derives_v1 false` and this build
        # touches only the index the adapter names.
        raise Errors::IndexBuildError, "#{adapter.class} declares no index_name" unless ctx.index_name

        build_structured
        zip(ctx.index_path)
        write_manifest
        build_v1 if adapter.class.settings[:derives_v1]
        self
      end

      # @return [Relaton::Index::Type] the structured index, built and saved
      def build_structured
        index = Relaton::Index.find_or_create(
          adapter.dataset, file: ctx.index_path, pubid_class: adapter.class.pubid_class
        )
        index.remove_all
        # The adapter names the records (data/, plus a curated static tree where
        # the dataset keeps one) and their order: a dataset whose static and
        # crawled records can name one document indexes the loser first, because
        # `add_or_update` replaces the row of an equal key.
        adapter.index_paths(ctx).each { |path| add_record(index, path) }
        index.save
        # The rows the index actually holds: one per indexed record, plus the
        # alias rows a dataset publishes (wmo indexes a report under each of its
        # series spellings), which is the count the release manifest records.
        @count = index.index.size
        close(index)
        index
      rescue Errors::IndexBuildError
        raise
      rescue StandardError => e
        raise Errors::IndexBuildError, "cannot build #{ctx.index_path}: #{e.message}"
      end

      # The legacy string-id index, from the rows the adapter derives.
      #
      # A derivation that answers `nil` **declines**, and nothing is written:
      # that is how three data repositories' own helpers already behave (ecma
      # derives v1 from the v2 the fetch just wrote and declines when there is
      # none; jis and xsf decline on an empty corpus), and it exists so a
      # failed crawl cannot replace a published `index-v1.yaml` with an empty
      # one. An adapter that wants the run to *fail* instead says so in
      # `validate_corpus`.
      #
      # @return [String, nil] the yaml path written, nil when the adapter
      #   declined
      # @raise [Errors::IndexBuildError] the derivation or the write failed
      #
      def build_v1
        rows = adapter.derive_v1_rows(ctx)
        if rows.nil?
          ctx.telemetry.warn("#{V1_NAME} not written: #{adapter.class} declined " \
                             "to derive it, so a committed copy is left untouched")
          return nil
        end

        path = File.join(ctx.output_dir, "#{V1_NAME}.yaml")
        index = Relaton::Index.find_or_create(adapter.dataset, file: path)
        index.remove_all
        rows.each { |printed, file| index.add_or_update(printed, file) }
        index.save
        close(index)
        zip(path)
      rescue Errors::IndexBuildError
        raise
      rescue StandardError => e
        raise Errors::IndexBuildError, "cannot build #{V1_NAME}: #{e.message}"
      end

      # Zip an index yaml into its sibling `.zip`, from scratch (a stale zip is
      # removed first, so re-running never raises a duplicate entry). The
      # archive stores the yaml at its bare basename — the layout the relaton
      # consumer expects.
      #
      # @param yaml_path [String]
      # @return [String] the zip path
      #
      def zip(yaml_path)
        zip_path = yaml_path.sub(/\.yaml\z/, ".zip")
        File.delete(zip_path) if File.exist?(zip_path)
        Zip::File.open(zip_path, create: true) do |archive|
          archive.add(File.basename(yaml_path), yaml_path)
        end
        zip_path
      end

      #
      # The release manifest beside the zip: what it is, how big, how many
      # rows, when it was built and from which revision.
      #
      # @return [Hash] the manifest as it was written
      #
      def manifest
        manifest_for(ctx.index_name, ctx.index_zip_path, @count)
      end

      # @return [String] the manifest path written
      def write_manifest
        ctx.store.write_file(ctx.release_manifest_path, JSON.pretty_generate(manifest) + "\n")
      end

      #
      # Publish an index file the run produced some other way: the sibling
      # `.zip` and the release manifest, in the shape {#build} publishes the
      # adapter's own index, so a consumer sees the same three artifacts
      # whichever process wrote the rows.
      #
      # This is for a legacy index a **child process** writes in a shape this
      # process cannot even deserialize (iho's `index-v2`, whose rows are pubid
      # **v1** hashes): the rows are the child's, the artifacts are the
      # pipeline's. The caller stages the three paths.
      #
      # @param yaml_path [String] the index yaml, already written
      # @param count [Integer] the rows it holds
      # @return [Array<String>] the yaml, its zip and its release manifest
      #
      def publish(yaml_path, count:)
        zip_path = zip(yaml_path)
        manifest_path = zip_path.sub(/\.zip\z/, ".release.json")
        ctx.store.write_file(manifest_path,
                             JSON.pretty_generate(manifest_for(File.basename(yaml_path, ".yaml"),
                                                               zip_path, count)) + "\n")
        [yaml_path, zip_path, manifest_path]
      end

      private

      # @param index [String] the index's base name
      # @param zip_path [String] the artifact the manifest describes
      # @param count [Integer] the rows it holds
      # @return [Hash] the manifest
      def manifest_for(index, zip_path, count)
        {
          "version" => MANIFEST_VERSION,
          "index" => index,
          "sha256" => Digest::SHA256.file(zip_path).hexdigest,
          "bytes" => File.size(zip_path),
          "count" => count,
          "generated" => Time.now.utc.iso8601,
          "source_revision" => ctx.source_revision,
          "run_id" => ctx.run_id,
          "repository" => ctx.repository,
        }
      end

      def add_record(index, path)
        item = adapter.class.resolved_item_class.from_yaml(File.read(path, encoding: "UTF-8"))
        docid = item.docidentifier.find(&:primary) || item.docidentifier.first
        return skip(path, item.id, "no docidentifier") unless docid

        add_pubid(index, docid.content.to_s, path, item)
        add_aliases(index, item, path)
      rescue StandardError => e
        skip(path, nil, e.message)
      end

      # The extra rows a record is also reachable under (w3c's legacy shape is
      # a v1 concern; this is the structured index's alias rows — WMO's GAW
      # reports, which a client may look up by either series spelling). An
      # alias the adapter could not parse never reaches this far.
      def add_aliases(index, item, path)
        rel = path.delete_prefix("#{ctx.output_dir}/")
        adapter.index_aliases(item).each { |id| index.add_or_update(id, rel) }
      rescue StandardError => e
        ctx.telemetry.warn("cannot index an alias of #{rel}: #{e.message}")
      end

      # A docid pubid cannot read is warned about and left out of the index,
      # not fatal: the record stays in data/, unindexed, never lost.
      #
      # The parse goes through the adapter, because a dataset whose designations
      # span grammars decides per designation which one reads it (niso) while
      # everything here stays flavor-agnostic. So does the key the row is filed
      # under: a record whose printed id omits a component the record carries
      # (ECMA's edition and volume) gets it back from {Adapter#index_pubid},
      # which is the same key the flavor's own fetcher writes — a rebuild from
      # the printed ids alone files every edition of one number under a single
      # row.
      def add_pubid(index, printed, path, item)
        pubid = adapter.parse_pubid(printed)
        return skip(path, printed, "no pubid class is declared") unless pubid

        index.add_or_update adapter.index_pubid(pubid, item),
                            path.delete_prefix("#{ctx.output_dir}/")
      rescue StandardError => e
        skip(path, printed, e.message)
      end

      def skip(path, printed, message)
        rel = path.delete_prefix("#{ctx.output_dir}/")
        @unindexed << { "file" => rel, "id" => printed.to_s, "error" => message }
        ctx.telemetry.record(:unindexed, @unindexed.last)
        ctx.telemetry.warn("cannot index #{rel} (#{printed}): #{message}")
      end

      # The Index pool is process-wide (per Ractor): a built index is closed so
      # a second run in the same process starts from an empty one.
      def close(index)
        Relaton::Index.close(adapter.dataset)
        index.remove_all
      end
    end
  end
end

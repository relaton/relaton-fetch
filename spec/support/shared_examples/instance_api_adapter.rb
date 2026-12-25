# frozen_string_literal: true

require "fileutils"
require "json"
require "zip"

#
# The contract of a passthrough adapter whose flavor fetcher is driven through
# its **instance API** — a dataset that declares no `sources` (itu: one
# `DataFetcher` instance, `index_files` / `fetch_publications` /
# `fetch_recommendations`, then `index.save`). The counterpart of "a relaton-fetch
# passthrough adapter" / "a relaton-fetch passthrough crawl pipeline" for the
# shape where the unit of bulk work is the whole crawl rather than one
# `fetch(source)` call: the same assertions about the output repository, with
# the call it checks being the harvest sequence instead of one source string.
#
# Included the same way, and chosen by the adapter's declarations:
#
#   it_behaves_like "a relaton-fetch adapter" do
#     let(:adapter_class)     { described_class }
#     let(:flavor_fetcher)    { Relaton::Itu::DataFetcher }
#     let(:instance_sources)  { { "fetch_publications" => r, "fetch_recommendations" => t } }
#     let(:harvest_sequence)  { %w[fetch_publications fetch_recommendations] }
#   end
#
RSpec.shared_examples "a relaton-fetch instance-API adapter" do
  include_context "an instance-API source"

  let(:ctx) { build_context(adapter) }

  describe "#enumerate" do
    it "declares no sources, and yields ONE synthetic record for the whole bulk crawl" do
      expect(adapter_class.settings[:sources]).to be_empty

      records = adapter.enumerate(ctx)

      expect(records.size).to eq(1)
      expect(records.first).to be_a(Relaton::Fetch::Record)
      expect(records.first.printed_id).to eq(adapter.dataset)
      expect(records.first.raw).to include("source" => adapter.dataset)
      expect(records.first.url).to eq(adapter_class.settings[:source_url])
    end
  end

  describe "#fetch" do
    let(:record) { adapter.enumerate(ctx).first }

    it "builds one flavor fetcher instance, over data/ in the record format" do
      adapter.fetch(record, ctx)

      expect(instance_fetchers.size).to eq(1)
      expect(File.expand_path(instance_fetchers.first.output, ctx.output_dir)).to eq(ctx.store.dir)
      expect(instance_fetchers.first.format).to eq("yaml")
    end

    it "drives it through the dataset's harvest sequence, once each, in order" do
      adapter.fetch(record, ctx)

      expect(instance_calls.map(&:method)).to eq(harvest_sequence)
    end

    it "saves the fetcher's own index into the output root" do
      adapter.fetch(record, ctx)

      expect(File.exist?(ctx.index_path)).to be(true)
    end

    it "writes the harvest's records into data/, and nothing beside them" do
      adapter.fetch(record, ctx)

      expect(Dir.children(ctx.store.dir).sort).to eq(source_records.map { |path| File.basename(path) }.sort)
      expect(Dir.children(output_root).sort).to eq(["data", File.basename(ctx.index_path)])
    end
  end
end

#
# The output contract of an instance-API crawl. The same repository, index and
# artifact assertions as the passthrough half, with the counts read from the
# harvest calls: one bulk unit, one fetcher instance, the files it wrote.
#
# The corpus and the flags, which the adapter spec declares:
#
#   let(:written_ids)    { %w[ITU-R BT.1117-0 …] }     every record's printed id
#   let(:unparseable_id) { nil }                        or the one the grammar cannot read
#   let(:crawl_options)  { {} }
#
RSpec.shared_examples "a relaton-fetch instance-API crawl pipeline" do
  include_context "an instance-API source"

  let(:ctx) { build_context(adapter, crawl_options) }
  let(:indexed_ids) { written_ids - [unparseable_id].compact }

  refuses_empty_corpus = described_class.is_a?(Class) &&
                         described_class < Relaton::Fetch::Adapter &&
                         described_class.instance_method(:validate_corpus).owner !=
                         Relaton::Fetch::Adapter

  describe "the output repository" do
    it "writes the records the harvest produced under data/" do
      crawl

      expect(data_files.size).to eq(written_ids.size)
      written_ids.each do |printed|
        expect(data_files.any? { |p| File.read(p).include?(printed) })
          .to be(true), "no record under data/ carries #{printed}"
      end
    end

    it "keeps the repository root to the index and the run's own artifacts" do
      crawl

      root_yamls = Dir.children(output_root).grep(/\.yaml\z/).sort
      expected = Array(adapter.index_name).map { |name| "#{name}.yaml" }
      expected << "index-v1.yaml" if adapter_class.settings[:derives_v1]
      expect(root_yamls).to eq(expected.sort)
      expect(File.exist?(File.join(output_root, "provenance.json"))).to be(true)
    end

    it "writes the index yaml, its zip and the release manifest" do
      crawl

      index = File.join(output_root, "#{adapter.index_name}.yaml")
      expect(File.exist?(index)).to be(true)
      expect(File.exist?(index.sub(/\.yaml\z/, ".zip"))).to be(true)
      manifest = read_json(index.sub(/\.yaml\z/, ".release.json"))
      expect(manifest).to include(
        "version", "index", "sha256", "bytes", "count", "generated",
        "source_revision", "run_id", "repository",
      )
      expect(manifest["count"]).to eq(indexed_ids.size)
      expect(manifest["repository"]).to eq("relaton/relaton-data-#{adapter.dataset}")
    end

    it "writes provenance.json with the crawl's identity" do
      crawl

      provenance = read_json(File.join(output_root, "provenance.json"))
      expect(provenance).to include(
        "repository" => "relaton/relaton-data-#{adapter.dataset}",
        "workflow" => "Crawl",
        "run_id" => "424242",
        "run_attempt" => "1",
        "source_revision" => "cafebabe",
      )
      expect(provenance["crawled_at"]).to match(/\A\d{4}-\d{2}-\d{2}T/)
      expect(provenance["crawler"]).to include("relaton-fetch #{adapter.dataset}")
    end

    it "writes crawl-report.json with the run's counts" do
      crawl

      expect(report["counts"]).to include(
        "records_seen" => 1,
        "sources_fetched" => 1,
        # What the harvest wrote — counted from the data/ snapshot around the
        # one bulk unit, which for a harvest whose two halves write disjoint
        # records is the corpus size.
        "files_written" => instance_calls.sum(&:records_written),
        "records_failed" => 0,
        "records_unindexed" => unparseable_id ? 1 : 0,
      )
      expect(report["upstream_errors"]).to be_empty
    end

    it "lists every path it produced in the stage file" do
      crawl

      staged = File.readlines(File.join(output_root, ".relaton-fetch-stage.txt"))
                   .map(&:strip)
      expect(staged).to include("#{adapter.index_name}.yaml", "#{adapter.index_name}.zip",
                                "provenance.json", "crawl-report.json")
      expect(staged).to include(*data_files.map { |p| p.delete_prefix("#{output_root}/") })
    end

    it "writes nothing outside the output directory" do
      Dir.mktmpdir do |cwd|
        before = Dir.children(cwd)
        Dir.chdir(cwd) { crawl }
        expect(Dir.children(cwd) - before).to be_empty
      end
      expect(output_files).not_to be_empty
    end

    it "leaves no temporary file behind" do
      crawl

      expect(output_files.grep(/\.tmp\z/)).to be_empty
    end
  end

  describe "the index" do
    it "holds one row per indexed document, keyed by the structured id" do
      crawl

      rows = YAML.safe_load_file(File.join(output_root, "#{adapter.index_name}.yaml"),
                                 permitted_classes: [Date, Symbol])
      expect(rows).to be_a(Array)
      expect(rows.size).to eq(indexed_ids.size)
      rows.each do |row|
        expect(row.keys.sort).to eq(%i[file id])
        expect(row[:id]).to be_a(Hash)
        expect(row[:id]["_type"].to_s).to start_with("pubid:")
        expect(row[:file]).to start_with("data/")
      end
    end

    it "zips the yaml under its own base name" do
      crawl

      zip_path = File.join(output_root, "#{adapter.index_name}.zip")
      names = Zip::File.open(zip_path) { |archive| archive.entries.map(&:name) }
      expect(names).to eq(["#{adapter.index_name}.yaml"])
    end

    it "lists a document whose id the pubid class cannot parse, and keeps it" do
      skip "the fixture corpus has no unparseable id" unless unparseable_id

      crawl

      slug = Relaton::Fetch::Adapter.slug_for(unparseable_id)
      expect(report["lists"]["unindexed"].first).to include(
        "id" => unparseable_id,
        "file" => "data/#{slug}.yaml",
      )
      expect(File.exist?(File.join(output_root, "data", "#{slug}.yaml"))).to be(true)
    end

    # Exactly one of these three applies, and which one is a declaration — so it
    # is decided here rather than skipped per adapter.
    if described_class.settings[:derives_v1]
      it "derives the legacy index, one row per record's printed designation" do
        crawl

        rows = YAML.safe_load_file(File.join(output_root, "index-v1.yaml"),
                                   permitted_classes: [Date, Symbol])
        expect(rows.map { |row| legacy_row_id_of(row) }).to contain_exactly(*expected_legacy_row_ids)
        expect(File.exist?(File.join(output_root, "index-v1.zip"))).to be(true)
      end
    elsif described_class.settings[:index_name] == Relaton::Fetch::IndexBuilder::V1_NAME
      it "publishes its structured index AS index-v1, and no legacy sibling" do
        crawl

        rows = YAML.safe_load_file(File.join(output_root, "index-v1.yaml"),
                                   permitted_classes: [Date, Symbol])
        expect(rows.size).to eq(indexed_ids.size)
        rows.each do |row|
          expect(row[:id]).to be_a(Hash)
          expect(row[:id]["_type"].to_s).to start_with("pubid:")
          expect(row[:file]).to start_with("data/")
        end
        expect(File.exist?(File.join(output_root, "index-v1.zip"))).to be(true)
        expect(Dir[File.join(output_root, "index-v2.*")]).to be_empty
      end
    else
      it "leaves a committed index-v1 untouched, because it derives none" do
        committed = File.join(output_root, "index-v1.yaml")
        File.write(committed, "---\n- :id: FROZEN ROW\n  :file: data/frozen.yaml\n")

        crawl

        expect(File.read(committed)).to eq("---\n- :id: FROZEN ROW\n  :file: data/frozen.yaml\n")
        expect(File.exist?(File.join(output_root, "index-v1.zip"))).to be(false)
      end
    end
  end

  describe "--dry-run" do
    it "writes nothing at all, and builds no fetcher" do
      ctx = crawl(dry_run: true)

      expect(output_files).to be_empty
      expect(instance_fetchers).to be_empty
      expect(ctx.telemetry.count(:records_seen)).to eq(1)
      expect(log_io.string).to include("fetching in bulk")
    end
  end

  describe "--no-index" do
    it "writes the records, and none of the pipeline's index artifacts" do
      # The flavor fetcher's own `index.save` is the fetcher's business (the
      # repository published that file); what `--no-index` stops is the
      # pipeline's build — the rows it rebuilds, the zip, the manifest.
      crawl(no_index: true)

      expect(data_files.size).to eq(written_ids.size)
      expect(Dir[File.join(output_root, "index-v*.{zip,release.json}")]).to be_empty
      expect(report["counts"]["records_unindexed"]).to eq(0)
    end
  end

  describe "--no-prune" do
    it "deletes nothing: the harvest owns what it writes, and the pipeline prunes none" do
      crawl(prune: false)

      expect(report["counts"]["records_pruned"]).to eq(0)
    end
  end

  if refuses_empty_corpus
    it "refuses an empty corpus before the pipeline publishes anything" do
      stand_in_instance_for(flavor_fetcher, instance_sources.transform_values { [] })

      expect { crawl }.to raise_error(Relaton::Fetch::Errors::ValidationError)
      # The flavor fetcher's own `index.save` may have run inside `fetch`; what
      # must not exist is anything the pipeline builds from an empty corpus.
      expect(Dir[File.join(output_root, "index-v*.{zip,release.json}")]).to be_empty
      if File.exist?(File.join(output_root, "index-v2.yaml"))
        expect(YAML.safe_load_file(File.join(output_root, "index-v2.yaml"))).to be_empty
      end
    end
  end
end

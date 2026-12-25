# frozen_string_literal: true

require "fileutils"
require "json"

#
# The contract of a **raw-data** adapter: a dataset that is not a Relaton
# dataset at all — no pubid flavor, no flavor model, no index, no record. The
# one such source in the fleet is `rawdata-bipm-metrologia` (BIPM's Metrologia
# JATS archive: a tarball, an MD5, nested zips extracted under `data/`).
#
# The adapter declares `pubid_flavor` not at all, no `item_class` (there is no
# `Relaton::<Flavor>::Item` to round-trip through), no `index_name` and no
# `derives_v1`; it is `:passthrough` with **no sources** (the instance-API
# shape: one bulk unit — the whole download and extraction — in `fetch`).
#
# Included with:
#
#   it_behaves_like "a relaton-fetch adapter"      # dispatches here by declaration
#   it_behaves_like "a relaton-fetch crawl pipeline"
#
RSpec.shared_examples "a relaton-fetch raw-data adapter" do
  let(:adapter) { adapter_class.new }
  let(:ctx) { build_context(adapter) }

  it "declares no pubid flavor, no model and no index: it publishes raw files, not records" do
    expect(adapter_class.settings[:pubid_flavor]).to be_nil
    expect(adapter_class.pubid_class).to be_nil
    expect(adapter_class.resolved_item_class).to be_nil
    expect(adapter_class.settings[:index_name]).to be_nil
    expect(adapter_class.settings[:derives_v1]).to be(false)
  end

  it "is a passthrough that declares no sources: the bulk unit is the whole extract" do
    expect(adapter_class.settings[:mode]).to eq(:passthrough)
    expect(adapter_class.settings[:sources]).to be_empty
    expect(adapter_class.crawls?).to be(true)
  end

  describe "#enumerate" do
    it "yields ONE synthetic record for the whole bulk crawl, named after the dataset" do
      records = adapter.enumerate(ctx)

      expect(records.size).to eq(1)
      expect(records.first.printed_id).to eq(adapter.dataset)
      expect(records.first.raw).to include("source" => adapter.dataset)
    end
  end
end

#
# The output contract of a raw-data crawl: the extracted files under `data/`,
# nothing else — no index, no release manifest, no tombstones — and the run's
# own provenance, report and stage file. The corpus the spec declares:
#
#   let(:written_files) { ["data/a/one.xml", "data/b/two.xml"] }  the extract's files
#   let(:written_count) { written_files.size }                    what the report counts
#
RSpec.shared_examples "a relaton-fetch raw-data crawl pipeline" do
  let(:adapter_class) { described_class }

  def crawl(**overrides)
    ctx = build_context(adapter_class.new, crawl_options.merge(overrides))
    ctx.adapter.run(ctx)
    ctx
  end

  def report
    JSON.parse(File.read(File.join(output_root, "crawl-report.json")))
  end

  describe "the output repository" do
    it "writes the extracted files under data/, and nothing else" do
      crawl

      expect(Dir[File.join(output_root, "data", "**/*")]
               .select { |p| File.file?(p) }
               .map { |p| p.delete_prefix("#{output_root}/") }).to match_array(written_files)
    end

    it "publishes no index and no legacy sibling" do
      crawl

      expect(Dir[File.join(output_root, "index-v*")]).to be_empty
      expect(Dir[File.join(output_root, "*.release.json")]).to be_empty
      expect(File.exist?(File.join(output_root, "tombstones.yaml"))).to be(false)
    end

    it "writes provenance.json with the run's identity" do
      crawl

      provenance = JSON.parse(File.read(File.join(output_root, "provenance.json")))
      expect(provenance).to include(
        "repository" => "relaton/relaton-data-#{adapter_class.settings[:dataset]}",
        "workflow" => "Crawl",
        "run_id" => "424242",
        "run_attempt" => "1",
        "source_revision" => "cafebabe",
      )
      expect(provenance["crawler"]).to include("relaton-fetch #{adapter_class.settings[:dataset]}")
    end

    it "writes crawl-report.json with the run's counts: one bulk unit, the files it wrote" do
      crawl

      expect(report["counts"]).to include(
        "records_seen" => 1,
        "sources_fetched" => 1,
        "files_written" => written_count,
        "records_written" => 0,
        "records_failed" => 0,
      )
      expect(report["upstream_errors"]).to be_empty
    end

    it "lists the run's own artifacts in the stage file, and no extracted file" do
      crawl

      staged = File.readlines(File.join(output_root, ".relaton-fetch-stage.txt")).map(&:strip)
      expect(staged).to include("provenance.json", "crawl-report.json")
      expect(staged.grep(%r{\Adata/})).to be_empty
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

  describe "--dry-run" do
    it "writes nothing at all and runs no fetch" do
      ctx = crawl(dry_run: true)

      expect(output_files).to be_empty
      expect(ctx.telemetry.count(:records_seen)).to eq(1)
      expect(log_io.string).to include("fetching in bulk")
    end
  end

  describe "--no-index" do
    it "writes the extracted files, and no index artifact either way" do
      crawl(no_index: true)

      expect(Dir[File.join(output_root, "data", "**/*")].select { |p| File.file?(p) }).not_to be_empty
      expect(Dir[File.join(output_root, "index-v*")]).to be_empty
    end
  end

  describe "--no-prune" do
    it "deletes nothing" do
      ctx = crawl(prune: false)

      expect(report["counts"]["records_pruned"]).to eq(0)
      expect(ctx.telemetry.count(:records_pruned)).to eq(0)
    end
  end
end

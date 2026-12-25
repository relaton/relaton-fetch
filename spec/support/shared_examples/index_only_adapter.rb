# frozen_string_literal: true

require "fileutils"

#
# The contract of an `:index_only` adapter, in the two groups every adapter
# includes. An index-only dataset crawls nothing by design: its record crawl is
# a separate tool the data repository keeps (`exe/easc-fetch`,
# `exe/gost-fetch`, …), and what the run owns is the index over `data/` — see
# docs/data-repo-contract.md, "Index-only datasets".
#
# Included with:
#
#   it_behaves_like "a relaton-fetch adapter" do
#     let(:fixture_dir)     { File.expand_path("../fixtures/easc/records", __dir__) }
#     let(:written_ids)     { %w[ПМГ 02-2008 …] }   # every fixture record's printed id
#     let(:unparseable_id)  { nil }                   # or the one the grammar cannot read
#   end
#
# The corpus is the published corpus's own records under
# `spec/fixtures/<dataset>/records/`; the pipeline group seeds `data/` from
# them before the run, exactly as the separate crawl tool would have left it.
#
RSpec.shared_examples "a relaton-fetch index-only adapter" do
  describe "#enumerate" do
    it "yields nothing, by design: the crawl is a separate tool" do
      expect(adapter.enumerate(ctx)).to be_empty
    end
  end

  describe "#fetch" do
    it "is never called" do
      expect { adapter.fetch(Relaton::Fetch::Record.new(id: "x"), ctx) }
        .to raise_error(NotImplementedError)
    end
  end
end

#
# The output contract of an `:index_only` crawl: the records on disk are left
# exactly as they were, and the run publishes the index (and its legacy
# sibling when the adapter declares one) over them.
#
RSpec.shared_examples "a relaton-fetch index-only crawl pipeline" do
  def crawl(**overrides)
    ctx = build_context(adapter_class.new, overrides)
    ctx.adapter.run(ctx)
    ctx
  end

  def data_files
    Dir[File.join(output_root, "data", "*.yaml")].sort
  end

  def report
    JSON.parse(File.read(File.join(output_root, "crawl-report.json")))
  end

  def legacy_row_id_of(row)
    id = row[:id]
    return id unless id.is_a?(Hash)

    id[:id] || id["id"] || id
  end

  # `expected_legacy_row_ids` is the pipeline group's (written_ids mapped
  # through `Adapter#legacy_row_id_for`), not redefined here: an index-only
  # adapter whose legacy rows are a child process's (iho) overrides it in its
  # own `it_behaves_like "a relaton-fetch crawl pipeline"` block, and a
  # redefinition in this group would shadow that override.

  before do
    FileUtils.mkdir_p(File.join(output_root, "data"))
    Dir[File.join(fixture_dir, "*.yaml")].sort.each do |path|
      FileUtils.cp(path, File.join(output_root, "data"))
    end
  end

  let(:indexed_ids) { written_ids - [unparseable_id].compact }

  describe "the output repository" do
    it "leaves every record under data/ exactly as the crawl tool left it" do
      before = data_files.to_h { |path| [path, File.read(path, encoding: "UTF-8")] }

      ctx = crawl

      expect(data_files.to_h { |path| [path, File.read(path, encoding: "UTF-8")] }).to eq(before)
      expect(ctx.telemetry.count(:records_seen)).to eq(0)
      expect(ctx.telemetry.count(:records_written)).to eq(0)
    end

    it "writes the index yaml, its zip and the release manifest" do
      crawl

      index = File.join(output_root, "#{adapter.index_name}.yaml")
      expect(File.exist?(index)).to be(true)
      expect(File.exist?(index.sub(/\.yaml\z/, ".zip"))).to be(true)
      manifest = JSON.parse(File.read(index.sub(/\.yaml\z/, ".release.json")))
      expect(manifest).to include(
        "version", "index", "sha256", "bytes", "count", "generated",
        "source_revision", "run_id", "repository",
      )
      expect(manifest["count"]).to eq(indexed_ids.size)
      expect(manifest["repository"]).to eq("relaton/relaton-data-#{adapter.dataset}")
    end

    it "writes provenance.json with the run's identity" do
      crawl

      provenance = JSON.parse(File.read(File.join(output_root, "provenance.json")))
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
        "records_seen" => 0,
        "records_written" => 0,
        "records_failed" => 0,
        "records_pruned" => 0,
        "prune_refused" => 0,
        "records_unindexed" => unparseable_id ? 1 : 0,
      )
      expect(report["upstream_errors"]).to be_empty
      expect(report["lists"]["failed"]).to be_empty
    end

    it "lists every path it produced in the stage file, and no record" do
      crawl

      staged = File.readlines(File.join(output_root, ".relaton-fetch-stage.txt")).map(&:strip)
      expect(staged).to include("#{adapter.index_name}.yaml", "#{adapter.index_name}.zip",
                                "provenance.json", "crawl-report.json")
      expect(staged).to include("index-v1.yaml", "index-v1.zip") if adapter_class.settings[:derives_v1]
      # The run wrote no record: the data repository's crawl tool did, and the
      # shared workflow stages `data/` its own way.
      expect(staged.grep(%r{\Adata/})).to be_empty
    end

    it "writes nothing outside the output directory" do
      Dir.mktmpdir do |cwd|
        before = Dir.children(cwd)
        Dir.chdir(cwd) { crawl }
        expect(Dir.children(cwd) - before).to be_empty
      end
      expect(data_files).not_to be_empty
    end

    it "leaves no temporary file behind" do
      crawl

      expect(output_files.grep(/\.tmp\z/)).to be_empty
    end
  end

  describe "the index" do
    it "holds one row per record, keyed by the structured id" do
      crawl

      rows = YAML.safe_load_file(File.join(output_root, "#{adapter.index_name}.yaml"),
                                 permitted_classes: [Date, Symbol])
      expect(rows.size).to eq(indexed_ids.size)
      rows.each do |row|
        expect(File.exist?(File.join(output_root, row[:file]))).to be(true), row[:file]
      end
      rows.each do |row|
        expect(row.keys.sort).to eq(%i[file id])
        expect(row[:id]).to be_a(Hash)
        expect(row[:id]["_type"].to_s).to start_with("pubid:")
      end
    end

    it "zips the yaml under its own base name" do
      crawl

      names = Zip::File.open(File.join(output_root, "#{adapter.index_name}.zip")) do |archive|
        archive.entries.map(&:name)
      end
      expect(names).to eq(["#{adapter.index_name}.yaml"])
    end

    it "lists a record whose id the pubid class cannot parse, and keeps it" do
      skip "the fixture corpus has no unparseable id" unless unparseable_id

      crawl

      slug = Relaton::Fetch::Adapter.slug_for(unparseable_id)
      expect(report["lists"]["unindexed"].first).to include(
        "id" => unparseable_id,
        "file" => "data/#{slug}.yaml",
      )
      expect(File.exist?(File.join(output_root, "data", "#{slug}.yaml"))).to be(true)
    end

    # Exactly one of these two applies, and which one is a declaration — read
    # from the class under spec, as everywhere else in these groups.
    if described_class.is_a?(Class) && described_class < Relaton::Fetch::Adapter &&
       described_class.settings[:derives_v1]
      it "derives the legacy index, one row per record's printed designation" do
        crawl

        rows = YAML.safe_load_file(File.join(output_root, "index-v1.yaml"),
                                   permitted_classes: [Date, Symbol])
        expect(rows.map { |row| legacy_row_id_of(row) }).to contain_exactly(*expected_legacy_row_ids)
        expect(File.exist?(File.join(output_root, "index-v1.zip"))).to be(true)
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

  # The rows the repository's own indexer published for the fixture records,
  # pinned under spec/fixtures/<dataset>/published-rows.yml: the port must write
  # the same rows, whichever module builds them now.
  describe "parity with the repository's own indexer" do
    let(:published_rows) { File.join(File.dirname(fixture_dir), "published-rows.yml") }

    it "writes the rows the repository published for the fixture records" do
      skip "no published rows are pinned for this dataset" unless File.exist?(published_rows)

      crawl

      published = YAML.safe_load_file(published_rows, permitted_classes: [Date, Symbol])
      built_v2 = YAML.safe_load_file(File.join(output_root, "index-v2.yaml"),
                                     permitted_classes: [Date, Symbol])
      built_v1 = YAML.safe_load_file(File.join(output_root, "index-v1.yaml"),
                                     permitted_classes: [Date, Symbol])
      published["v2"].each do |row|
        built = built_v2.find { |r| r[:file] == row["file"] }
        expect(built[:id].transform_keys(&:to_s)).to eq(row["id"]), row["file"]
      end
      published["v1"].each do |row|
        built = built_v1.find { |r| r[:file] == row["file"] }
        expect(built[:id]).to eq(row["id"]), row["file"]
      end
      expect(built_v2.size).to eq(indexed_ids.size)
    end
  end

  describe "--dry-run" do
    it "writes nothing at all" do
      seeded = data_files

      crawl(dry_run: true)

      expect(data_files).to eq(seeded)
      expect(output_files - data_files.map { |p| p.delete_prefix("#{output_root}/") }).to be_empty
    end
  end

  describe "--no-index" do
    it "writes no index, and still the run's own record" do
      crawl(no_index: true)

      expect(Dir[File.join(output_root, "index-v*")]).to be_empty
      expect(File.exist?(File.join(output_root, "provenance.json"))).to be(true)
    end
  end

  describe "pruning" do
    it "never deletes, whatever the policy: the run enumerated nothing by design" do
      orphan = File.join(output_root, "data", "left-behind.yaml")
      File.write(orphan, "id: left-behind\n")

      ctx = crawl

      expect(File.exist?(orphan)).to be(true)
      expect(ctx.telemetry.count(:records_pruned)).to eq(0)
      expect(ctx.telemetry.count(:prune_refused)).to eq(0)
      expect(log_io.string).not_to include("prune refused")
      expect(File.exist?(File.join(output_root, "tombstones.yaml"))).to be(false)
    end
  end
end

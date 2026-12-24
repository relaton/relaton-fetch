# frozen_string_literal: true

require "fileutils"
require "json"
require "zip"

#
# The crawl pipeline's output contract, run against a real adapter and its
# fixture corpus. Included with:
#
#   it_behaves_like "a relaton-fetch crawl pipeline" do
#     let(:adapter_class) { Relaton::Fetch::Adapters::Adapters::Reference }
#     let(:crawl_options) { { extra: { fixture: reference_fixture } } }
#     let(:written_ids)   { %w[ISO 9001:2015 ...] }
#   end
#
# The assertions are deliberately about *files*: what a data repository ends up
# holding, and — just as important — that nothing appears anywhere else.
#
RSpec.shared_examples "a relaton-fetch crawl pipeline" do
  let(:adapter) { adapter_class.new }

  def crawl(**overrides)
    options = crawl_options.merge(overrides)
    ctx = build_context(adapter, options)
    adapter.run(ctx)
    ctx
  end

  def read_json(path)
    JSON.parse(File.read(path))
  end

  def seed_record(name, content = "id: orphan\n")
    FileUtils.mkdir_p(File.join(output_root, "data"))
    File.write(File.join(output_root, "data", "#{name}.yaml"), content)
  end

  def data_files
    Dir[File.join(output_root, "data", "*.yaml")]
  end

  def report
    read_json(File.join(output_root, "crawl-report.json"))
  end

  describe "the output repository" do
    it "writes one record per document under data/" do
      crawl

      expect(data_files.size).to eq(written_ids.size)
      written_ids.each do |printed|
        expect(data_files.any? { |p| File.read(p).include?(printed) })
          .to be(true), "no record under data/ carries #{printed}"
      end
    end

    it "writes the index yaml, its zip and the release manifest" do
      crawl

      index = File.join(output_root, "#{adapter.index_name}.yaml")
      expect(File.exist?(index)).to be(true)
      expect(File.exist?(index.sub(/\.yaml\z/, ".zip"))).to be(true)
      expect(read_json(index.sub(/\.yaml\z/, ".release.json"))).to include(
        "version", "index", "sha256", "bytes", "count", "generated",
        "source_revision", "run_id", "repository",
      )
    end

    it "writes provenance.json with the crawl's identity" do
      crawl

      provenance = read_json(File.join(output_root, "provenance.json"))
      expect(provenance).to include(
        "repository" => "relaton/relaton-data-reference",
        "workflow" => "Crawl",
        "run_id" => "424242",
        "run_attempt" => "1",
        "source_revision" => "cafebabe",
      )
      expect(provenance["crawled_at"]).to match(/\A\d{4}-\d{2}-\d{2}T/)
      expect(provenance["crawler"]).to include("relaton-fetch reference")
    end

    it "writes crawl-report.json with the run's counts" do
      crawl

      expect(report["counts"]).to include(
        "records_seen" => written_ids.size + 1,
        "records_written" => written_ids.size,
        "records_failed" => 1,
        "records_unindexed" => 1,
      )
      expect(report["lists"]["failed"].first).to include("phase" => "fetch")
      expect(report["upstream_errors"]).to include("UpstreamChanged" => 1)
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
      expect(rows.size).to eq(written_ids.size - 1)
      rows.each do |row|
        expect(row.keys.sort).to eq(%i[file id])
        expect(row[:id]).to be_a(Hash)
        expect(row[:id]["_type"].to_s).to start_with("pubid:iso")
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
      crawl

      slug = Relaton::Fetch::Adapter.slug_for(unparseable_id)
      expect(report["lists"]["unindexed"].first).to include(
        "id" => unparseable_id,
        "file" => "data/#{slug}.yaml",
      )
      expect(File.exist?(File.join(output_root, "data", "#{slug}.yaml"))).to be(true)
    end

    it "derives the legacy string-id index when the adapter declares it" do
      crawl

      unless adapter_class.settings[:derives_v1]
        skip "#{adapter_class} declares derives_v1 false"
      end
      rows = YAML.safe_load_file(File.join(output_root, "index-v1.yaml"),
                                 permitted_classes: [Date, Symbol])
      expect(rows.map { |row| row[:id] }).to contain_exactly(*written_ids)
      expect(File.exist?(File.join(output_root, "index-v1.zip"))).to be(true)
    end
  end

  describe "--limit" do
    it "crawls at most N records and prunes nothing" do
      crawl(limit: 2)

      expect(data_files.size).to eq(2)
      expect(report["counts"]["records_pruned"]).to eq(0)
    end
  end

  describe "--resume" do
    it "skips records already fetched today" do
      crawl
      crawl(resume: true)

      expect(report["counts"]["records_skipped"]).to eq(written_ids.size)
      expect(report["counts"]["records_written"]).to eq(0)
    end
  end

  describe "--skip-existing" do
    it "skips any record whose data file exists" do
      crawl
      crawl(skip_existing: true)

      expect(report["counts"]["records_skipped"]).to eq(written_ids.size)
    end

    it "still writes a record that has no file yet" do
      crawl(limit: 2)
      crawl(skip_existing: true)

      expect(report["counts"]["records_skipped"]).to eq(2)
      expect(report["counts"]["records_written"]).to eq(written_ids.size - 2)
    end
  end

  describe "--force" do
    it "rewrites records that are already on disk" do
      crawl
      crawl(force: true)

      expect(report["counts"]["records_written"]).to eq(written_ids.size)
    end
  end

  describe "--dry-run" do
    it "writes nothing at all" do
      ctx = crawl(dry_run: true)

      expect(output_files).to be_empty
      # …and the crawl really ran: it enumerated and counted every record.
      expect(ctx.telemetry.count(:records_seen)).to eq(written_ids.size + 1)
    end
  end

  describe "--no-index" do
    it "writes the records and no index" do
      crawl(no_index: true)

      expect(data_files.size).to eq(written_ids.size)
      expect(Dir[File.join(output_root, "index-v*")]).to be_empty
    end
  end

  describe "--since" do
    it "crawls only the records updated on or after that date" do
      crawl(since: since_date.to_s)

      expect(data_files.size).to eq(ids_since.size)
    end
  end

  describe "a failing record" do
    it "is counted and reported, and the crawl finishes" do
      ctx = crawl

      expect(ctx.telemetry.count(:records_failed)).to eq(1)
      expect(ctx.telemetry.list(:failed).first).to include(
        "id" => failing_id,
        "error" => "UpstreamChanged",
      )
      expect(log_io.string).to include(failing_id)
    end
  end

  describe "pruning" do
    it "refuses to delete more than a tenth of the corpus without --force" do
      written_ids.each { |printed| seed_record(Relaton::Fetch::Adapter.slug_for(printed)) }
      seed_record("orphan-1")
      seed_record("orphan-2")

      ctx = crawl

      expect(File.exist?(File.join(output_root, "data", "orphan-1.yaml"))).to be(true)
      expect(ctx.telemetry.count(:prune_refused)).to eq(1)
      expect(log_io.string).to include("prune refused")
    end

    it "deletes what a complete crawl did not see, and tombstones it" do
      crawl
      seed_record("vanished-standard")

      crawl

      expect(File.exist?(File.join(output_root, "data", "vanished-standard.yaml"))).to be(false)
      tombstones = YAML.safe_load_file(File.join(output_root, "tombstones.yaml"))
      expect(tombstones).to include(
        a_hash_including("file" => "data/vanished-standard.yaml", "run_id" => "424242"),
      )
    end

    it "deletes beyond the guard when --force is given" do
      written_ids.each { |printed| seed_record(Relaton::Fetch::Adapter.slug_for(printed)) }
      seed_record("orphan-1")
      seed_record("orphan-2")

      crawl(force: true)

      expect(File.exist?(File.join(output_root, "data", "orphan-1.yaml"))).to be(false)
    end

    it "never deletes with --no-prune" do
      crawl
      seed_record("vanished-standard")

      crawl(prune: false)

      expect(File.exist?(File.join(output_root, "data", "vanished-standard.yaml"))).to be(true)
    end

    it "never deletes after a partial crawl" do
      seed_record("vanished-standard")

      crawl(limit: 3)

      expect(File.exist?(File.join(output_root, "data", "vanished-standard.yaml"))).to be(true)
    end
  end
end

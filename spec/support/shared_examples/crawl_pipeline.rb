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
# Which half of the contract applies depends on the adapter's mode, so it is
# decided once here, from the class under spec: an adapter spec includes exactly
# this one group. Both halves assert the same output repository — the records,
# the index with its zip and manifest, provenance, the report, and that nothing
# is written outside the output directory — and differ only in what a crawl of
# that mode can be asked to do.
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

  # The printed designation of one legacy index row: most datasets key the row on
  # the designation itself, ecma on a hash that carries the edition and the
  # volume beside it, and w3c on a hash of the parts its own `PubId` splits the
  # reference into (`code`, `stage`, `date`, `suff`, …) — no `:id` inside, so the
  # hash IS the row id.
  def legacy_row_id_of(row)
    id = row[:id]
    return id unless id.is_a?(Hash)

    id[:id] || id["id"] || id
  end

  # What the published `index-v1` must hold: every record's designation, in the
  # shape the adapter derives it to (`Adapter#legacy_row_id_for`).
  def expected_legacy_row_ids
    written_ids.map { |printed| adapter.legacy_row_id_for(printed) }
  end

  adapter_class = described_class.is_a?(Class) &&
                  described_class < Relaton::Fetch::Adapter
  raw = adapter_class && !described_class.pubid? && described_class.settings[:index_name].nil?
  # Which half of the contract applies is a property of the adapter's mode: an
  # index-only run has no records of its own to store or prune, a passthrough
  # run that declares no `sources` drives one fetcher instance through its
  # harvest rather than one `fetch(source)` per source, and a raw-data adapter
  # is not a Relaton dataset at all (no model, no pubid, no index).
  if raw
    it_behaves_like "a relaton-fetch raw-data crawl pipeline"
  elsif adapter_class && described_class.passthrough?
    if described_class.settings[:sources].empty?
      it_behaves_like "a relaton-fetch instance-API crawl pipeline"
    else
      it_behaves_like "a relaton-fetch passthrough crawl pipeline"
    end
  elsif adapter_class && described_class.mode == :index_only
    it_behaves_like "a relaton-fetch index-only crawl pipeline"
  else
    it_behaves_like "a relaton-fetch enumerable crawl pipeline"
  end

  # The skip is a declaration too, so it is spec'd where it is declared: an
  # adapter that says `skip_unchanged_index true` carries this group beside the
  # half of the output contract its mode picks.
  if adapter_class && described_class.settings[:skip_unchanged_index]
    it_behaves_like "a relaton-fetch crawl that skips an unchanged index"
  end
end

#
# The output contract of an `:enumerable` crawl: the pipeline stores, names,
# validates and prunes each record itself.
#
RSpec.shared_examples "a relaton-fetch enumerable crawl pipeline" do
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
        "records_seen" => written_ids.size + (failing_id ? 1 : 0),
        "records_written" => written_ids.size,
        "records_failed" => failing_id ? 1 : 0,
        "records_unindexed" => unparseable_id ? 1 : 0,
      )
      if failing_id
        expect(report["lists"]["failed"].first).to include("phase" => "fetch")
        expect(report["upstream_errors"]).to include("UpstreamChanged" => 1)
      else
        # A corpus with no failing record must report none: an error that was
        # swallowed would show up here as a count the fixture cannot explain.
        expect(report["lists"]["failed"]).to be_empty
        expect(report["upstream_errors"]).to be_empty
      end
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
      expect(rows.size).to eq(written_ids.size - (unparseable_id ? 1 : 0))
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

    it "derives the legacy string-id index when the adapter declares it" do
      crawl

      unless adapter_class.settings[:derives_v1]
        skip "#{adapter_class} declares derives_v1 false"
      end
      rows = YAML.safe_load_file(File.join(output_root, "index-v1.yaml"),
                                 permitted_classes: [Date, Symbol])
      expect(rows.map { |row| legacy_row_id_of(row) }).to contain_exactly(*expected_legacy_row_ids)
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
      expect(ctx.telemetry.count(:records_seen)).to eq(written_ids.size + (failing_id ? 1 : 0))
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
      skip "the fixture corpus has no failing record" unless failing_id

      ctx = crawl

      expect(ctx.telemetry.count(:records_failed)).to eq(1)
      expect(ctx.telemetry.list(:failed).first).to include(
        "id" => failing_id,
        "error" => "UpstreamChanged",
      )
      expect(log_io.string).to include(failing_id)
    end
  end

  # Exactly one of these two applies, and which one is a declaration — read
  # from the class under spec, the same way `derives_v1` is: a dataset whose own
  # producer never deletes (omg, evs, wmo, adobe — their crawlers write and
  # re-index, and a missing document is a source's silence, not a deletion)
  # declares `prune :none`, and the run must then leave `data/` alone whatever it
  # saw.
  prunes = described_class.is_a?(Class) &&
           described_class < Relaton::Fetch::Adapter &&
           described_class.settings[:prune] != :none
  unless prunes
    describe "pruning" do
      it "never deletes, whatever the crawl saw" do
        crawl
        seed_record("vanished-standard")
        seed_record("orphan-1")

        crawl

        expect(File.exist?(File.join(output_root, "data", "vanished-standard.yaml"))).to be(true)
        expect(File.exist?(File.join(output_root, "data", "orphan-1.yaml"))).to be(true)
        expect(report["counts"]["records_pruned"]).to eq(0)
        expect(File.exist?(File.join(output_root, "tombstones.yaml"))).to be(false)
      end
    end
  else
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
end

#
# The output contract of a `:passthrough` crawl: the flavor's fetcher writes
# `data/` itself, and the run counts what landed from the filesystem. So the
# flags that mean something here are the ones that reach the fetcher (`prune`)
# and the ones that stop the run before it writes anything (`--dry-run`,
# `--no-index`); `--resume`, `--skip-existing` and `--force` are store decisions
# this mode never makes, and `--since` has no row date to filter on.
#
RSpec.shared_examples "a relaton-fetch passthrough crawl pipeline" do
  include_context "a passthrough source"

  # The corpus and the flags, which the adapter spec declares:
  #
  #   let(:written_ids)    { %w[CIE 210:2014 …] }        every record's printed id
  #   let(:unparseable_id) { "CIE PO05 Pages 224-229" }  or nil, when none is
  #   let(:crawl_options)  { {} }
  #
  let(:ctx) { build_context(adapter, crawl_options) }
  let(:sources) { adapter_class.settings[:sources].map(&:to_s) }
  let(:indexed_ids) { written_ids - [unparseable_id].compact }

  # Two properties of the adapter itself, read while the group is defined so
  # that an adapter spec declares neither beside its adapter and the two cannot
  # drift: whether it publishes a legacy index, and whether it has a corpus
  # check of its own (jis and xsf refuse to publish an empty corpus).
  derives_v1 = described_class.is_a?(Class) &&
               described_class < Relaton::Fetch::Adapter &&
               described_class.settings[:derives_v1]
  refuses_empty_corpus = described_class.is_a?(Class) &&
                         described_class < Relaton::Fetch::Adapter &&
                         described_class.instance_method(:validate_corpus).owner !=
                         Relaton::Fetch::Adapter

  describe "the output repository" do
    it "writes the records the source produced under data/" do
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
        "records_seen" => sources.size,
        "sources_fetched" => sources.size,
        # What the sources wrote, which for a dataset whose sources write
        # disjoint halves of one tree (plateau) or the same records twice is not
        # the corpus size: the counter accounts for writes, and the corpus is
        # asserted above, file for file.
        "files_written" => source_calls.sum(&:records_written),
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
    if derives_v1
      it "derives the legacy index, one row per record's printed designation" do
        crawl

        rows = YAML.safe_load_file(File.join(output_root, "index-v1.yaml"),
                                   permitted_classes: [Date, Symbol])
        expect(rows.map { |row| legacy_row_id_of(row) }).to contain_exactly(*expected_legacy_row_ids)
        expect(File.exist?(File.join(output_root, "index-v1.zip"))).to be(true)
      end
    elsif described_class.is_a?(Class) && described_class < Relaton::Fetch::Adapter &&
          described_class.settings[:index_name] == Relaton::Fetch::IndexBuilder::V1_NAME
      it "publishes its structured index AS index-v1, and no legacy sibling" do
        crawl

        # A flavor that never had a v1/v2 split (jcgm) names its one index
        # `index-v1`: the file holds structured pubid rows, it is rewritten by
        # every run, and there is no second file beside it. Declaring
        # `derives_v1 true` here would make the pipeline derive a legacy index
        # over its own structured one.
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
    it "writes nothing at all, and runs no source" do
      ctx = crawl(dry_run: true)

      expect(output_files).to be_empty
      expect(source_calls).to be_empty
      expect(ctx.telemetry.count(:records_seen)).to eq(sources.size)
      expect(log_io.string).to include("fetching in bulk")
    end
  end

  describe "--no-index" do
    it "writes the records and no index" do
      crawl(no_index: true)

      expect(data_files.size).to eq(written_ids.size)
      expect(Dir[File.join(output_root, "index-v*")]).to be_empty
    end
  end

  describe "--no-prune" do
    it "reaches the flavor's fetcher, which owns the pruning in this mode" do
      crawl(prune: false)

      expect(source_calls.first.opts).to include(prune: false)
      expect(report["counts"]["records_pruned"]).to eq(0)
    end
  end

  if refuses_empty_corpus
    it "refuses an empty corpus before anything is published" do
      stand_in_for(flavor_fetcher, [])

      expect { crawl }.to raise_error(Relaton::Fetch::Errors::ValidationError)
      expect(Dir[File.join(output_root, "index-v*")]).to be_empty
    end
  end
end

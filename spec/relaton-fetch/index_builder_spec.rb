# frozen_string_literal: true

require "zip"

RSpec.describe Relaton::Fetch::IndexBuilder do
  let(:adapter) { Relaton::Fetch::Adapters::Reference.new }
  let(:ctx) { build_context(adapter, extra: { fixture: reference_fixture }) }

  def write_record(printed, file_name = nil)
    item = SpecAdapters.iso_item(printed)
    name = file_name || Relaton::Fetch::Adapter.slug_for(printed)
    ctx.store.write(name, item.to_yaml)
  end

  def build
    described_class.new(adapter, ctx).tap(&:build)
  end

  describe "the structured index" do
    before do
      write_record("ISO 9001:2015")
      write_record("ISO 14001:2015")
    end

    it "writes index-v2.yaml with one row per record" do
      builder = build

      expect(builder.count).to eq(2)
      rows = YAML.safe_load_file(ctx.index_path, permitted_classes: [Date, Symbol])
      expect(rows.map { |row| row[:file] }).to eq(
        %w[data/iso-14001-2015.yaml data/iso-9001-2015.yaml]
      )
    end

    it "keys each row with the structured pubid hash the pubid class deserializes" do
      build

      rows = YAML.safe_load_file(ctx.index_path, permitted_classes: [Date, Symbol])
      parsed = rows.map { |row| adapter.class.pubid_class.from_hash(row[:id]) }

      expect(parsed.map(&:to_s)).to contain_exactly("ISO 9001:2015", "ISO 14001:2015")
    end

    it "zips the yaml under its bare basename" do
      build

      names = Zip::File.open(ctx.index_zip_path) { |zip| zip.entries.map(&:name) }
      expect(names).to eq(["index-v2.yaml"])
      expect(File.exist?(ctx.index_zip_path)).to be(true)
    end

    it "writes a release manifest beside the zip" do
      build

      manifest = JSON.parse(File.read(ctx.release_manifest_path))
      expect(manifest).to include(
        "version" => 1,
        "index" => "index-v2",
        "sha256" => Digest::SHA256.file(ctx.index_zip_path).hexdigest,
        "bytes" => File.size(ctx.index_zip_path),
        "count" => 2,
        "repository" => "relaton/relaton-data-reference",
        "run_id" => "424242",
        "source_revision" => "cafebabe",
      )
      expect(manifest["generated"]).to match(/\A\d{4}-\d{2}-\d{2}T/)
    end

    it "is idempotent: a second build rewrites the same rows" do
      build
      first = File.read(ctx.index_path)
      build

      expect(File.read(ctx.index_path)).to eq(first)
    end
  end

  describe "the row order" do
    # Two editions of one document share the narrowing key a consumer
    # binary-searches on — the base document's number — so which of them a
    # first-match consumer reads is decided by the order the file carries. That
    # order is the producer's: what the index on disk already says, and the
    # declared order for a row the index did not carry. Sorting by pubid alone
    # is not an answer (relaton-data-plateau answers edition 6.0 of handbook #00,
    # relaton-data-ccsds a document before its supplement), and Ruby's `sort_by`
    # is not stable, so the tie cannot be left to it.
    def files
      YAML.safe_load_file(ctx.index_path, permitted_classes: [Date, Symbol]).map { |row| row[:file] }
    end

    def rewrite_index!(rows)
      File.write(ctx.index_path, rows.to_yaml)
    end

    it "is the narrowing key, a first build deciding the ties in declared order" do
      write_record("ISO 9001:2015")
      write_record("ISO 9001:2019")
      write_record("ISO 14001:2015")

      build

      expect(files).to eq(%w[data/iso-14001-2015.yaml data/iso-9001-2015.yaml data/iso-9001-2019.yaml])
    end

    it "keeps the order the index already carries, whatever the file walk says" do
      write_record("ISO 9001:2015")
      write_record("ISO 9001:2019")
      build
      # The producer's order: the newer edition first, as the published plateau
      # and ccsds indexes carry their own documents.
      rewrite_index!(YAML.safe_load_file(ctx.index_path, permitted_classes: [Date, Symbol]).reverse)

      build

      expect(files).to eq(%w[data/iso-9001-2019.yaml data/iso-9001-2015.yaml])
    end

    it "reads that order from rows whose paths are absolute, as a flavor fetcher writes them" do
      write_record("ISO 9001:2015")
      write_record("ISO 9001:2019")
      build
      rows = YAML.safe_load_file(ctx.index_path, permitted_classes: [Date, Symbol]).reverse
      rewrite_index!(rows.map { |row| row.merge(file: File.join(ctx.output_dir, row[:file])) })

      build

      expect(files).to eq(%w[data/iso-9001-2019.yaml data/iso-9001-2015.yaml])
    end

    it "files a row the index did not carry after the published ones, in declared order" do
      write_record("ISO 9001:2015")
      write_record("ISO 9001:2019")
      build
      rows = YAML.safe_load_file(ctx.index_path, permitted_classes: [Date, Symbol])
      rewrite_index!([rows.last, rows.first])
      write_record("ISO 9001:2022")

      build

      expect(files).to eq(%w[data/iso-9001-2019.yaml data/iso-9001-2015.yaml data/iso-9001-2022.yaml])
    end

    it "takes no order from a row whose path escapes the repository" do
      write_record("ISO 9001:2015")
      write_record("ISO 9001:2019")
      build
      rows = YAML.safe_load_file(ctx.index_path, permitted_classes: [Date, Symbol])
      stray = rows.find { |row| row[:file].end_with?("2019.yaml") }
      stray[:file] = "../elsewhere/data/iso-9001-2019.yaml"
      rewrite_index!([stray, rows.first])

      build

      expect(files).to eq(%w[data/iso-9001-2015.yaml data/iso-9001-2019.yaml])
    end
  end

  describe "an id the pubid class cannot parse" do
    before do
      write_record("ISO 9001:2015")
      write_record("ISO TR 12345 rev")
    end

    it "is warned about and listed, not fatal" do
      builder = build

      expect(builder.unindexed.map { |row| row["id"] }).to eq(["ISO TR 12345 rev"])
      expect(ctx.telemetry.count(:records_unindexed)).to eq(1)
      expect(log_io.string).to include("cannot index")
      expect(File.exist?(ctx.index_path)).to be(true)
    end

    it "keeps the record and the other rows in the index" do
      build

      rows = YAML.safe_load_file(ctx.index_path, permitted_classes: [Date, Symbol])
      expect(rows.size).to eq(1)
      expect(ctx.store.exist?("iso-tr-12345-rev")).to be(true)
    end
  end

  describe "the index key of a record" do
    before { write_record("ISO 9001:2015") }

    it "is the parsed designation, filed under the identifier index_pubid answers" do
      # The hook is the whole key: a dataset whose printed id omits a component
      # the record carries (ecma's edition and volume) rebuilds it there, and
      # whatever it answers is what the row is filed under.
      seen = []
      klass = Class.new(adapter.class) do
        define_method(:index_pubid) do |pubid, item|
          seen << [pubid.to_s, item.docidentifier.first.content]
          self.class.pubid_class.parse("ISO 9999")
        end
      end
      other = build_context(klass.new)
      FileUtils.mkdir_p(other.store.dir)
      other.store.write("iso-9001-2015", SpecAdapters.iso_item("ISO 9001:2015").to_yaml)

      described_class.new(klass.new, other).build

      expect(seen).to eq([["ISO 9001:2015", "ISO 9001:2015"]])
      rows = YAML.safe_load_file(other.index_path, permitted_classes: [Date, Symbol])
      expect(klass.pubid_class.from_hash(rows.first[:id]).to_s).to eq("ISO 9999")
    end
  end

  describe "the legacy index" do
    it "derives index-v1 rows from the records' primary docidentifiers" do
      write_record("ISO 9001:2015")
      write_record("ISO 14001:2015")
      build

      rows = YAML.safe_load_file(File.join(ctx.output_dir, "index-v1.yaml"),
                                 permitted_classes: [Date, Symbol])
      expect(rows.map { |row| row[:id] }).to contain_exactly("ISO 9001:2015", "ISO 14001:2015")
      expect(File.exist?(File.join(ctx.output_dir, "index-v1.zip"))).to be(true)
    end

    it "does not derive index-v1 when the adapter declares derives_v1 false" do
      klass = Class.new(adapter.class) { derives_v1 false }
      other = build_context(klass.new)
      FileUtils.mkdir_p(other.store.dir)
      File.write(File.join(other.store.dir, "iso-9001-2015.yaml"),
                 SpecAdapters.iso_item("ISO 9001:2015").to_yaml)

      described_class.new(klass.new, other).build

      expect(File.exist?(File.join(other.output_dir, "index-v1.yaml"))).to be(false)
    end

    it "writes nothing, and leaves a committed copy untouched, when the adapter declines" do
      # A derivation answers nil when what it derives from is missing (ecma
      # derives v1 from the v2 the fetch just wrote): saving an empty index
      # would replace a published index-v1.yaml with `--- []`.
      klass = Class.new(adapter.class) do
        def derive_v1_rows(_ctx)
          nil
        end
      end
      other = build_context(klass.new)
      write_record("ISO 9001:2015")
      committed = File.join(other.output_dir, "index-v1.yaml")
      FileUtils.mkdir_p(other.output_dir)
      File.write(committed, "---\n- :id: PUBLISHED ROW\n  :file: data/published.yaml\n")

      described_class.new(klass.new, other).build

      expect(File.read(committed)).to eq("---\n- :id: PUBLISHED ROW\n  :file: data/published.yaml\n")
      expect(File.exist?(File.join(other.output_dir, "index-v1.zip"))).to be(false)
      expect(log_io.string).to include("declined")
    end

    it "raises IndexBuildError when the derivation itself raises" do
      klass = Class.new(adapter.class) do
        def derive_v1_rows(_ctx)
          raise "the pubid-v1 child process failed"
        end
      end
      other = build_context(klass.new)
      write_record("ISO 9001:2015")

      expect { described_class.new(klass.new, other).build }
        .to raise_error(Relaton::Fetch::Errors::IndexBuildError, /cannot build index-v1.*pubid-v1/m)
    end

    it "lists a record it cannot read and derives the rest, instead of failing the build" do
      # A record with a raw control character in a title is not YAML the
      # parser accepts (relaton-data-evs run 51732703156: two such records
      # turned a finished crawl into a fatal index build). The record stays
      # under data/, is left out of index-v1, and is listed.
      write_record("ISO 9001:2015")
      FileUtils.mkdir_p(ctx.store.dir)
      broken = File.join(ctx.store.dir, "iso-14001-2015.yaml")
      File.binwrite(broken, "id: iso-14001\ndocidentifier:\n- content: \"ISO 14001:\x0C2015\"\n")

      builder = build

      rows = YAML.safe_load_file(File.join(ctx.output_dir, "index-v1.yaml"),
                                 permitted_classes: [Date, Symbol])
      expect(rows.map { |row| row[:id] }).to eq(["ISO 9001:2015"])
      expect(File.binread(broken)).to include("ISO 14001:")
      # listed once per index that left it out
      expect(builder.unindexed.map { |row| row["file"] }.uniq).to eq(["data/iso-14001-2015.yaml"])
      expect(builder.unindexed.size).to eq(2)
      expect(builder.unindexed.map { |row| row["error"] }).to all(include("control characters are not allowed"))
      expect(ctx.telemetry.count(:records_unindexed)).to eq(2)
      expect(log_io.string).to include("cannot read data/iso-14001-2015.yaml for index-v1")
    end
  end

  describe "a dataset with no index_name" do
    it "raises IndexBuildError" do
      raw = SpecAdapters::Raw.new

      expect { described_class.new(raw, build_context(raw)).build }
        .to raise_error(Relaton::Fetch::Errors::IndexBuildError, /no index_name/)
    end
  end

  describe "#publish — an index file the run produced some other way" do
    it "writes the zip and the release manifest in the shape #build writes, named after the file" do
      File.write(File.join(output_root, "index-v2.yaml"),
                 "---\n- :id:\n    :number: 1\n  :file: data/x.yaml\n")

      paths = described_class.new(adapter, ctx).publish(File.join(output_root, "index-v2.yaml"), count: 1)

      expect(paths).to eq([File.join(output_root, "index-v2.yaml"), File.join(output_root, "index-v2.zip"),
                           File.join(output_root, "index-v2.release.json")])
      names = Zip::File.open(File.join(output_root, "index-v2.zip")) { |archive| archive.entries.map(&:name) }
      expect(names).to eq(["index-v2.yaml"])
      manifest = JSON.parse(File.read(File.join(output_root, "index-v2.release.json")))
      expect(manifest).to include("version" => 1, "index" => "index-v2", "count" => 1,
                                  "repository" => "relaton/relaton-data-reference",
                                  "run_id" => "424242", "source_revision" => "cafebabe")
      expect(manifest["sha256"]).to eq(Digest::SHA256.file(File.join(output_root, "index-v2.zip")).hexdigest)
      expect(manifest["bytes"]).to eq(File.size(File.join(output_root, "index-v2.zip")))
    end
  end
end

# frozen_string_literal: true

RSpec.describe Relaton::Fetch::Store do
  subject(:store) { described_class.new(output_root) }

  let(:yaml) { "---\nid: ISO90012015\nfetched: '2026-01-02'\ntitle: Quality\n" }

  describe "#write" do
    it "writes the record under data/ and returns its path" do
      path = store.write("iso-9001-2015", yaml)

      expect(path).to eq(File.join(output_root, "data", "iso-9001-2015.yaml"))
      expect(File.read(path, encoding: "UTF-8")).to eq(yaml)
    end

    it "accepts a name with the extension" do
      expect(File.basename(store.write("iso-9001-2015.yaml", yaml))).to eq("iso-9001-2015.yaml")
    end

    it "is atomic: no temporary file is left, and the rename is the only write" do
      store.write("iso-9001-2015", yaml)

      expect(output_files.grep(/\.tmp/)).to be_empty
      expect(File.exist?(store.path_for("iso-9001-2015"))).to be(true)
    end

    it "replaces an existing record in place" do
      store.write("iso-9001-2015", yaml)
      store.write("iso-9001-2015", yaml.sub("Quality", "Quality management"))

      expect(File.read(store.path_for("iso-9001-2015"))).to include("Quality management")
    end

    it "refuses a name that escapes the output directory" do
      expect { store.write("../../etc/passwd", yaml) }
        .to raise_error(ArgumentError, /outside the output directory/)
    end

    it "refuses a path that escapes the output directory" do
      expect { store.write_file(File.join(output_root, "..", "escape.txt"), "x") }
        .to raise_error(ArgumentError, /outside the output directory/)
    end

    it "answers the path it wrote, so a caller can stage it" do
      path = File.join(output_root, "data", "iso-10526-2007.yaml")

      expect(store.write_file(path, yaml)).to eq(path)
      expect(File.read(path)).to eq(yaml)
    end
  end

  describe "#read and #load" do
    before { store.write("iso-9001-2015", yaml) }

    it "reads the raw yaml" do
      expect(store.read("iso-9001-2015")).to eq(yaml)
    end

    it "loads the parsed record" do
      expect(store.load("iso-9001-2015")).to include("id" => "ISO90012015", "title" => "Quality")
    end

    it "answers nil for a record that is not there" do
      expect(store.read("nope")).to be_nil
      expect(store.load("nope")).to be_nil
    end
  end

  describe "listing, counting, deleting" do
    before do
      store.write("iso-9001-2015", yaml)
      store.write("iso-14001-2015", yaml)
    end

    it "lists the base names, sorted" do
      expect(store.names).to eq(%w[iso-14001-2015 iso-9001-2015])
    end

    it "lists the paths, sorted" do
      expect(store.paths.map { |p| File.basename(p) }).to eq(%w[iso-14001-2015.yaml iso-9001-2015.yaml])
    end

    it "counts the records" do
      expect(store.count).to eq(2)
    end

    it "reports existence" do
      expect(store.exist?("iso-9001-2015")).to be(true)
      expect(store.exist?("nope")).to be(false)
    end

    it "deletes a record" do
      store.delete("iso-9001-2015")

      expect(store.exist?("iso-9001-2015")).to be(false)
      expect(store.names).to eq(["iso-14001-2015"])
    end

    it "snapshots each record with its mtime" do
      snapshot = store.snapshot

      expect(snapshot.keys).to eq(store.paths)
      expect(snapshot.values).to all(be_a(Time))
    end
  end

  describe "#writable? — the idempotency policy" do
    it "writes a record that is not there yet" do
      expect(store.writable?("new", yaml)).to eq(:write)
    end

    it "reports :unchanged when only the fetched date moved" do
      store.write("iso-9001-2015", yaml)
      rescraped = yaml.sub("fetched: '2026-01-02'", "fetched: '2026-01-03'")

      expect(store.writable?("iso-9001-2015", rescraped)).to eq(:unchanged)
    end

    it "reports :write when the content really changed" do
      store.write("iso-9001-2015", yaml)

      expect(store.writable?("iso-9001-2015", yaml.sub("Quality", "Safety"))).to eq(:write)
    end

    it "reports :skip_existing under --skip-existing" do
      store.write("iso-9001-2015", yaml)

      expect(store.writable?("iso-9001-2015", yaml.sub("Quality", "Safety"),
                             skip_existing: true)).to eq(:skip_existing)
    end

    it "reports :resume under --resume when the record was fetched today" do
      store.write("iso-9001-2015", yaml.sub("2026-01-02", Date.today.to_s))

      expect(store.writable?("iso-9001-2015", yaml.sub("Quality", "Safety"),
                             resume: true)).to eq(:resume)
    end

    it "reports :write under --resume when the record was fetched before today" do
      store.write("iso-9001-2015", yaml)

      expect(store.writable?("iso-9001-2015", yaml.sub("Quality", "Safety"),
                             resume: true)).to eq(:write)
    end

    it "reports :force under --force, whatever the content says" do
      store.write("iso-9001-2015", yaml)

      expect(store.writable?("iso-9001-2015", yaml, force: true)).to eq(:force)
    end
  end

  describe "the provenance file" do
    it "writes provenance.json into the output root" do
      provenance = Relaton::Fetch::Provenance.new(
        repository: "relaton/relaton-data-reference", workflow: "Crawl",
        run_id: "42", run_attempt: "1", source_revision: "cafebabe",
        crawler: "bundle exec relaton-fetch reference", crawled_at: "2026-01-02T00:00:00Z",
      )
      provenance.write(File.join(output_root, "provenance.json"))

      written = JSON.parse(File.read(File.join(output_root, "provenance.json")))
      expect(written).to eq(
        "repository" => "relaton/relaton-data-reference", "workflow" => "Crawl",
        "run_id" => "42", "run_attempt" => "1", "source_revision" => "cafebabe",
        "crawler" => "bundle exec relaton-fetch reference",
        "crawled_at" => "2026-01-02T00:00:00Z"
      )
    end
  end

  describe "tombstones" do
    it "records a vanished document in tombstones.yaml" do
      store.tombstone!("iso-9001-2015", id: "ISO 9001:2015", run_id: "42")

      entries = store.tombstones
      expect(entries).to eq([{ "id" => "ISO 9001:2015", "file" => "data/iso-9001-2015.yaml",
                               "tombstoned_at" => Date.today.to_s, "run_id" => "42" }])
    end

    it "keeps one entry per file" do
      store.tombstone!("iso-9001-2015", id: "ISO 9001:2015", run_id: "42")
      store.tombstone!("iso-9001-2015", id: "ISO 9001:2015", run_id: "43")

      expect(store.tombstones.size).to eq(1)
      expect(store.tombstones.first["run_id"]).to eq("43")
    end

    it "clears an entry when the same path is published again" do
      store.tombstone!("iso-9001-2015", id: "ISO 9001:2015", run_id: "42")
      store.write("iso-9001-2015", yaml)

      expect(store.tombstones).to be_empty
    end
  end
end

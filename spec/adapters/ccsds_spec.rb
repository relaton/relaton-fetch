# frozen_string_literal: true

# The flavor's fetcher, which the adapter requires inside `#fetch` (relaton
# lazy-loads it). Naming the constant in a spec loads it the same way.
require "relaton/ccsds/data/fetcher"

RSpec.describe Relaton::Fetch::Adapters::Ccsds do
  include_context "a passthrough source"

  # The fixture corpus is the published corpus's own serialization, copied from
  # relaton-data-ccsds: a Green Book, a Blue Book, two Yellow Books (one of them
  # a part), a Green Book in its second edition and a Green Book beside its
  # supplement — the shapes the publication list carries. Every published
  # designation parses, so the corpus holds no "reported, never dropped" case.
  let(:adapter_class) { described_class }
  let(:flavor_fetcher) { Relaton::Ccsds::DataFetcher }

  let(:written_ids) do
    [
      "CCSDS A00.0-Y-9",
      "CCSDS A02.1-Y-2",
      "CCSDS 100.0-G-1",
      "CCSDS 100.0-G-1-S",
      "CCSDS 101.0-B-1",
      "CCSDS 520.0-G-2",
    ]
  end
  let(:unparseable_id) { nil }
  let(:crawl_options) { {} }

  # The legacy rows the repository published for these records, pinned verbatim:
  # they are **pubid-v1 hashes**, which this process cannot derive (pubid v1's
  # constants collide with the v2 ones the gem runs on), so the shared examples
  # read the expected ids from here instead of deriving them through
  # `#legacy_row_id_for`.
  let(:published_legacy_rows) do
    YAML.safe_load_file(File.join(fixture_dir, "legacy-index.yml"),
                        permitted_classes: [Symbol, Date, Time])
  end

  # The pubid-v1 child the adapter spawns. A spec cannot install pubid v1 beside
  # pubid v2, so the child is a real process that reproduces what the
  # repository's `build_index_v1.rb` writes for this corpus: the published
  # `index-v1.yaml`, from its own fixture.
  let(:legacy_script) do
    rows = File.join(fixture_dir, "legacy-index.yml")
    File.join(output_root, described_class::LEGACY_SCRIPT).tap do |path|
      File.write(path, <<~RUBY)
        require "fileutils"
        FileUtils.cp(#{rows.inspect}, #{described_class::LEGACY_INDEX.inspect})
      RUBY
    end
  end

  it_behaves_like "a relaton-fetch adapter"
  it_behaves_like "a relaton-fetch crawl pipeline" do
    # The child has to exist before a run derives the legacy index. It is a file
    # in the output root, which is where the repository carries it — so it is
    # created for every example except the dry run, which writes nothing at all
    # and whose shared example asserts the tree is still empty.
    before do |example|
      legacy_script unless example.example_group.description == "--dry-run"
    end

    # The legacy rows are the child's, not this process's: see
    # `published_legacy_rows` above.
    def expected_legacy_row_ids
      published_legacy_rows.map { |row| row[:id] }
    end
  end

  describe "its declarations" do
    it "is a passthrough over the publications list" do
      expect(adapter_class.settings[:mode]).to eq(:passthrough)
      expect(adapter_class.settings[:sources]).to eq(%w[ccsds])
    end

    it "wraps the CCSDS flavor's model and pubid grammar" do
      expect(adapter_class.resolved_item_class).to eq(Relaton::Ccsds::Item)
      expect(adapter_class.pubid_class).to eq(::Pubid::Ccsds::Identifier)
      expect(adapter_class.settings[:default_prefix]).to eq("CCSDS")
    end

    it "hands the fetcher prune: true, exactly as crawler.rb does" do
      expect(adapter_class.settings[:prune]).to eq(:guard)
      expect(adapter_class.prune?).to be(true)
    end
  end

  describe "#derive_v1_rows" do
    let(:adapter) { adapter_class.new }

    it "runs the repository's legacy builder as a child process, from the output root" do
      legacy_script
      ctx = build_context(adapter)
      FileUtils.mkdir_p(ctx.store.dir)
      source_records.each do |path|
        File.write(File.join(ctx.store.dir, File.basename(path)),
                   File.read(path, encoding: "UTF-8"), encoding: "UTF-8")
      end

      rows = adapter.derive_v1_rows(ctx)

      expect(rows.map(&:last)).to contain_exactly(*source_records.map do |path|
        "data/#{File.basename(path)}"
      end)
      expect(rows.map(&:first)).to eq(published_legacy_rows.map { |row| row[:id] })
      expect(log_io.string).to include("build_index_v1.rb")
    end

    it "writes the same bytes the child wrote, so the rewrite cannot drift" do
      legacy_script
      ctx = build_context(adapter)
      FileUtils.mkdir_p(ctx.store.dir)
      source_records.each do |path|
        File.write(File.join(ctx.store.dir, File.basename(path)),
                   File.read(path, encoding: "UTF-8"), encoding: "UTF-8")
      end

      adapter_class.new.run(ctx)

      expect(File.read(ctx.stage_path(described_class::LEGACY_INDEX), encoding: "UTF-8"))
        .to eq(File.read(File.join(fixture_dir, "legacy-index.yml"), encoding: "UTF-8"))
    end

    it "declines when the child wrote no row, so no legacy index is published" do
      legacy_script
      File.write(legacy_script, "")
      ctx = build_context(adapter)
      FileUtils.mkdir_p(ctx.store.dir)
      source_records.first(2).each do |path|
        File.write(File.join(ctx.store.dir, File.basename(path)),
                   File.read(path, encoding: "UTF-8"), encoding: "UTF-8")
      end

      expect(adapter.derive_v1_rows(ctx)).to be_nil

      adapter_class.new.run(ctx)
      expect(File.exist?(File.join(output_root, "index-v1.yaml"))).to be(false)
      expect(File.exist?(File.join(output_root, "index-v1.zip"))).to be(false)
      expect(log_io.string).to include("declined")
    end

    it "fails the index build when the child fails" do
      File.write(legacy_script, "abort 'pubid v1 is not installed'\n")
      ctx = build_context(adapter)

      expect { adapter.derive_v1_rows(ctx) }.to raise_error(Relaton::Fetch::Errors::Error)
    end
  end

  describe "the index row order" do
    # relaton-data-ccsds publishes a document ahead of its supplement:
    # `CCSDS 100.0-G-1`, then `CCSDS 100.0-G-1-S`. That is the order the
    # publications list carries and the order the fetcher writes `index-v2` in.
    # The two share one pubid root number, and a `data/` walk answers `-s`
    # first (`-` sorts before `.`), so a rebuild that sorted by pubid alone
    # handed a first-match consumer the supplement where the repository has
    # always answered the document.
    let(:fetched_index) { File.join(fixture_dir, "fetched-index.yml") }
    let(:published_order) do
      YAML.safe_load_file(fetched_index, permitted_classes: [Date, Symbol]).map { |row| row[:file] }
    end

    it "keeps the document ahead of the supplement that shares its number" do
      legacy_script
      FileUtils.cp(fetched_index, File.join(output_root, "index-v2.yaml"))

      adapter_class.new.run(build_context(adapter_class.new))

      files = YAML.safe_load_file(File.join(output_root, "index-v2.yaml"),
                                  permitted_classes: [Date, Symbol]).map { |row| row[:file] }
      expect(files.index("data/ccsds-100-0-g-1.yaml"))
        .to be < files.index("data/ccsds-100-0-g-1-s.yaml")
      expect(files).to eq(published_order)
    end
  end
end

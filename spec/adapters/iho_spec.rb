# frozen_string_literal: true

require "relaton/iho"

RSpec.describe Relaton::Fetch::Adapters::Iho do
  # The corpus is the published corpus's own records, seeded under data/ by the
  # shared index-only group; the repository's `generate_*.rb` scripts that
  # authored them stay in the repository.
  let(:adapter_class) { described_class }
  let(:adapter) { adapter_class.new }
  let(:ctx) { build_context(adapter) }

  let(:fixture_dir) { File.expand_path("../fixtures/iho/records", __dir__) }
  let(:fixture_root) { File.expand_path("../fixtures/iho", __dir__) }

  # One S-100 standard, its separately published Part 0 and Annex A (each keyed
  # on its component's own edition slot), S-4 and the bathymetric B-10.
  let(:written_ids) { ["B-10", "S-100", "S-100 Annex A", "S-100 Part 0", "S-4"] }
  # Every published designation parses.
  let(:unparseable_id) { nil }

  # The published rows of the repository's three indexes for the fixture
  # records: the structured `index-v3` (pubid v2), the legacy pubid-v1 hash
  # `index-v2`, and the legacy string `index-v1`.
  let(:published) do
    YAML.safe_load_file(File.join(fixture_root, "published-rows.yml"),
                        permitted_classes: [Symbol, Date, Time])
  end

  let(:legacy_v1) { File.join(fixture_root, "legacy-v1.yml") }
  let(:legacy_v2) { File.join(fixture_root, "legacy-v2.yml") }

  # The pubid-v1 child the adapter spawns. A spec cannot install pubid v1 beside
  # pubid v2, so the child is a real process that reproduces what the
  # repository's `crawler_legacy.rb` writes for this corpus: the published
  # `index-v1.yaml` and `index-v2.yaml`, copied from their fixtures. Its
  # `Gemfile.legacy` declares no gems, so the `bundle install` + `bundle exec`
  # the adapter runs stay offline.
  def write_legacy_child
    File.write(File.join(output_root, described_class::LEGACY_GEMFILE),
               "source \"https://rubygems.org\"\n")
    File.write(File.join(output_root, described_class::LEGACY_SCRIPT), <<~RUBY)
      require "fileutils"
      FileUtils.cp(#{legacy_v1.inspect}, #{described_class::LEGACY_V1.inspect})
      FileUtils.cp(#{legacy_v2.inspect}, #{described_class::LEGACY_V2.inspect})
    RUBY
  end

  it_behaves_like "a relaton-fetch adapter"
  it_behaves_like "a relaton-fetch crawl pipeline" do
    # The child has to exist before a run derives the legacy indexes. It is a
    # file in the output root, which is where the repository carries it — so it
    # is created for every example except the dry run, which writes nothing at
    # all and whose shared example asserts the tree is still empty.
    before do |example|
      write_legacy_child unless example.example_group.description == "--dry-run"
    end

    # The legacy row ids are the child's, not this process's: the published
    # string index, pinned.
    def expected_legacy_row_ids
      published["v1"].map { |row| row["id"] }
    end
  end

  describe "its declarations" do
    it "is index-only with no crawl at all: the repository's crawler is the index build" do
      expect(adapter_class.settings[:mode]).to eq(:index_only)
      expect(adapter_class.crawls?).to be(false)
    end

    it "reads through the flavor model and keys rows with Pubid::Iho" do
      expect(adapter_class.resolved_item_class).to eq(Relaton::Iho::Item)
      expect(adapter_class.pubid_class).to eq(::Pubid::Iho::Identifier)
      expect(adapter_class.settings[:default_prefix]).to eq("IHO")
    end

    it "publishes the pubid v2 index AS index-v3, with the legacy index-v1 beside it" do
      expect(adapter_class.settings[:index_name]).to eq("index-v3")
      expect(adapter_class.settings[:derives_v1]).to be(true)
      expect(adapter_class.settings[:prune]).to eq(:none)
    end
  end

  describe "#index_pubid — the record's edition on its component's slot" do
    let(:item_of) { ->(name) { Relaton::Iho::Item.from_yaml(File.read(File.join(fixture_dir, name), encoding: "UTF-8")) } }

    def key_for(item)
      printed = item.docidentifier.find(&:primary).content
      adapter.index_pubid(adapter.parse_pubid(printed), item).to_hash
    end

    it "places a component-less record's edition on the base edition" do
      expect(key_for(item_of.call("b-10_5-0-0.yaml")))
        .to eq("_type" => "pubid:iho:bathymetric", "number" => "10", "edition" => "5.0.0")
      expect(key_for(item_of.call("s-4_4-10-0.yaml")))
        .to eq("_type" => "pubid:iho:standard", "number" => "4", "edition" => "4.10.0")
    end

    it "places a component record's edition on the component's own edition slot" do
      expect(key_for(item_of.call("s-100part0_5-2-0.yaml")))
        .to eq("_type" => "pubid:iho:standard", "number" => "100", "part" => "0", "part_edition" => "5.2.0")
      expect(key_for(item_of.call("s-100annexa_5-2-0.yaml")))
        .to eq("_type" => "pubid:iho:standard", "number" => "100", "annex" => "A", "annex_edition" => "5.2.0")
    end

    it "leaves a record with no edition on its bare parse" do
      item = item_of.call("s-100_5-2-0.yaml")
      item.edition = nil

      expect(key_for(item)).to eq("_type" => "pubid:iho:standard", "number" => "100")
    end
  end

  describe "the tri-index it publishes" do
    before do
      write_legacy_child
      FileUtils.mkdir_p(File.join(output_root, "data"))
      Dir[File.join(fixture_dir, "*.yaml")].each { |path| FileUtils.cp(path, File.join(output_root, "data")) }
    end

    def crawl
      ctx = build_context(adapter_class.new)
      ctx.adapter.run(ctx)
      ctx
    end

    def rows(name)
      YAML.safe_load_file(File.join(output_root, name), permitted_classes: [Symbol, Date, Time])
    end

    it "writes the structured index-v3 rows the repository published for the fixture records" do
      crawl

      built = rows("index-v3.yaml")
      expect(built.size).to eq(published["v3"].size)
      published["v3"].each do |row|
        mine = built.find { |r| r[:file] == row["file"] }
        expect(mine[:id].transform_keys(&:to_s)).to eq(row["id"]), row["file"]
      end
    end

    it "publishes the child's legacy index-v2 (pubid-v1 hashes) with its zip and manifest" do
      crawl

      expect(rows("index-v2.yaml").map { |r| r[:file] }).to match_array(published["v2"].map { |r| r["file"] })
      script = YAML.safe_load_file(File.join(output_root, "index-v2.release.json"))
      expect(script).to include("index" => "index-v2", "count" => published["v2"].size,
                                "repository" => "relaton/relaton-data-iho")
      names = Zip::File.open(File.join(output_root, "index-v2.zip")) { |a| a.entries.map(&:name) }
      expect(names).to eq(["index-v2.yaml"])
      staged = File.readlines(File.join(output_root, ".relaton-fetch-stage.txt")).map(&:strip)
      expect(staged).to include("index-v2.yaml", "index-v2.zip", "index-v2.release.json")
    end

    it "writes the same bytes the child wrote for index-v1, so the rewrite cannot drift" do
      crawl

      expect(File.read(File.join(output_root, "index-v1.yaml"), encoding: "UTF-8"))
        .to eq(File.read(legacy_v1, encoding: "UTF-8"))
    end

    it "stages every index artifact and no record" do
      ctx = crawl

      staged = File.readlines(File.join(output_root, ".relaton-fetch-stage.txt")).map(&:strip)
      expect(staged).to include("index-v3.yaml", "index-v3.zip", "index-v3.release.json",
                                "index-v1.yaml", "index-v1.zip", "index-v2.yaml")
      expect(ctx.telemetry.count(:records_written)).to eq(0)
    end
  end

  describe "#derive_v1_rows" do
    before do
      FileUtils.mkdir_p(File.join(output_root, "data"))
      Dir[File.join(fixture_dir, "*.yaml")].each { |path| FileUtils.cp(path, File.join(output_root, "data")) }
    end

    it "runs the repository's legacy builder as a child process under a second Gemfile" do
      write_legacy_child
      ctx = build_context(adapter)

      result = adapter.derive_v1_rows(ctx)

      expect(result.map(&:first)).to eq(published["v1"].map { |row| row["id"] })
      expect(File.exist?(File.join(output_root, "index-v2.zip"))).to be(true)
      expect(log_io.string).to include("Gemfile.legacy")
      expect(log_io.string).to include("crawler_legacy.rb")
    end

    it "declines when the child wrote no row, so no legacy index is published" do
      write_legacy_child
      # A child that writes nothing: it still cleans its stale outputs, as the
      # repository's crawler does.
      File.write(File.join(output_root, described_class::LEGACY_SCRIPT), "")
      ctx = build_context(adapter)

      expect(adapter.derive_v1_rows(ctx)).to be_nil

      adapter_class.new.run(ctx)
      expect(File.exist?(File.join(output_root, "index-v1.yaml"))).to be(false)
      expect(File.exist?(File.join(output_root, "index-v1.zip"))).to be(false)
      expect(File.exist?(File.join(output_root, "index-v2.zip"))).to be(false)
      expect(log_io.string).to include("declined")
    end

    it "does not republish a stale index-v2 when the child writes nothing" do
      write_legacy_child
      File.write(File.join(output_root, "index-v2.yaml"), "---\n- :id: STALE\n  :file: data/stale.yaml\n")
      File.write(File.join(output_root, described_class::LEGACY_SCRIPT), "")

      adapter.derive_v1_rows(build_context(adapter))

      expect(File.exist?(File.join(output_root, "index-v2.yaml"))).to be(false)
    end

    it "removes a child's index-v2 when the child wrote no index-v1 row: it declines the pair" do
      write_legacy_child
      File.write(File.join(output_root, described_class::LEGACY_SCRIPT), <<~RUBY)
        require "fileutils"
        FileUtils.cp(#{legacy_v2.inspect}, #{described_class::LEGACY_V2.inspect})
      RUBY

      expect(adapter.derive_v1_rows(build_context(adapter))).to be_nil
      expect(File.exist?(File.join(output_root, "index-v2.yaml"))).to be(false)
      expect(File.exist?(File.join(output_root, "index-v2.zip"))).to be(false)
    end

    it "fails the index build when the child fails" do
      write_legacy_child
      File.write(File.join(output_root, described_class::LEGACY_SCRIPT), "abort 'pubid v1 is not installed'\n")

      expect { adapter.derive_v1_rows(build_context(adapter)) }
        .to raise_error(Relaton::Fetch::Errors::Error)
    end
  end
end

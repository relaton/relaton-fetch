# frozen_string_literal: true

require "relaton/bsh"

RSpec.describe Relaton::Fetch::Adapters::Bsh do
  # The corpus is the published corpus's own records, seeded under data/ by the
  # shared index-only group: the nine hand-curated editions and the BSH-Nr.
  # series inventory, which is not a record.
  let(:adapter_class) { described_class }
  let(:adapter) { adapter_class.new }
  let(:ctx) { build_context(adapter) }

  let(:fixture_dir) { File.expand_path("../fixtures/bsh/records", __dir__) }
  let(:fixture_root) { File.expand_path("../fixtures/bsh", __dir__) }
  let(:written_ids) do
    %w[BSH\ 20001 BSH\ 20005 BSH\ 20061 BSH\ 2010 BSH\ 2011
       BSH\ 2155 BSH\ 4001 BSH\ 4003 BSH\ 5000]
  end
  # Every published designation parses.
  let(:unparseable_id) { nil }

  # The repository's published index-v2, verbatim.
  let(:published_rows) do
    YAML.safe_load_file(File.join(fixture_root, "published-index-v2.yml"),
                        permitted_classes: [Symbol, Date, Time])
  end

  it_behaves_like "a relaton-fetch adapter"
  it_behaves_like "a relaton-fetch crawl pipeline"

  describe "its declarations" do
    it "is index-only with no crawl at all: the records are hand-curated" do
      expect(adapter_class.settings[:mode]).to eq(:index_only)
      expect(adapter_class.crawls?).to be(false)
    end

    it "reads through the flavor model and keys rows with Pubid::Bsh" do
      expect(adapter_class.resolved_item_class).to eq(Relaton::Bsh::Item)
      expect(adapter_class.pubid_class).to eq(::Pubid::Bsh::Identifier)
      expect(adapter_class.settings[:default_prefix]).to eq("BSH")
    end

    it "publishes index-v2 only, and no legacy sibling" do
      expect(adapter_class.settings[:index_name]).to eq("index-v2")
      expect(adapter_class.settings[:derives_v1]).to be(false)
      expect(adapter_class.settings[:prune]).to eq(:none)
    end
  end

  describe "the index it publishes" do
    before do
      FileUtils.mkdir_p(File.join(output_root, "data"))
      Dir[File.join(fixture_dir, "*.yaml")].each { |path| FileUtils.cp(path, File.join(output_root, "data")) }
    end

    def crawl
      ctx = build_context(adapter_class.new)
      ctx.adapter.run(ctx)
      ctx
    end

    it "writes the rows the repository published, one per edition, and none for the series inventory" do
      crawl

      built = YAML.safe_load_file(File.join(output_root, "index-v2.yaml"),
                                  permitted_classes: [Symbol, Date, Time])
      expect(built.size).to eq(published_rows.size)
      published_rows.each do |row|
        mine = built.find { |r| r[:file] == row[:file] }
        expect(mine[:id].transform_keys(&:to_s)).to eq(row[:id].transform_keys(&:to_s)), row[:file]
      end
      expect(built.map { |r| r[:file] }).not_to include("data/series.yaml")
    end

    it "excludes the series inventory from index_paths, and leaves it out of the unindexed list" do
      ctx = crawl

      expect(adapter.index_paths(ctx).map { |p| File.basename(p) }).not_to include(described_class::SERIES_FILE)
      expect(File.exist?(File.join(ctx.store.dir, described_class::SERIES_FILE))).to be(true)
      expect(ctx.telemetry.list(:unindexed)).to be_empty
    end
  end
end

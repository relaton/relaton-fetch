# frozen_string_literal: true

require "fileutils"
require "relaton/gost"

RSpec.describe Relaton::Fetch::Adapters::Gost do
  # The corpus is the published corpus's own records, seeded under data/ by the
  # shared index-only group; the crawl that produced them is the repository's
  # `exe/gost-fetch`, which this adapter does not replace.
  let(:adapter_class) { described_class }
  let(:adapter) { adapter_class.new }
  let(:ctx) { build_context(adapter) }

  before do
    FileUtils.mkdir_p(ctx.store.dir)
    Dir[File.join(fixture_dir, "*.yaml")].sort.each { |p| FileUtils.cp(p, ctx.store.dir) }
  end

  let(:fixture_dir) { File.expand_path("../fixtures/gost/records", __dir__) }
  let(:written_ids) { %w[GOST\ 1.0-2015 GOST\ 1.0-92 GOST\ 1.1-2002 GOST\ 10222-3-2009] }
  # Every designation in the published corpus parses.
  let(:unparseable_id) { nil }

  it_behaves_like "a relaton-fetch adapter"
  it_behaves_like "a relaton-fetch crawl pipeline"

  describe "its declarations" do
    it "is index-only: the crawl is the repository's own exe/gost-fetch" do
      expect(adapter_class.settings[:mode]).to eq(:index_only)
      expect(adapter_class.crawls?).to be(true)
    end

    it "reads through the flavor model and keys rows with Pubid::Gost" do
      expect(adapter_class.resolved_item_class).to eq(Relaton::Gost::Item)
      expect(adapter_class.pubid_class).to eq(::Pubid::Gost::Identifier)
      expect(adapter_class.settings[:default_prefix]).to eq("GOST")
    end

    it "derives the legacy index, which is the printed designation" do
      expect(adapter_class.settings[:derives_v1]).to be(true)
    end
  end

  describe "the rows the repository's indexer lost" do
    # The repository parsed `item.id` (`GOST-10222-3-2009`) back into a
    # designation with a regex that fails on a part number, so its published
    # index-v2 has no row for this record while index-v1 does. Parsing the
    # printed designation — what the transform was reconstructing — files it.
    it "indexes a part-numbered record the published index-v2 lacks, under the printed designation" do
      Relaton::Fetch::IndexBuilder.new(adapter, ctx).build

      rows = YAML.safe_load_file(ctx.index_path, permitted_classes: [Date, Symbol])
      row = rows.find { |r| r[:file] == "data/gost-10222-3-2009.yaml" }
      expect(row[:id]["_type"]).to eq("pubid:gost:interstate-standard")
      expect(row[:id]["number"]).to eq("10222-3")
      expect(row[:id]["year"]).to eq("2009")
    end
  end
end

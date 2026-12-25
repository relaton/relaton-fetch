# frozen_string_literal: true

# The flavor's fetcher, which the adapter requires inside `#fetch` (relaton
# lazy-loads it). Naming the constant in a spec loads it the same way.
require "relaton/itu/data_fetcher"

RSpec.describe Relaton::Fetch::Adapters::ItuR do
  include_context "a passthrough source"

  # The fixture corpus is the published corpus's own serialization, copied from
  # relaton-data-itu-r: three Recommendations and one Question. Every published
  # designation parses, so the corpus holds no "reported, never dropped" case.
  let(:adapter_class) { described_class }
  let(:flavor_fetcher) { Relaton::Itu::DataFetcher }

  let(:written_ids) do
    [
      "ITU-R 136/6:",
      "ITU-R P.581-2",
      "ITU-R R.20",
      "ITU-R TF.536-0",
    ]
  end
  let(:unparseable_id) { nil }
  let(:crawl_options) { {} }

  it_behaves_like "a relaton-fetch adapter"
  it_behaves_like "a relaton-fetch crawl pipeline"

  describe "its declarations" do
    it "is a passthrough whose source names the sector it harvests" do
      # `Relaton::Itu::DataFetcher#fetch` reads it: "itu-t" would harvest the
      # other sector's recommendations.
      expect(adapter_class.settings[:mode]).to eq(:passthrough)
      expect(adapter_class.settings[:sources]).to eq(%w[itu-r])
    end

    it "declares the ITU flavor, because the slug is not the flavor name" do
      # `Relaton::ItuR` does not exist: deriving either class from the dataset
      # slug would answer nil and every record would be unindexed.
      expect(adapter_class.resolved_item_class).to eq(Relaton::Itu::Item)
      expect(adapter_class.pubid_class).to eq(::Pubid::Itu::Identifier)
      expect(adapter_class.settings[:default_prefix]).to eq("ITU-R")
    end

    it "derives no legacy index, because the committed index-v1 is frozen" do
      # The repository derives index-v2 FROM that file offline (gen_index.rb).
      expect(adapter_class.settings[:derives_v1]).to be(false)
    end
  end

  describe "#fetch" do
    let(:adapter) { adapter_class.new }
    let(:ctx) { build_context(adapter) }

    it "hands the fetcher `prune: true` and the sector's source name" do
      record = adapter.enumerate(ctx).first

      adapter.fetch(record, ctx)

      expect(source_calls.first.source).to eq("itu-r")
      expect(source_calls.first.opts).to include(prune: true, format: "yaml")
    end
  end
end

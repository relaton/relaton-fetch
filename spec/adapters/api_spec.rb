# frozen_string_literal: true

require "relaton/api"

RSpec.describe Relaton::Fetch::Adapters::Api do
  # The corpus is the four fixture records the repository holds — built with the
  # flavor's own model, since no producer can read API's catalogue yet — seeded
  # under data/ by the shared index-only group.
  let(:adapter_class) { described_class }
  let(:adapter) { adapter_class.new }
  let(:ctx) { build_context(adapter) }

  let(:fixture_dir) { File.expand_path("../fixtures/api/records", __dir__) }
  let(:written_ids) { %w[API\ SPEC\ 5L API\ RP\ 14C API\ TR\ 1142 API\ STD\ 650] }
  # Every designation in the corpus parses; the two the grammar cannot read yet
  # (`API Publ 4704`, `API MPMS 14.1`) are not in it.
  let(:unparseable_id) { nil }

  it_behaves_like "a relaton-fetch adapter"
  it_behaves_like "a relaton-fetch crawl pipeline"

  describe "its declarations" do
    it "is index-only: API publishes no catalogue a crawler can read" do
      expect(adapter_class.settings[:mode]).to eq(:index_only)
      expect(adapter_class.crawls?).to be(true)
    end

    it "reads through the flavor model and keys rows with Pubid::Api" do
      expect(adapter_class.resolved_item_class).to eq(Relaton::Api::Item)
      expect(adapter_class.pubid_class).to eq(::Pubid::Api::Identifier)
      expect(adapter_class.settings[:default_prefix]).to eq("API")
    end

    it "publishes no legacy index, because the repository postdates the migration" do
      expect(adapter_class.settings[:derives_v1]).to be(false)
    end

    it "never prunes: an index-only run enumerates nothing by design" do
      expect(adapter_class.settings[:prune]).to eq(:none)
    end
  end
end

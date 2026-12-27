# frozen_string_literal: true

require "relaton/ashrae"

RSpec.describe Relaton::Fetch::Adapters::Ashrae do
  # The corpus is the three fixture records the repository would hold — built
  # with the flavor's own model, since no producer can read ASHRAE's catalogue
  # (www.ashrae.org answers every request with a Cloudflare challenge) — seeded
  # under data/ by the shared index-only group.
  let(:adapter_class) { described_class }
  let(:adapter) { adapter_class.new }
  let(:ctx) { build_context(adapter) }

  let(:fixture_dir) { File.expand_path("../fixtures/ashrae/records", __dir__) }
  let(:written_ids) do
    %w[ASHRAE\ Guideline\ 36-2018 ASHRAE\ Standard\ 62.1-2022 ASHRAE\ Standard\ 90.1-2019]
  end
  # Every designation in the corpus parses; the forms the grammar cannot read
  # (`ASHRAE 62.1-2022 addendum a`, `ASHRAE 1581-RP`) are not in it.
  let(:unparseable_id) { nil }

  it_behaves_like "a relaton-fetch adapter"
  it_behaves_like "a relaton-fetch crawl pipeline"

  describe "its declarations" do
    it "is index-only: ASHRAE publishes no catalogue a crawler can read" do
      expect(adapter_class.settings[:mode]).to eq(:index_only)
      expect(adapter_class.crawls?).to be(true)
    end

    it "reads through the flavor model and keys rows with Pubid::Ashrae" do
      expect(adapter_class.resolved_item_class).to eq(Relaton::Ashrae::Item)
      expect(adapter_class.pubid_class).to eq(::Pubid::Ashrae::Identifier)
      expect(adapter_class.settings[:default_prefix]).to eq("ASHRAE")
    end

    it "publishes no legacy index, because the repository postdates the migration" do
      expect(adapter_class.settings[:derives_v1]).to be(false)
    end

    it "never prunes: an index-only run enumerates nothing by design" do
      expect(adapter_class.settings[:prune]).to eq(:none)
    end
  end
end

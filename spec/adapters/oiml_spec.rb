# frozen_string_literal: true

require "relaton/oiml"

RSpec.describe Relaton::Fetch::Adapters::Oiml do
  # The corpus is the published corpus's own records, seeded under data/ by the
  # shared index-only group; the crawl that produced them is the repository's
  # `exe/oiml-fetch`, which this adapter does not replace.
  let(:adapter_class) { described_class }
  let(:adapter) { adapter_class.new }
  let(:ctx) { build_context(adapter) }

  let(:fixture_dir) { File.expand_path("../fixtures/oiml/records", __dir__) }
  let(:written_ids) { %w[OIML\ B\ 10-1:2004+Amendment:2006\ (E) OIML\ Bulletin OIML\ Bulletin\ 1960 OIML\ R\ 100-1:2013] }
  # Every designation in the published corpus parses.
  let(:unparseable_id) { nil }

  it_behaves_like "a relaton-fetch adapter"
  it_behaves_like "a relaton-fetch crawl pipeline"

  describe "its declarations" do
    it "is index-only: the crawl is the repository's own exe/oiml-fetch" do
      expect(adapter_class.settings[:mode]).to eq(:index_only)
      expect(adapter_class.crawls?).to be(true)
    end

    it "reads through the flavor model and keys rows with Pubid::Oiml" do
      expect(adapter_class.resolved_item_class).to eq(Relaton::Oiml::Item)
      expect(adapter_class.pubid_class).to eq(::Pubid::Oiml::Identifier)
      expect(adapter_class.settings[:default_prefix]).to eq("OIML")
    end

    it "derives the legacy index, which is the printed designation" do
      expect(adapter_class.settings[:derives_v1]).to be(true)
    end
  end
end

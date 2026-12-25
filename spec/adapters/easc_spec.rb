# frozen_string_literal: true

require "relaton/easc"

RSpec.describe Relaton::Fetch::Adapters::Easc do
  # The corpus is the published corpus's own records, seeded under data/ by the
  # shared index-only group; the crawl that produced them is the repository's
  # `exe/easc-fetch`, which this adapter does not replace.
  let(:adapter_class) { described_class }
  let(:adapter) { adapter_class.new }
  let(:ctx) { build_context(adapter) }

  let(:fixture_dir) { File.expand_path("../fixtures/easc/records", __dir__) }
  let(:written_ids) { %w[ПМГ\ 02-2008 ПМГ\ 02-93 ПМГ\ 03-2011 РМГ\ 10-94 РМГ\ 100-2010] }
  # Every designation in the published corpus parses.
  let(:unparseable_id) { nil }

  it_behaves_like "a relaton-fetch adapter"
  it_behaves_like "a relaton-fetch crawl pipeline"

  describe "its declarations" do
    it "is index-only: the crawl is the repository's own exe/easc-fetch" do
      expect(adapter_class.settings[:mode]).to eq(:index_only)
      expect(adapter_class.crawls?).to be(true)
    end

    it "reads through the flavor model and keys rows with Pubid::Easc" do
      expect(adapter_class.resolved_item_class).to eq(Relaton::Easc::Item)
      expect(adapter_class.pubid_class).to eq(::Pubid::Easc::Identifier)
      expect(adapter_class.settings[:default_prefix]).to eq("EASC")
    end

    it "derives the legacy index, which is the Cyrillic printed designation" do
      expect(adapter_class.settings[:derives_v1]).to be(true)
    end
  end
end

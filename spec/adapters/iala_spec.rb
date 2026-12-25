# frozen_string_literal: true

require "relaton/iala"

RSpec.describe Relaton::Fetch::Adapters::Iala do
  # The corpus is the published corpus's own records, seeded under data/ by the
  # shared index-only group; the crawl that produced them is the repository's
  # `exe/iala-fetch`, which this adapter does not replace.
  let(:adapter_class) { described_class }
  let(:adapter) { adapter_class.new }
  let(:ctx) { build_context(adapter) }

  let(:fixture_dir) { File.expand_path("../fixtures/iala/records", __dir__) }
  let(:written_ids) { %w[IALA\ 14th-iala-symposium-report\ (E) IALA\ M0001\ Ed\ 9.0\ (E) IALA\ M0001\ Ed\ 9.0 IALA\ R0101\ Ed\ 2\ (S) IALA\ R0101\ Ed\ 3.0] }
  # Every designation in the published corpus parses.
  let(:unparseable_id) { nil }

  it_behaves_like "a relaton-fetch adapter"
  it_behaves_like "a relaton-fetch crawl pipeline"

  describe "its declarations" do
    it "is index-only: the crawl is the repository's own exe/iala-fetch" do
      expect(adapter_class.settings[:mode]).to eq(:index_only)
      expect(adapter_class.crawls?).to be(true)
    end

    it "reads through the flavor model and keys rows with Pubid::Iala" do
      expect(adapter_class.resolved_item_class).to eq(Relaton::Iala::Item)
      expect(adapter_class.pubid_class).to eq(::Pubid::Iala::Identifier)
      expect(adapter_class.settings[:default_prefix]).to eq("IALA")
    end

    it "derives the legacy index, which is the printed designation" do
      expect(adapter_class.settings[:derives_v1]).to be(true)
    end
  end
end

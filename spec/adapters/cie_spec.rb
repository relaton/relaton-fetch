# frozen_string_literal: true

# The flavor's fetcher, which the adapter requires inside `#fetch` (relaton
# lazy-loads it). Naming the constant in a spec loads it the same way.
require "relaton/cie/data_fetcher"

RSpec.describe Relaton::Fetch::Adapters::Cie do
  include_context "a passthrough source"

  # The fixture corpus is the published corpus's own serialization, copied from
  # relaton-data-cie: four designations `Pubid::Cie` reads, and one it cannot
  # (`CIE PO05 Pages 224-229` — a conference-paper bundle, not a standard).
  let(:adapter_class) { described_class }
  let(:flavor_fetcher) { Relaton::Cie::DataFetcher }

  let(:written_ids) do
    [
      "CIE 210:2014",
      "CIE ISO/CIE TR 3092:2023",
      "CIE PO05 Pages 224-229",
      "CIE x006-1991",
      "CIE x040:2014",
    ]
  end
  let(:unparseable_id) { "CIE PO05 Pages 224-229" }
  let(:refuses_empty_corpus) { false }
  let(:crawl_options) { {} }

  it_behaves_like "a relaton-fetch adapter"
  it_behaves_like "a relaton-fetch crawl pipeline"

  describe "its declarations" do
    it "is a passthrough over the one source the fetcher crawls" do
      expect(adapter_class.settings[:mode]).to eq(:passthrough)
      expect(adapter_class.settings[:sources]).to eq(%w[cie])
    end

    it "wraps the CIE flavor's model and pubid grammar" do
      expect(adapter_class.resolved_item_class).to eq(Relaton::Cie::Item)
      expect(adapter_class.pubid_class).to eq(::Pubid::Cie::Identifier)
      expect(adapter_class.settings[:default_prefix]).to eq("CIE")
    end

    it "derives no legacy index, because the committed index-v1 is frozen" do
      expect(adapter_class.settings[:derives_v1]).to be(false)
    end

    it "prunes behind the guard, and leaves the deletions to the fetcher" do
      # `Relaton::Cie::DataFetcher.fetch(prune: true)` deletes what the run did
      # not write behind its own 90% ratio guard; the pipeline deletes nothing
      # of its own in this mode.
      expect(adapter_class.settings[:prune]).to eq(:guard)
      expect(adapter_class.settings[:prune_unwritten]).to be(false)
    end
  end

  describe "#fetch" do
    let(:adapter) { adapter_class.new }
    let(:ctx) { build_context(adapter) }

    it "hands the fetcher `prune: true`, exactly as the repository's crawler.rb does" do
      record = adapter.enumerate(ctx).first

      adapter.fetch(record, ctx)

      expect(source_calls.first.source).to eq("cie")
      expect(source_calls.first.opts).to include(prune: true, format: "yaml")
    end

    it "names the Techstreet search the fetcher walks" do
      record = adapter.enumerate(ctx).first

      expect(record.url).to start_with(Relaton::Cie::DataFetcher::URL.sub(/\?page=.*\z/, ""))
    end
  end

  describe "its unparseable designations" do
    it "keeps the corpus's own miss out of index-v2 and in the report" do
      # The published corpus carries eleven of these (conference volumes, CIE
      # "PS" and "TN" series); a spec that says the grammar reads them is a spec
      # that has stopped covering the reported-never-dropped path.
      expect { ::Pubid::Cie::Identifier.parse(unparseable_id) }
        .to raise_error(StandardError, /parse|match/i)
    end
  end
end

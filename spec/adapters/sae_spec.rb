# frozen_string_literal: true

# The flavor's fetcher, which the adapter requires inside `#fetch` (relaton
# lazy-loads it). Naming the constant in a spec loads it the same way.
require "relaton/sae/data_fetcher"

RSpec.describe Relaton::Fetch::Adapters::Sae do
  include_context "a passthrough source"

  # The fixture corpus is the published corpus's own serialization, copied from
  # relaton-data-sae: an aerospace report, an air-information report and three
  # revisions of one AIR. Every published designation parses — pubid has since
  # learned the `CP*` collected papers and one-off codes the crawler used to
  # report — so the corpus holds no "reported, never dropped" case.
  let(:adapter_class) { described_class }
  let(:flavor_fetcher) { Relaton::Sae::DataFetcher }

  let(:written_ids) do
    [
      "SAE AE4L-78",
      "SAE AIR1044",
      "SAE AIR1047",
      "SAE AIR1047A",
      "SAE AIR1047B",
    ]
  end
  let(:unparseable_id) { nil }
  let(:crawl_options) { {} }

  it_behaves_like "a relaton-fetch adapter"
  it_behaves_like "a relaton-fetch crawl pipeline"

  describe "its declarations" do
    it "is a passthrough over the Crossref source the fetcher validates" do
      expect(adapter_class.settings[:mode]).to eq(:passthrough)
      expect(adapter_class.settings[:sources]).to eq(%w[sae-crossref])
    end

    it "wraps the SAE flavor's model and pubid grammar" do
      expect(adapter_class.resolved_item_class).to eq(Relaton::Sae::Item)
      expect(adapter_class.pubid_class).to eq(::Pubid::Sae::Identifier)
      expect(adapter_class.settings[:default_prefix]).to eq("SAE")
    end

    it "publishes no legacy index, because the repository postdates the migration" do
      expect(adapter_class.settings[:derives_v1]).to be(false)
    end

    it "prunes behind the guard, and leaves the deletions to the fetcher" do
      expect(adapter_class.settings[:prune]).to eq(:guard)
      expect(adapter_class.settings[:prune_unwritten]).to be(false)
    end
  end

  describe "#fetch" do
    let(:adapter) { adapter_class.new }
    let(:ctx) { build_context(adapter) }

    it "hands the fetcher `sae-crossref` and `prune: true`, as the crawler.rb does" do
      record = adapter.enumerate(ctx).first

      adapter.fetch(record, ctx)

      expect(source_calls.first.source).to eq("sae-crossref")
      expect(source_calls.first.opts).to include(prune: true, format: "yaml")
    end

    it "names the Crossref prefix the fetcher walks" do
      record = adapter.enumerate(ctx).first

      expect(record.url).to eq(Relaton::Sae::DataFetcher::URL)
    end
  end

  describe "its source string" do
    it "is the only one the released flavor's fetcher accepts" do
      # relaton-data-sae pins a *released* relaton, so this is the check that
      # keeps the adapter honest against it: the fetcher raises ArgumentError
      # for any other source, and the adapter declares exactly this one.
      expect(Relaton::Sae::DataFetcher::SOURCES).to eq(%w[sae-crossref])
      expect(adapter_class.settings[:sources]).to eq(Relaton::Sae::DataFetcher::SOURCES)
    end
  end
end

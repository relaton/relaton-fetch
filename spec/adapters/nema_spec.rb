# frozen_string_literal: true

# The flavor's fetcher, which the adapter requires inside `#fetch` (relaton
# lazy-loads it). Naming the constant in a spec loads it the same way.
require "relaton/nema/data_fetcher"

RSpec.describe Relaton::Fetch::Adapters::Nema do
  include_context "a passthrough source"

  # The fixture corpus is the published corpus's own serialization, copied from
  # relaton-data-nema: three designations `Pubid::Nema` reads, and one it cannot
  # (`C136.56-2022` — the store prints a designation with no NEMA token). The
  # published corpus is 927 records of which 253 are like that: they are written
  # to data/, left out of index-v2 and reported as crawl errors.
  let(:adapter_class) { described_class }
  let(:flavor_fetcher) { Relaton::Nema::DataFetcher }

  let(:written_ids) do
    [
      "ANSI NEMA MW 01000-2025",
      "C136.56-2022",
      "NEMA ABP 5-2015",
      "NEMA CG 2-2004",
    ]
  end
  let(:unparseable_id) { "C136.56-2022" }
  let(:crawl_options) { {} }

  it_behaves_like "a relaton-fetch adapter"
  it_behaves_like "a relaton-fetch crawl pipeline"

  describe "its declarations" do
    it "is a passthrough over the storefront source the fetcher validates" do
      expect(adapter_class.settings[:mode]).to eq(:passthrough)
      expect(adapter_class.settings[:sources]).to eq(%w[nema-store])
    end

    it "wraps the NEMA flavor's model and pubid grammar" do
      expect(adapter_class.resolved_item_class).to eq(Relaton::Nema::Item)
      expect(adapter_class.pubid_class).to eq(::Pubid::Nema::Identifier)
      expect(adapter_class.settings[:default_prefix]).to eq("NEMA")
    end

    it "publishes no legacy index, because the repository postdates the migration" do
      expect(adapter_class.settings[:derives_v1]).to be(false)
    end
  end

  describe "#fetch" do
    let(:adapter) { adapter_class.new }
    let(:ctx) { build_context(adapter) }

    it "hands the fetcher `nema-store` and `prune: true`, as the crawler.rb does" do
      record = adapter.enumerate(ctx).first

      adapter.fetch(record, ctx)

      expect(source_calls.first.source).to eq("nema-store")
      expect(source_calls.first.opts).to include(prune: true, format: "yaml")
    end
  end

  describe "its unparseable designations" do
    it "keep the corpus's own miss out of index-v2 and in the report" do
      expect { ::Pubid::Nema::Identifier.parse(unparseable_id) }
        .to raise_error(StandardError, /parse|match/i)
    end
  end
end

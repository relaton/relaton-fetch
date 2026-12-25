# frozen_string_literal: true

# The flavor's fetcher, which the adapter requires inside `#fetch` (relaton
# lazy-loads it). Naming the constant in a spec loads it the same way.
require "relaton/jis/data_fetcher"

RSpec.describe Relaton::Fetch::Adapters::Jis do
  include_context "a passthrough source"

  # The fixture corpus is the published corpus's own serialization, copied from
  # relaton-data-jis. Every published designation parses (the fourteen WES ids
  # that older pubids rejected parse from 2.0.25), so the corpus holds no
  # "reported, never dropped" case.
  let(:adapter_class) { described_class }
  let(:flavor_fetcher) { Relaton::Jis::DataFetcher }

  let(:written_ids) do
    [
      "JIS H 3301:1966",
      "JIS H 3501:1966",
      "JIS S 2015:1956",
      "JIS Z 6404",
    ]
  end
  let(:unparseable_id) { nil }
  let(:refuses_empty_corpus) { true }
  let(:crawl_options) { {} }

  it_behaves_like "a relaton-fetch adapter"
  it_behaves_like "a relaton-fetch crawl pipeline"

  describe "its declarations" do
    it "is a passthrough over the one source the fetcher crawls" do
      expect(adapter_class.settings[:mode]).to eq(:passthrough)
      expect(adapter_class.settings[:sources]).to eq(%w[jis])
    end

    it "wraps the JIS flavor's model and pubid grammar" do
      expect(adapter_class.resolved_item_class).to eq(Relaton::Jis::Item)
      expect(adapter_class.pubid_class).to eq(::Pubid::Jis::Identifier)
      expect(adapter_class.settings[:default_prefix]).to eq("JIS")
    end

    it "derives the legacy index from the data the fetch just wrote" do
      expect(adapter_class.settings[:derives_v1]).to be(true)
    end
  end

  describe "#fetch" do
    let(:adapter) { adapter_class.new }
    let(:ctx) { build_context(adapter) }

    it "hands the fetcher `prune: true`, exactly as the repository's crawler.rb does" do
      record = adapter.enumerate(ctx).first

      adapter.fetch(record, ctx)

      expect(source_calls.first.source).to eq("jis")
      expect(source_calls.first.opts).to include(prune: true, format: "yaml")
    end

    it "names the Webdesk books index the fetcher holds a session against" do
      record = adapter.enumerate(ctx).first

      expect(record.url).to eq(Relaton::Jis::DataFetcher::URL)
    end
  end

  describe "#derive_v1_rows" do
    let(:adapter) { adapter_class.new }
    let(:ctx) { build_context(adapter) }

    it "refuses a corpus none of whose records yields a usable id" do
      # The crawl itself succeeded, so the prune behind it has already run: a
      # legacy index published over an unreadable corpus would be empty.
      FileUtils.mkdir_p(ctx.store.dir)
      File.write(File.join(ctx.store.dir, "unreadable.yaml"), "id: unreadable\ndocidentifier: []\n")

      expect { adapter.derive_v1_rows(ctx) }
        .to raise_error(Relaton::Fetch::Errors::IndexBuildError, /no record under data\/ has a usable id/)
    end
  end
end

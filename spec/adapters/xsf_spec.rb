# frozen_string_literal: true

# The flavor's fetcher, which the adapter requires inside `#fetch` (relaton
# lazy-loads it). Naming the constant in a spec loads it the same way.
require "relaton/xsf/data_fetcher"

RSpec.describe Relaton::Fetch::Adapters::Xsf do
  include_context "a passthrough source"

  # The fixture corpus is the published corpus's own serialization, copied from
  # relaton-data-xsf. An XEP identifier is a publisher and a number, so every
  # published designation parses — including the two the crawled source
  # contributes that are not documents (`XEP README`, `XEP xxxx`), which current
  # pubid reads and older revisions rejected.
  let(:adapter_class) { described_class }
  let(:flavor_fetcher) { Relaton::Xsf::DataFetcher }

  let(:written_ids) do
    [
      "XEP 0283",
      "XEP 0341",
      "XEP 0342",
      "XEP 0449",
    ]
  end
  let(:unparseable_id) { nil }
  let(:crawl_options) { {} }

  it_behaves_like "a relaton-fetch adapter"
  it_behaves_like "a relaton-fetch crawl pipeline"

  describe "its declarations" do
    it "is a passthrough over the one source the fetcher crawls" do
      expect(adapter_class.settings[:mode]).to eq(:passthrough)
      expect(adapter_class.settings[:sources]).to eq(%w[xsf])
    end

    it "wraps the XSF flavor's model and pubid grammar" do
      expect(adapter_class.resolved_item_class).to eq(Relaton::Xsf::Item)
      expect(adapter_class.pubid_class).to eq(::Pubid::Xsf::Identifier)
      expect(adapter_class.settings[:default_prefix]).to eq("XEP")
    end

    it "derives the legacy index, which holds every document" do
      expect(adapter_class.settings[:derives_v1]).to be(true)
    end
  end

  describe "#fetch" do
    let(:adapter) { adapter_class.new }
    let(:ctx) { build_context(adapter) }

    it "hands the fetcher `prune: true`, exactly as the repository's crawler.rb does" do
      record = adapter.enumerate(ctx).first

      adapter.fetch(record, ctx)

      expect(source_calls.first.source).to eq("xsf")
      expect(source_calls.first.opts).to include(prune: true, format: "yaml")
    end

    it "names the XEP reference list the fetcher reads" do
      record = adapter.enumerate(ctx).first

      expect(record.url).to eq("https://xmpp.org/extensions/refs/")
    end
  end

  describe "#derive_v1_rows" do
    let(:adapter) { adapter_class.new }
    let(:ctx) { build_context(adapter) }

    it "keys each row on the designation, which is the whole XEP identifier" do
      FileUtils.mkdir_p(ctx.store.dir)
      File.write(File.join(ctx.store.dir, "xep-0283.yaml"),
                 File.read(File.join(fixture_dir, "records", "xep-0283.yaml"), encoding: "UTF-8"))

      expect(adapter.derive_v1_rows(ctx)).to eq([["XEP 0283", "data/xep-0283.yaml"]])
    end

    it "refuses a corpus none of whose records yields a usable id" do
      FileUtils.mkdir_p(ctx.store.dir)
      File.write(File.join(ctx.store.dir, "unreadable.yaml"), "id: unreadable\ndocidentifier: []\n")

      expect { adapter.derive_v1_rows(ctx) }
        .to raise_error(Relaton::Fetch::Errors::IndexBuildError, /no record under data\/ has a usable id/)
    end
  end
end

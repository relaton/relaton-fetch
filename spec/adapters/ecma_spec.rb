# frozen_string_literal: true

# The flavor's fetcher, which the adapter requires inside `#fetch` (relaton
# lazy-loads it). Naming the constant in a spec loads it the same way.
require "relaton/ecma/data_fetcher"

RSpec.describe Relaton::Fetch::Adapters::Ecma do
  include_context "a passthrough source"

  # The fixture corpus is the published corpus's own serialization, copied from
  # relaton-data-ecma: a standard, a technical report and two mementos. Every
  # published designation parses, so the corpus holds no "reported, never
  # dropped" case — and none of the 809 published pubids carries an edition or a
  # volume, so the split below is covered by #legacy_row_id rather than by data.
  let(:adapter_class) { described_class }
  let(:flavor_fetcher) { Relaton::Ecma::DataFetcher }

  let(:written_ids) do
    [
      "ECMA-100",
      "ECMA MEM/2000",
      "ECMA MEM/2001",
      "ECMA TR/100",
    ]
  end
  let(:unparseable_id) { nil }
  let(:refuses_empty_corpus) { false }
  let(:crawl_options) { {} }

  it_behaves_like "a relaton-fetch adapter"
  it_behaves_like "a relaton-fetch crawl pipeline"

  describe "its declarations" do
    it "is a passthrough over one source: the fetcher takes no source name" do
      # The site's three sections (standards, technical reports, mementos) are
      # the fetcher's own business — `SOURCES` is a list it walks internally.
      expect(adapter_class.settings[:mode]).to eq(:passthrough)
      expect(adapter_class.settings[:sources]).to eq(%w[ecma])
    end

    it "wraps the ECMA flavor's model and pubid grammar" do
      expect(adapter_class.resolved_item_class).to eq(Relaton::Ecma::Item)
      expect(adapter_class.pubid_class).to eq(::Pubid::Ecma::Identifier)
      expect(adapter_class.settings[:default_prefix]).to eq("ECMA")
    end

    it "derives the legacy index from the structured one" do
      expect(adapter_class.settings[:derives_v1]).to be(true)
    end
  end

  describe "#fetch" do
    let(:adapter) { adapter_class.new }
    let(:ctx) { build_context(adapter) }

    it "hands the fetcher `prune: true`, exactly as the repository's crawler.rb does" do
      record = adapter.enumerate(ctx).first

      adapter.fetch(record, ctx)

      expect(source_calls.first.source).to eq("ecma")
      expect(source_calls.first.opts).to include(prune: true, format: "yaml")
    end
  end

  describe "#legacy_row_id" do
    let(:adapter) { adapter_class.new }

    it "splits an edition-bearing identifier into a bare id and its edition" do
      pubid = ::Pubid::Ecma::Identifier.parse("ECMA-262 ed 5")

      expect(adapter.legacy_row_id(pubid)).to eq(id: "ECMA-262", ed: "5")
    end

    it "omits an absent edition and volume rather than storing nil" do
      # What every published record looks like today: 809 of 809.
      pubid = ::Pubid::Ecma::Identifier.parse("ECMA MEM/2000")

      expect(adapter.legacy_row_id(pubid)).to eq(id: "ECMA MEM/2000")
    end
  end

  describe "#derive_v1_rows" do
    let(:adapter) { adapter_class.new }
    let(:ctx) { build_context(adapter) }

    it "derives one legacy row per structured row, from the index just written" do
      FileUtils.mkdir_p(ctx.store.dir)
      name = "ecma-mem-2000"
      File.write(File.join(ctx.store.dir, "#{name}.yaml"),
                 File.read(File.join(fixture_dir, "records", "#{name}.yaml"), encoding: "UTF-8"))
      Relaton::Fetch::IndexBuilder.new(adapter_class.new, ctx).build

      rows = adapter.derive_v1_rows(ctx)

      expect(rows).to eq([[{ id: "ECMA MEM/2000" }, "data/#{name}.yaml"]])
    end

    it "declines when there is no structured index to derive from" do
      expect(adapter.derive_v1_rows(ctx)).to be_nil
    end

    it "writes no index-v1 when it declines, leaving a committed copy untouched" do
      stand_in_for(flavor_fetcher, [])         # a source that answered nothing
      committed = File.join(output_root, "index-v1.yaml")
      File.write(committed, "---\n- :id: PUBLISHED ROW\n  :file: data/published.yaml\n")

      adapter_class.new.run(build_context(adapter_class.new))

      expect(File.read(committed)).to eq("---\n- :id: PUBLISHED ROW\n  :file: data/published.yaml\n")
      expect(File.exist?(File.join(output_root, "index-v1.zip"))).to be(false)
      expect(log_io.string).to include("declined")
    end
  end
end

# frozen_string_literal: true

# The flavor's fetcher, which the adapter requires inside `#fetch` (relaton
# lazy-loads it). Naming the constant in a spec loads it the same way.
require "relaton/calconnect/data_fetcher"

RSpec.describe Relaton::Fetch::Adapters::Calconnect do
  include_context "a passthrough source"

  # The fixture corpus is the published corpus's own serialization, copied from
  # relaton-data-calconnect: a numbered standard, a dated one, a series `A`
  # administrative directive and a short code. Every published designation
  # parses, so the corpus holds no "reported, never dropped" case.
  let(:adapter_class) { described_class }
  let(:flavor_fetcher) { Relaton::Calconnect::DataFetcher }

  let(:written_ids) do
    [
      "CC 11001:2024",
      "CC 18011:2018",
      "CC 36010:2026",
      "CC 6900:2019",
      "CC/A 0001:2000",
    ]
  end
  let(:unparseable_id) { nil }
  let(:crawl_options) { {} }

  it_behaves_like "a relaton-fetch adapter"
  it_behaves_like "a relaton-fetch crawl pipeline"

  describe "its declarations" do
    it "is a passthrough over the one source the fetcher crawls" do
      expect(adapter_class.settings[:mode]).to eq(:passthrough)
      expect(adapter_class.settings[:sources]).to eq(%w[calconnect])
    end

    it "wraps the CalConnect flavor's model and pubid grammar" do
      expect(adapter_class.resolved_item_class).to eq(Relaton::Calconnect::Item)
      expect(adapter_class.pubid_class).to eq(::Pubid::Calconnect::Identifier)
      expect(adapter_class.settings[:default_prefix]).to eq("CalConnect")
    end

    it "derives the legacy index, which released relaton v2 consumers read" do
      expect(adapter_class.settings[:derives_v1]).to be(true)
    end

    it "prunes behind the guard, and leaves the deletions to the fetcher" do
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

      expect(source_calls.first.source).to eq("calconnect")
      expect(source_calls.first.opts).to include(prune: true, format: "yaml")
    end

    it "names the register the fetcher reads" do
      record = adapter.enumerate(ctx).first

      expect(record.url).to eq(Relaton::Calconnect::DataFetcher::ENDPOINT)
    end
  end

  describe "#prepare" do
    let(:adapter) { adapter_class.new }

    def seed_corpus(ctx)
      FileUtils.mkdir_p(ctx.store.dir)
      File.write(File.join(ctx.store.dir, "cc-6900-2019.yaml"), "id: CC69002019\n")
      File.write(File.join(ctx.store.dir, "etag.txt"), "\"a-stale-etag\"\n")
      File.write(ctx.index_path, "--- []\n")
      File.write(ctx.index_zip_path, "PKstale")
    end

    it "wipes data/ (the stored ETag with it) and index-v2 on --force" do
      ctx = build_context(adapter, force: true)
      seed_corpus(ctx)

      adapter.prepare(ctx)

      expect(File.exist?(ctx.store.dir)).to be(false)
      expect(File.exist?(ctx.index_path)).to be(false)
      expect(File.exist?(ctx.index_zip_path)).to be(false)
    end

    it "touches nothing on an ordinary run, so a 304 leaves the tree alone" do
      ctx = build_context(adapter)
      seed_corpus(ctx)

      adapter.prepare(ctx)

      expect(File.exist?(File.join(ctx.store.dir, "etag.txt"))).to be(true)
      expect(File.exist?(ctx.index_path)).to be(true)
    end

    it "deletes nothing on a dry run, which writes nothing at all" do
      ctx = build_context(adapter, force: true, dry_run: true)
      seed_corpus(ctx)

      adapter.prepare(ctx)

      expect(File.exist?(File.join(ctx.store.dir, "etag.txt"))).to be(true)
      expect(File.exist?(ctx.index_path)).to be(true)
    end
  end

  describe "#derive_v1_rows" do
    let(:adapter) { adapter_class.new }
    let(:ctx) { build_context(adapter) }

    it "keys each legacy row on the record's own printed designation" do
      FileUtils.mkdir_p(ctx.store.dir)
      name = "cc-a-0001-2000"
      File.write(File.join(ctx.store.dir, "#{name}.yaml"),
                 File.read(File.join(fixture_dir, "records", "#{name}.yaml"), encoding: "UTF-8"))

      expect(adapter.derive_v1_rows(ctx)).to eq([["CC/A 0001:2000", "data/#{name}.yaml"]])
    end
  end
end

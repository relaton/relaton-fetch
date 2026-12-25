# frozen_string_literal: true

# The flavor's fetcher, which the adapter requires inside `#fetch` (relaton
# lazy-loads it). Naming the constant in a spec loads it the same way.
require "relaton/etsi/data_fetcher"

RSpec.describe Relaton::Fetch::Adapters::Etsi do
  include_context "a passthrough source"

  # The fixture corpus is the published corpus's own serialization, copied from
  # relaton-data-etsi — two editions of one deliverable among them, because the
  # printed designation carries the edition and the legacy index keys on it.
  # Every published ETSI designation parses, so the corpus holds no
  # "reported, never dropped" case.
  let(:adapter_class) { described_class }
  let(:flavor_fetcher) { Relaton::Etsi::DataFetcher }

  let(:written_ids) do
    [
      "ETSI ETR 076 ed.1 (1993-03)",
      "ETSI ETR 076 ed.3 (1995-02)",
      "ETSI ETS 300 211 ed.1 (1992-12)",
      "ETSI TR 101 262 V1.1.1 (1998-04)",
    ]
  end
  let(:unparseable_id) { nil }
  let(:refuses_empty_corpus) { false }
  let(:crawl_options) { {} }

  it_behaves_like "a relaton-fetch adapter"
  it_behaves_like "a relaton-fetch crawl pipeline"

  describe "its declarations" do
    it "is a passthrough over the one source the fetcher crawls" do
      expect(adapter_class.settings[:mode]).to eq(:passthrough)
      expect(adapter_class.settings[:sources]).to eq(%w[etsi])
    end

    it "wraps the ETSI flavor's model and pubid grammar" do
      expect(adapter_class.resolved_item_class).to eq(Relaton::Etsi::Item)
      expect(adapter_class.pubid_class).to eq(::Pubid::Etsi::Identifier)
      expect(adapter_class.settings[:default_prefix]).to eq("ETSI")
    end

    it "derives the legacy index, because relaton-etsi 2.1.x still reads it" do
      expect(adapter_class.settings[:derives_v1]).to be(true)
    end
  end

  describe "#fetch" do
    let(:adapter) { adapter_class.new }
    let(:ctx) { build_context(adapter) }

    it "hands the fetcher `prune: true`, exactly as the repository's crawler.rb does" do
      record = adapter.enumerate(ctx).first

      adapter.fetch(record, ctx)

      expect(source_calls.first.source).to eq("etsi")
      expect(source_calls.first.opts).to include(prune: true, format: "yaml")
    end

    it "names the standards-search endpoint the fetcher pages" do
      record = adapter.enumerate(ctx).first

      expect(record.url).to eq(Relaton::Etsi::DataFetcher::SOURCEURL.sub(/\?.*\z/, ""))
    end
  end

  describe "#derive_v1_rows" do
    let(:adapter) { adapter_class.new }
    let(:ctx) { build_context(adapter) }

    it "keeps two editions of one deliverable apart, keyed on the printed designation" do
      files = %w[etsi-etr-076-ed-1-1993-03 etsi-etr-076-ed-3-1995-02]
      FileUtils.mkdir_p(ctx.store.dir)
      files.each do |name|
        File.write(File.join(ctx.store.dir, "#{name}.yaml"),
                   File.read(File.join(fixture_dir, "records", "#{name}.yaml"), encoding: "UTF-8"))
      end

      expect(adapter.derive_v1_rows(ctx)).to eq([
        ["ETSI ETR 076 ed.1 (1993-03)", "data/#{files.first}.yaml"],
        ["ETSI ETR 076 ed.3 (1995-02)", "data/#{files.last}.yaml"],
      ])
    end

    it "refuses a record whose primary docidentifier cannot be read" do
      FileUtils.mkdir_p(ctx.store.dir)
      File.write(File.join(ctx.store.dir, "unreadable.yaml"), "id: unreadable\ndocidentifier: []\n")

      expect { adapter.derive_v1_rows(ctx) }
        .to raise_error(Relaton::Fetch::Errors::IndexBuildError,
                        /short of the corpus.*data\/unreadable\.yaml/m)
    end
  end
end

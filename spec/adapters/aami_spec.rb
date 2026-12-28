# frozen_string_literal: true

require "relaton/aami"

# AAMI's pubid grammar lands separately (relaton/relaton#951): until
# `Pubid::Aami` is in the installed pubid, the adapter declares no pubid flavor
# (the Registry refuses one that names no Pubid flavor), every record is
# unindexed, and the two shared contract groups — which assert a resolvable
# pubid flavor — do not run. They light up on their own once the grammar is in
# the bundle.
RSpec.describe Relaton::Fetch::Adapters::Aami do
  # The Crossref walk is served from `fixtures/aami/crossref/page-1.json`: twelve
  # real designated deposits — TIRs, ISO and IEC adoptions, a joint ANSI/AAMI/UL
  # code, a consensus report, reaffirmed and amended editions — and one of the
  # guides AAMI sells beside its standards, which states no designation and is
  # skipped.
  let(:adapter_class) { described_class }
  let(:adapter) { adapter_class.new }
  let(:ctx) { build_context(adapter, crawl_options) }

  let(:page) do
    File.read(File.expand_path("../fixtures/aami/crossref/page-1.json", __dir__),
              encoding: "UTF-8")
  end

  before do
    stub_request(:get, %r{\Ahttps://api\.crossref\.org/prefixes/10\.2345/works\?})
      .to_return(status: 200, body: page,
                 headers: { "Content-Type" => "application/json" })
  end

  let(:crawl_options) { {} }
  let(:records) { adapter.enumerate(ctx) }
  let(:fetchable_records) { records }
  let(:failing_id) { nil }
  let(:unparseable_id) { nil }
  let(:since_date) { Date.new(2020, 1, 1) }
  # Every deposit in the fixture page was registered on 2023-02-07, so a
  # `--since 2020-01-01` crawl is expected to write all twelve.
  let(:ids_since) { written_ids }
  # The twelve designated deposits, in the walk's order. Twelve is what the
  # prune examples need once the pubid grammar lands and the shared contract
  # groups run: one orphan is under the tenth the guard refuses, two are over it.
  let(:written_ids) do
    [
      "ANSI/AAMI/ISO 27185:2012/(R)2017",
      "AAMI TIR97:2019",
      "ANSI/AAMI/ISO 14117:2019",
      "ANSI/AAMI/IEC TIR80001-2-2:2012",
      "ANSI/AAMI/UL 2800-1-3:2022",
      "AAMI CR500:2019",
      "ANSI/AAMI/ISO 80369-3:2016/A1:2019",
      "AAMI TIR24:1999(R)2019",
      "AAMI TIR11:2005/(R)2026",
      "ANSI/AAMI/ISO TIR17665-2:2009/(R)2016",
      "ANSI/AAMI/ISO 15882:2008/(R)2025",
      "ANSI/AAMI ST67:2019",
    ]
  end

  if defined?(::Pubid::Aami)
    it_behaves_like "a relaton-fetch adapter"
    it_behaves_like "a relaton-fetch crawl pipeline"
  else
    it "enumerates one record per deposit that carries a designation" do
      expect(records.map(&:printed_id)).to eq(written_ids)
      expect(records.first.url).to eq("https://doi.org/#{records.first.raw['work']['DOI']}")
    end

    it "skips a guide, which is not this dataset's document" do
      expect(records.map(&:printed_id)).not_to include("The HTM Succession Planning Guide")
    end

    it "maps a deposit through the flavor's parser" do
      record = records.find { |r| r.printed_id == "AAMI TIR97:2019" }
      document = adapter.fetch(record, ctx)

      expect(document.item).to be_a(Relaton::Aami::ItemData)
      expect(document.item.docidentifier.first.content).to eq("AAMI TIR97:2019")
      expect(document.item.ext.flavor).to eq("aami")
      expect(document.item.ext.doctype.content).to eq("technical-information-report")
    end

    it "declares no pubid flavor while the grammar is absent, so the Registry accepts it" do
      expect(adapter_class.pubid_class).to be_nil
      expect(Relaton::Fetch::Registry.datasets).to include("aami")
    end
  end

  describe "its declarations" do
    it "enumerates the Crossref deposit set itself" do
      expect(adapter_class.settings[:mode]).to eq(:enumerable)
      expect(adapter_class.resolved_item_class).to eq(Relaton::Aami::Item)
      expect(adapter_class.settings[:default_prefix]).to eq("AAMI")
      expect(adapter_class.settings[:source_url])
        .to eq("https://api.crossref.org/prefixes/10.2345/works")
      expect(adapter_class::PREFIX).to eq("10.2345")
      expect(adapter_class::FILTER).to eq("type:book")
    end

    it "publishes no legacy index, because the repository postdates the migration" do
      expect(adapter_class.settings[:derives_v1]).to be(false)
    end
  end
end

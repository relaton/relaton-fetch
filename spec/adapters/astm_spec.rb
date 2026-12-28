# frozen_string_literal: true

require "relaton/astm"

RSpec.describe Relaton::Fetch::Adapters::Astm do
  # The Crossref walk is served from `fixtures/astm/crossref/page-1.json`: twelve
  # real deposits covering the designation shapes (a dual designation, a Guide,
  # two editions of one number, a reaffirmed one). The page answers every request
  # of the walk — the fixture's `next-cursor` is nil, so there is one page.
  let(:adapter_class) { described_class }
  let(:adapter) { adapter_class.new }
  let(:ctx) { build_context(adapter, crawl_options) }

  let(:page) do
    File.read(File.expand_path("../fixtures/astm/crossref/page-1.json", __dir__),
              encoding: "UTF-8")
  end

  before do
    stub_request(:get, %r{\Ahttps://api\.crossref\.org/prefixes/10\.1520/works\?})
      .to_return(status: 200, body: page,
                 headers: { "Content-Type" => "application/json" })
  end

  let(:records) { adapter.enumerate(ctx) }
  let(:fetchable_records) { records }

  # The twelve deposits. Every designation — the reaffirmed `D6973-14R24`
  # included (pubid's grammar reads the glued reaffirmation, pubid#946) —
  # is indexed, so no deposit exercises the unparseable path.
  let(:written_ids) do
    [
      "ASTM D6973-14R24",
      "ASTM F0136-11",
      "ASTM E1502-24",
      "ASTM E2076/E2076M-10",
      "ASTM A0964/A0964M-96",
      "ASTM A0964/A0964M-23",
      "ASTM D4741-20",
      "ASTM F2257-09",
      "ASTM D6060-17",
      "ASTM D2634-07",
      "ASTM F0621-97",
      "ASTM C1550-02",
    ]
  end
  # UpstreamChanged: a page whose message carries no items. None of these six
  # does, so the "failing record" is a shape, not a record — the pipeline half
  # is exercised with no failing record.
  let(:failing_id) { nil }
  let(:unparseable_id) { nil }
  # A deposit's `created` date is when its DOI was registered, and that is what
  # `--since` filters on: four of the twelve were registered in 2020 or later.
  let(:since_date) { Date.new(2020, 1, 1) }
  let(:ids_since) do
    ["ASTM D6973-14R24", "ASTM E1502-24", "ASTM A0964/A0964M-23", "ASTM D4741-20"]
  end
  let(:crawl_options) { {} }

  it_behaves_like "a relaton-fetch adapter"
  it_behaves_like "a relaton-fetch crawl pipeline"

  describe "its declarations" do
    it "enumerates the Crossref deposit set itself" do
      expect(adapter_class.settings[:mode]).to eq(:enumerable)
      expect(adapter_class.resolved_item_class).to eq(Relaton::Astm::Item)
      expect(adapter_class.pubid_class).to eq(::Pubid::Astm::Identifier)
      expect(adapter_class.settings[:default_prefix]).to eq("ASTM")
    end

    it "names the Crossref prefix and the type it walks" do
      expect(adapter_class.settings[:source_url])
        .to eq("https://api.crossref.org/prefixes/10.1520/works")
      expect(adapter_class::PREFIX).to eq("10.1520")
      expect(adapter_class::FILTER).to eq("type:standard")
    end

    it "publishes no legacy index, because the repository postdates the migration" do
      expect(adapter_class.settings[:derives_v1]).to be(false)
    end
  end

  describe "#enumerate" do
    it "lists one record per deposit, named by its designation" do
      expect(records.map(&:printed_id)).to eq(written_ids)
      expect(records.first.url).to eq("https://doi.org/10.1520/d6973-14r24")
    end

    it "reads the deposit through the crawl's own agent" do
      records

      expect(ctx.http.hosts).to include("api.crossref.org")
    end
  end

  describe "#fetch" do
    it "maps the deposit through the flavor's parser" do
      record = records.find { |r| r.printed_id == "ASTM F0136-11" }
      document = adapter.fetch(record, ctx)

      expect(document.item).to be_a(Relaton::Astm::ItemData)
      expect(document.printed_id).to eq("ASTM F0136-11")
      expect(document.item.docidentifier.first.content).to eq("ASTM F0136-11")
      expect(document.item.ext.flavor).to eq("astm")
      expect(document.provenance).to include("record_id" => "ASTM F0136-11",
                                                "doi" => "10.1520/f0136-11")
    end

    it "states the publisher with its abbreviation and URI" do
      record = records.find { |r| r.printed_id == "ASTM F0136-11" }
      organisation = adapter.fetch(record, ctx).item.contributor
                            .find { |c| c.role.any? { |r| r.type == "publisher" } }
                            .organization

      expect(organisation.abbreviation.content).to eq("ASTM")
      expect(organisation.identifier.map { |i| [i.type, i.content] })
        .to eq([["uri", "https://www.astm.org/"]])
    end

    it "keeps a designation the grammar cannot read as data" do
      record = records.find { |r| r.printed_id == "ASTM D6973-14R24" }
      document = adapter.fetch(record, ctx)

      expect(document.item.docidentifier.first.content).to eq("ASTM D6973-14R24")
      expect(document.item.status.stage.content).to eq("reaffirmed")
      expect(document.item.date.map { |d| d.at.to_s }).to include("2014")
    end
  end
end

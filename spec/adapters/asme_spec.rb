# frozen_string_literal: true

require "relaton/asme"

RSpec.describe Relaton::Fetch::Adapters::Asme do
  # The catalogue is served from `fixtures/asme/catalogue/page-1.json`: seven
  # real products (17 editions between them) covering the shapes — a joint CSA
  # code, a Boiler and Pressure Vessel Code section, a Spanish edition, a
  # four-edition flange standard. The page states `pages: 1`, so the walk is
  # one request. Seventeen records is what the prune examples need: one orphan
  # is under the tenth the guard refuses, two are over it.
  let(:adapter_class) { described_class }
  let(:adapter) { adapter_class.new }
  let(:ctx) { build_context(adapter, crawl_options) }

  let(:page) do
    File.read(File.expand_path("../fixtures/asme/catalogue/page-1.json", __dir__),
              encoding: "UTF-8")
  end

  before do
    stub_request(:get, %r{\Ahttps://www\.asme\.org/api/products\?})
      .to_return(status: 200, body: page,
                 headers: { "Content-Type" => "application/json" })
  end

  let(:records) { adapter.enumerate(ctx) }
  let(:fetchable_records) { records }

  # One record per product × edition, in the catalogue's own order.
  let(:written_ids) do
    [
      "ASME B73.1-2026", "ASME B73.1-2020",
      "ASME BPVC.II.D.C-2025", "ASME BPVC.II.D.C-2023", "ASME BPVC.II.D.C-2021",
      "ASME A112.19.1/CSA B45.2-2024", "ASME A112.19.1/CSA B45.2-2018",
      "ASME Y14.5-2009 (SPANISH)",
      "ASME B18.3-2026", "ASME B18.3-2012",
      "ASME B16.34-2025", "ASME B16.34-2020", "ASME B16.34-2017", "ASME B16.34-2004",
      "ASME PTC25-2023", "ASME PTC25-2018", "ASME PTC25-2014",
    ]
  end
  # UpstreamChanged: a page whose answer carries no results list. None of these
  # does, so the pipeline half is exercised with no failing record.
  let(:failing_id) { nil }
  # Every designation in the fixture parses.
  let(:unparseable_id) { nil }
  # The catalogue states no change date, so a record carries none: `--since`
  # filters nothing out (an absent date is "unknown", not "old").
  let(:since_date) { Date.new(2020, 1, 1) }
  let(:ids_since) { written_ids }
  let(:crawl_options) { {} }

  it_behaves_like "a relaton-fetch adapter"
  it_behaves_like "a relaton-fetch crawl pipeline"

  describe "its declarations" do
    it "enumerates the public products catalogue itself" do
      expect(adapter_class.settings[:mode]).to eq(:enumerable)
      expect(adapter_class.resolved_item_class).to eq(Relaton::Asme::Item)
      expect(adapter_class.pubid_class).to eq(::Pubid::Asme::Identifier)
      expect(adapter_class.settings[:default_prefix]).to eq("ASME")
    end

    it "names the catalogue and the product line it walks" do
      expect(adapter_class.settings[:source_url]).to eq("https://www.asme.org/api/products")
      expect(adapter_class::PRODUCT_LINE).to eq("Books")
      expect(adapter_class::CODES).to eq("Codes-Standards")
    end

    it "publishes no legacy index, because the repository postdates the migration" do
      expect(adapter_class.settings[:derives_v1]).to be(false)
    end
  end

  describe "#enumerate" do
    it "lists one record per product and edition, in the catalogue's order" do
      expect(records.map(&:printed_id)).to eq(written_ids)
    end

    it "names the product page as each edition's source" do
      expect(records.first.url).to start_with("https://www.asme.org/codes-standards/")
      expect(records.first.url).to include("productKey=")
    end

    it "reads the catalogue through the crawl's own agent, one page" do
      records

      expect(ctx.http.hosts).to include("www.asme.org")
      expect(WebMock).to have_requested(:get, %r{\Ahttps://www\.asme\.org/api/products\?})
        .with(query: { "productLine" => "Books", "page" => "1" }).once
    end

    it "walks every page the first page states" do
      two_pages = JSON.parse(page).merge("pages" => 2)
      stub_request(:get, %r{\Ahttps://www\.asme\.org/api/products\?}).to_return(
        status: 200, body: two_pages.to_json,
        headers: { "Content-Type" => "application/json" },
      )
      stub_request(:get, %r{\Ahttps://www\.asme\.org/api/products\?})
        .with(query: { "productLine" => "Books", "page" => "2" })
        .to_return(status: 200, body: JSON.generate({ "results" => [], "pages" => 2 }),
                   headers: { "Content-Type" => "application/json" })

      expect(adapter.enumerate(ctx).size).to eq(written_ids.size)
    end
  end

  describe "#fetch" do
    it "maps a product and one of its editions through the flavor's parser" do
      record = records.find { |r| r.printed_id == "ASME B73.1-2026" }
      document = adapter.fetch(record, ctx)

      expect(document.item).to be_a(Relaton::Asme::ItemData)
      expect(document.printed_id).to eq("ASME B73.1-2026")
      expect(document.item.date.map { |d| [d.type, d.at.to_s] }).to eq([["published", "2026"]])
      expect(document.item.source.first.content).to eq(record.url)
      expect(document.provenance).to include("record_id" => "ASME B73.1-2026",
                                            "product_key" => "J0192T")
    end

    it "links an edition to the ones beside it in the chain" do
      record = records.find { |r| r.printed_id == "ASME B73.1-2020" }
      relations = adapter.fetch(record, ctx).item.relation

      expect(relations.map { |r| [r.type, r.bibitem.formattedref.content] })
        .to eq([["hasSuccessor", "ASME B73.1-2026"]])
    end

    it "types a Boiler and Pressure Vessel Code section" do
      record = records.find { |r| r.printed_id == "ASME BPVC.II.D.C-2025" }

      expect(adapter.fetch(record, ctx).item.ext.doctype.content)
        .to eq("boiler-and-pressure-vessel-code")
    end

    it "states a Spanish edition in the language the catalogue names" do
      record = records.find { |r| r.printed_id == "ASME Y14.5-2009 (SPANISH)" }

      expect(adapter.fetch(record, ctx).item.language).to eq(%w[es])
    end
  end
end

# frozen_string_literal: true

require "relaton/amca"

RSpec.describe Relaton::Fetch::Adapters::Amca do
  # The corpus is AMCA's own sitemap as it publishes it (2026-12-27), holding
  # sixteen document URLs — the standards, the ANSI-approved standards, the
  # 99-series handbook, the application manuals and program documents it
  # publishes, and one page that headlines no designation — beside two of the
  # association's own pages. Fifteen records: the corpus size the shared prune
  # examples need.
  let(:adapter_class) { described_class }
  let(:adapter) { adapter_class.new }
  let(:ctx) { build_context(adapter, crawl_options) }

  let(:fixture_dir) { File.expand_path("../fixtures/amca", __dir__) }

  def body(file)
    File.read(File.join(fixture_dir, file), encoding: "UTF-8")
  end

  # Each document URL the sitemap names, and the fixture holding its headline.
  let(:pages) do
    {
      "publish/publications-and-standards/comments.html" => "comments.html",
      "publish/publications-and-standards/amca-standards/99-25-standards-handbook.html" =>
        "amca-standard-99-25.html",
      "publish/publications-and-standards/program-documents/amca-publication-11-25.html" =>
        "amca-publication-11-25.html",
      "publish/publications-and-standards/amca-standards/ansi/" \
      "amca-standard-208-18-calculation-of-the-fan-energy-index.html" =>
        "amca-standard-208-18.html",
      "publish/publications-and-standards/amca-publications/" \
      "publication-200-95-(r2011)-air-systems.html" => "amca-publication-200-95.html",
      "publish/publications-and-standards/amca-standards/standard-803-26-industrial-process/" \
      "power-generation-fans-site-performance-test-standard.html" =>
        "amca-standard-803-26.html",
      "publish/publications-and-standards/amca-standards/amca-standard-204-20.html" =>
        "amca-standard-204-20.html",
      "publish/publications-and-standards/amca-standards/" \
      "amca-standard-205-19-energy-efficiency-classification-for-fans.html" =>
        "amca-standard-205-19.html",
      "publish/publications-and-standards/amca-standards/" \
      "amca-standard-220-21-laboratory-methods-of-testing-air-curtain-units-for-" \
      "aerodynamic-performance-rating.html" => "amca-standard-220-21.html",
      "publish/publications-and-standards/amca-standards/" \
      "amca-standard-230-23-laboratory-methods-of-testing-air-circulating-fans-" \
      "for-rating-and-certification.html" => "amca-standard-230-23.html",
      "publish/publications-and-standards/amca-standards/" \
      "amca-standard-301-14-methods-for-calculating-fan-sound-ratings-from-" \
      "laboratory-test-data.html" => "amca-standard-301-22.html",
      "publish/publications-and-standards/amca-standards/" \
      "amca-standard-500-l-23-laboratory-methods-of-testing-louvers-for-rating.html" =>
        "amca-standard-500-l-26.html",
      "publish/publications-and-standards/amca-standards/" \
      "amca-standard-550-22-test-method-for-high-velocity-wind-driven-rain-" \
      "resistant-louvers.html" => "amca-standard-550-22.html",
      "publish/publications-and-standards/amca-standards/" \
      "amca-standard-610-25-laboratory-methods-of-testing-airflow-measurement-" \
      "stations-for-performance-rating.html" => "amca-standard-610-25.html",
      "publish/publications-and-standards/amca-publications/" \
      "amca-publication-203-26-field-performance-measurement-of-fan-systems.html" =>
        "amca-publication-203-26.html",
      "publish/publications-and-standards/amca-publications/amca-publication-410-96.html" =>
        "amca-publication-410-25.html",
    }
  end

  before do
    stub_request(:get, adapter_class::SITEMAP)
      .to_return(status: 200, body: body("sitemap.xml"),
                 headers: { "Content-Type" => "application/xml" })
    stub_request(:get, %r{\Ahttps://www\.amca\.org/publish/publications-and-standards/})
      .to_return do |req|
        file = pages[req.uri.path.delete_prefix("/")]
        if file
          { status: 200, body: body("pages/#{file}"),
            headers: { "Content-Type" => "text/html; charset=utf-8" } }
        else
          { status: 404 }
        end
      end
  end

  let(:records) { adapter.enumerate(ctx) }
  let(:fetchable_records) { records }

  # The pages the sitemap names that headline a designation, in its order.
  let(:written_ids) do
    [
      "ANSI/AMCA Standard 99-25", "AMCA Publication 11-25",
      "ANSI/AMCA Standard 208-18", "AMCA Publication 200-95 (R2011)",
      "AMCA Standard 803-26", "ANSI/AMCA Standard 204-20",
      "ANSI/AMCA Standard 205-19", "ANSI/AMCA Standard 220-21",
      "ANSI/AMCA Standard 230-23 with errata", "ANSI/AMCA Standard 301-22",
      "ANSI/AMCA Standard 500-L-26", "ANSI/AMCA Standard 550-22",
      "ANSI/AMCA Standard 610-25", "AMCA Publication 203-26",
      "AMCA Publication 410-25",
    ]
  end
  # The 230-23 page states an errata beside its designation (`ANSI/AMCA
  # Standard 230-23 with errata`), a form the grammar has no rule for: the
  # record is written with the page's printed form and left out of the index.
  let(:unparseable_id) { "ANSI/AMCA Standard 230-23 with errata" }
  let(:failing_id) { nil }
  # A document page states no change date, so a record carries none: `--since`
  # filters nothing out (an absent date is "unknown", not "old").
  let(:since_date) { Date.new(2020, 1, 1) }
  let(:ids_since) { written_ids }
  let(:crawl_options) { {} }

  it_behaves_like "a relaton-fetch adapter"
  it_behaves_like "a relaton-fetch crawl pipeline"

  describe "its declarations" do
    it "enumerates the sitemap's documents itself" do
      expect(adapter_class.settings[:mode]).to eq(:enumerable)
      expect(adapter_class.resolved_item_class).to eq(Relaton::Amca::Item)
      expect(adapter_class.pubid_class).to eq(::Pubid::Amca::Identifier)
      expect(adapter_class.settings[:default_prefix]).to eq("AMCA")
    end

    it "names AMCA's sitemap as its source" do
      expect(adapter_class.settings[:source_url]).to eq "https://www.amca.org/sitemap.xml"
    end

    it "publishes no legacy index, because the repository postdates the migration" do
      expect(adapter_class.settings[:derives_v1]).to be(false)
    end
  end

  describe "#enumerate" do
    it "lists one record per document the sitemap names" do
      expect(records.map(&:printed_id)).to eq(written_ids)
    end

    it "skips a page that headlines no designation, rather than failing it" do
      expect(records.map(&:url)).not_to include(a_string_matching(/comments\.html/))
    end

    it "reads the page's heading into a designation and a title" do
      record = records.find { |r| r.printed_id == "ANSI/AMCA Standard 208-18" }
      expect(record.raw["title"]).to eq "Calculation of the Fan Energy Index"
      expect(record.raw["url"]).to end_with "amca-standard-208-18-calculation-of-the-fan-energy-index.html"
    end

    it "reads the sitemap and every document page through the crawl's agent" do
      records

      expect(ctx.http.hosts).to eq ["www.amca.org"]
      expect(WebMock).to have_requested(:get, adapter_class::SITEMAP).once
      expect(WebMock).to have_requested(:get, %r{/comments\.html\z}).once
    end

    it "raises UpstreamChanged for a sitemap that names no document" do
      stub_request(:get, adapter_class::SITEMAP)
        .to_return(status: 200, body: "<urlset></urlset>")

      expect { adapter.enumerate(ctx) }
        .to raise_error(Relaton::Fetch::Errors::UpstreamChanged, /names no document/)
    end
  end

  describe "#fetch" do
    it "maps a document page through the flavor's parser" do
      record = records.find { |r| r.printed_id == "AMCA Publication 200-95 (R2011)" }
      document = adapter.fetch(record, ctx)

      expect(document.item).to be_a(Relaton::Amca::ItemData)
      expect(document.printed_id).to eq("AMCA Publication 200-95 (R2011)")
      expect(document.item.ext.doctype.content).to eq("publication")
      expect(document.item.status.stage.content).to eq("reaffirmed")
      expect(document.item.date.map { |d| [d.type, d.at.to_s] }).to eq([["published", "1995"]])
      expect(document.provenance).to include("record_id" => "AMCA Publication 200-95 (R2011)")
    end
  end
end

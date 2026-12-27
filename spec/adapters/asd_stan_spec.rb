# frozen_string_literal: true

require "relaton/asd_stan"

RSpec.describe Relaton::Fetch::Adapters::AsdStan do
  # The corpus is the four listing pages as ASD-STAN publishes them
  # (2026-12-27) and the seven specification sites' headlines, under
  # `fixtures/asd-stan/`: the SMS standard's supplement and two issues, the
  # S-Series specifications, one software evaluation checklist and
  # Simplified Technical English.
  let(:adapter_class) { described_class }
  let(:adapter) { adapter_class.new }
  let(:ctx) { build_context(adapter, crawl_options) }

  let(:fixture_dir) { File.expand_path("../fixtures/asd-stan", __dir__) }

  def body(file)
    File.read(File.join(fixture_dir, file), encoding: "UTF-8")
  end

  before do
    %w[sms s-series checklists ste].each do |page|
      stub_request(:get, adapter_class::LISTINGS.fetch(page))
        .to_return(status: 200, body: body("#{page}.html"),
                   headers: { "Content-Type" => "text/html; charset=utf-8" })
    end
    %w[s1000d s2000m s3000l s4000p s5000f s6000t sx000i].each do |slug|
      stub_request(:get, "#{adapter_class::S_SERIES_SITE}#{slug}/")
        .to_return(status: 200, body: body("sites/#{slug}.html"),
                   headers: { "Content-Type" => "text/html; charset=utf-8" })
    end
  end

  let(:records) { adapter.enumerate(ctx) }
  let(:fetchable_records) { records }

  # The pages' own order: the SMS documents, the S-Series specifications, the
  # checklist, then STE.
  let(:written_ids) do
    [
      "SM-0001.01", "SM-0001 Issue C", "SM-0001 Issue B",
      "S1000D", "S2000M", "S3000L", "S4000P", "S5000F", "S6000T", "SX000i",
      "ASD S Series Checklist S1000D (V.1.0)",
      "ASD-STE100",
    ]
  end
  # The checklist's name is its designation, and the grammar has no rule for it:
  # the record is written and left out of the index.
  let(:unparseable_id) { "ASD S Series Checklist S1000D (V.1.0)" }
  # No step raises for these records, so the pipeline half is exercised with no
  # failing record.
  let(:failing_id) { nil }
  # The listing pages state dates as eight-digit days on the SMS documents only;
  # a record whose page states none carries no `updated_at`, which `--since`
  # never filters out.
  let(:since_date) { Date.new(2025, 1, 1) }
  let(:ids_since) { written_ids }
  let(:crawl_options) { {} }

  it_behaves_like "a relaton-fetch adapter"
  it_behaves_like "a relaton-fetch crawl pipeline"

  describe "its declarations" do
    it "enumerates the four listing pages itself" do
      expect(adapter_class.settings[:mode]).to eq(:enumerable)
      expect(adapter_class.resolved_item_class).to eq(Relaton::AsdStan::Item)
      expect(adapter_class.pubid_class).to eq(::Pubid::AsdStan::Identifier)
      expect(adapter_class.settings[:default_prefix]).to eq("ASD-STAN")
    end

    it "names the four listing pages, and no more" do
      expect(adapter_class::LISTINGS.keys).to eq %w[sms s-series checklists ste]
      expect(adapter_class::LISTINGS.values).to all(start_with("https://www.asd-europe.org/"))
    end

    it "publishes no legacy index, because the repository postdates the migration" do
      expect(adapter_class.settings[:derives_v1]).to be(false)
    end
  end

  describe "#enumerate" do
    it "lists one record per document, in the pages' order" do
      expect(records.map(&:printed_id)).to eq(written_ids)
    end

    it "reads the designation out of an SMS heading that states the whole name" do
      supplement = records.find { |record| record.printed_id == "SM-0001.01" }
      expect(supplement.raw["designation"]).to eq "SM 0001.01"
      expect(supplement.raw["title"])
        .to eq "SM 0001.01 Supplement SM 0001 Acceptance By Aviation Authorities"
    end

    it "takes the date an SMS heading ends with, and leaves an undated record undated" do
      issue = records.find { |record| record.printed_id == "SM-0001 Issue C" }
      expect(issue.raw["date"]).to eq "2025-11-18"
      expect(records.find { |record| record.printed_id == "S1000D" }.raw["date"]).to be_nil
    end

    it "reads each specification's title off its own site" do
      s1000d = records.find { |record| record.printed_id == "S1000D" }
      expect(s1000d.raw["title"])
        .to eq "S1000D is an international specification for technical publications development"
      expect(s1000d.url).to eq "https://www.s-series.org/s1000d/"
    end

    it "reads the four listing pages and the seven sites through the crawl's agent" do
      records

      expect(ctx.http.hosts).to include("www.asd-europe.org", "www.s-series.org")
      expect(WebMock).to have_requested(:get, adapter_class::LISTINGS.fetch("ste")).once
      expect(WebMock).to have_requested(:get, "https://www.s-series.org/sx000i/").once
    end

    it "strips a heading's tags after its entities are decoded" do
      # `&lt;i&gt;` decodes to an element: the record's title carries its text
      # and no markup.
      site = body("sites/s1000d.html").sub("international", "&lt;i&gt;international&lt;/i&gt;")
      stub_request(:get, "https://www.s-series.org/s1000d/")
        .to_return(status: 200, body: site, headers: { "Content-Type" => "text/html" })

      expect(records.find { |r| r.printed_id == "S1000D" }.raw["title"])
        .to eq "S1000D is an international specification for technical publications development"
    end

    it "raises UpstreamChanged for a listing page that carries no heading" do
      stub_request(:get, adapter_class::LISTINGS.fetch("sms"))
        .to_return(status: 200, body: "<html><body><main></main></body></html>")

      expect { adapter.enumerate(ctx) }.to raise_error(Relaton::Fetch::Errors::UpstreamChanged, /no linked heading/)
    end

    it "raises UpstreamChanged for a specification site that headlines nothing" do
      stub_request(:get, "https://www.s-series.org/s1000d/")
        .to_return(status: 200, body: "<html><body></body></html>")

      expect { adapter.enumerate(ctx) }.to raise_error(Relaton::Fetch::Errors::UpstreamChanged, /headlines nothing/)
    end
  end

  describe "#fetch" do
    it "maps a listing entry through the flavor's parser" do
      record = records.find { |r| r.printed_id == "S1000D" }
      document = adapter.fetch(record, ctx)

      expect(document.item).to be_a(Relaton::AsdStan::ItemData)
      expect(document.printed_id).to eq("S1000D")
      expect(document.item.ext.doctype.content).to eq("ips-specification")
      expect(document.item.source.first.content).to eq("https://www.s-series.org/s1000d/")
      expect(document.provenance).to include("record_id" => "S1000D",
                                             "listing" => adapter_class::LISTINGS.fetch("s-series"))
    end

    it "carries the date and the doctype of an SMS document" do
      record = records.find { |r| r.printed_id == "SM-0001 Issue C" }
      document = adapter.fetch(record, ctx)

      expect(document.item.date.map { |d| [d.type, d.at.to_s] })
        .to eq([["published", "2025-11-18"]])
      expect(document.item.ext.doctype.content).to eq("safety-management-standard")
    end

    it "maps a checklist whose designation the grammar cannot read" do
      record = records.find { |r| r.printed_id == unparseable_id }
      document = adapter.fetch(record, ctx)

      expect(document.printed_id).to eq unparseable_id
      expect(document.item.ext.doctype.content).to eq("standard")
      expect(document.item.date).to be_empty
    end
  end
end

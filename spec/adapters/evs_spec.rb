# frozen_string_literal: true

require "relaton/evs"
require "relaton/core/http_agent"

RSpec.describe Relaton::Fetch::Adapters::Evs do
  # The shop is served from a fixture sitemap and one recorded product page. The
  # page is served with each record's own heading — the field the flavor's
  # Scraper reads the printed identifier from — and one page answers a heading
  # the grammar cannot read, which is the corpus's "reported, never dropped" case.
  let(:adapter_class) { described_class }
  let(:adapter) { adapter_class.new }
  let(:ctx) { build_context(adapter, crawl_options) }

  let(:product_page) do
    File.read(File.expand_path("../fixtures/evs/product-page.html", __dir__), encoding: "UTF-8")
  end

  let(:sitemap_index) do
    <<~XML
      <sitemapindex>
        <sitemap><loc>https://www.evs.ee/sitemap-1.xml</loc></sitemap>
      </sitemapindex>
    XML
  end

  let(:shard) do
    <<~XML
      <urlset>
        <url><loc>https://www.evs.ee/et/evs-en-18216-2026</loc>
          <xhtml:link href="https://www.evs.ee/en/evs-en-18216-2026" />
          <lastmod>2026-12-05</lastmod></url>
        <url><loc>https://www.evs.ee/en/evs-922-2019</loc><lastmod>2019-06-01</lastmod></url>
        <url><loc>https://www.evs.ee/et/evs-en-iso-14001-2026</loc>
          <xhtml:link href="https://www.evs.ee/en/evs-en-iso-14001-2026" />
          <lastmod>2026-11-01</lastmod></url>
        <url><loc>https://www.evs.ee/en/evs-en-301-841-2-v1-1-12004</loc><lastmod>2004-01-01</lastmod></url>
        <url><loc>https://www.evs.ee/en/evs-en-9999-2026</loc><lastmod>2026-01-01</lastmod></url>
        <url><loc>https://www.evs.ee/en/cart</loc></url>
      </urlset>
    XML
  end

  def page_for(heading)
    product_page.sub(/<h1 itemprop="name"[^>]*>.*?<\/h1>/m,
                     %(<h1 itemprop="name">#{heading}</h1>))
  end

  before do
    stub_request(:get, "https://www.evs.ee/sitemap.xml").to_return(body: sitemap_index)
    stub_request(:get, "https://www.evs.ee/sitemap-1.xml").to_return(body: shard)
    stub_request(:get, "https://www.evs.ee/en/evs-en-18216-2026")
      .to_return(body: page_for("EVS-EN 18216:2026"), headers: { "Content-Type" => "text/html" })
    stub_request(:get, "https://www.evs.ee/en/evs-922-2019")
      .to_return(body: page_for("EVS 922:2019"), headers: { "Content-Type" => "text/html" })
    stub_request(:get, "https://www.evs.ee/en/evs-en-iso-14001-2026")
      .to_return(body: page_for("EVS-EN ISO 14001:2026"), headers: { "Content-Type" => "text/html" })
    stub_request(:get, "https://www.evs.ee/en/evs-en-301-841-2-v1-1-12004")
      .to_return(body: page_for("EVS-EN 301 841-2 V1.1.12004"),
                 headers: { "Content-Type" => "text/html" })
    # A page with no heading at all: the product page's shape is gone.
    stub_request(:get, "https://www.evs.ee/en/evs-en-9999-2026")
      .to_return(body: "<html><body><p>Nothing here</p></body></html>",
                 headers: { "Content-Type" => "text/html" })
  end

  let(:records) { adapter.enumerate(ctx) }
  let(:fetchable_records) { records.reject { |record| record.printed_id == failing_id } }

  # The sitemap names a page by its slug; the designation is the page's own.
  let(:written_ids) do
    [
      "EVS-EN 18216:2026",
      "EVS 922:2019",
      "EVS-EN ISO 14001:2026",
      "EVS-EN 301 841-2 V1.1.12004",
    ]
  end
  let(:failing_id) { "evs-en-9999-2026" }
  let(:unparseable_id) { "EVS-EN 301 841-2 V1.1.12004" }
  # The sitemap's lastmod is the record's date, so `--since` is real here.
  let(:since_date) { Date.new(2020, 1, 1) }
  let(:ids_since) { ["EVS-EN 18216:2026", "EVS-EN ISO 14001:2026"] }
  let(:crawl_options) { {} }

  it_behaves_like "a relaton-fetch adapter"
  it_behaves_like "a relaton-fetch crawl pipeline"

  describe "its declarations" do
    it "enumerates the sitemap itself" do
      expect(adapter_class.settings[:mode]).to eq(:enumerable)
      expect(adapter_class.resolved_item_class).to eq(Relaton::Evs::Item)
      expect(adapter_class.pubid_class).to eq(::Pubid::Evs::Identifier)
      expect(adapter_class.settings[:default_prefix]).to eq("EVS")
    end

    it "derives the legacy index, which is the printed designation" do
      expect(adapter_class.settings[:derives_v1]).to be(true)
    end

    it "never deletes, because the repository's crawl never does" do
      expect(adapter_class.settings[:prune]).to eq(:none)
    end

    it "names its own flags" do
      expect(adapter_class.settings[:extra_options].keys).to eq(%w[shard reindex])
    end
  end

  describe "#enumerate" do
    it "lists every English product page, once, with its newest lastmod" do
      expect(records.map(&:printed_id)).to eq(
        %w[evs-en-18216-2026 evs-922-2019 evs-en-iso-14001-2026 evs-en-301-841-2-v1-1-12004 evs-en-9999-2026],
      )
      expect(Date.parse(records.first.updated_at)).to eq(Date.new(2026, 12, 5))
    end

    it "skips shop chrome and non-product pages" do
      expect(records.map(&:url)).not_to include("https://www.evs.ee/en/cart")
    end

    it "reads the sitemap through the crawl's own agent" do
      records

      expect(ctx.http.hosts).to include("www.evs.ee")
    end

    it "reads one shard under --shard, and nothing under --reindex" do
      ctx.options.extra[:shard] = 1
      expect(adapter.enumerate(ctx).size).to eq(5)

      ctx.options.extra.clear
      ctx.options.extra[:reindex] = true
      expect(adapter.enumerate(ctx)).to be_empty
    end
  end

  describe "#fetch" do
    it "parses the page with the flavor's own scraper and names the record by its heading" do
      document = adapter.fetch(records.first, ctx)

      expect(document.item).to be_a(Relaton::Evs::ItemData)
      expect(document.printed_id).to eq("EVS-EN 18216:2026")
      expect(document.item.source.first.content).to eq("https://www.evs.ee/en/evs-en-18216-2026")
      expect(document.provenance).to include("record_id" => "EVS-EN 18216:2026",
                                             "file_name" => "evs-en-18216-2026")
    end

    it "does not request a page whose record was fetched on or after its lastmod" do
      first = records.first
      ctx.store.write("evs-en-18216-2026", adapter.fetch(first, ctx).item.to_yaml)
      stub_request(:get, "https://www.evs.ee/en/evs-en-18216-2026").to_return(status: 500)
      requests = ctx.http.requests

      document = adapter.fetch(first, ctx)

      expect(document.printed_id).to eq("EVS-EN 18216:2026")
      expect(ctx.http.requests).to eq(requests)
    end

    it "requests the page again when --force is given" do
      first = records.first
      ctx.store.write("evs-en-18216-2026", adapter.fetch(first, ctx).item.to_yaml)
      ctx.options.force = true

      expect(adapter.fetch(first, ctx)).to be_a(Relaton::Fetch::Document)
      expect(WebMock).to have_requested(:get, "https://www.evs.ee/en/evs-en-18216-2026").times(2)
    end

    it "raises UpstreamChanged when the page carries no identifier" do
      gone = records.find { |record| record.printed_id == failing_id }

      expect { adapter.fetch(gone, ctx) }
        .to raise_error(Relaton::Fetch::Errors::UpstreamChanged, /no identifier/)
    end

    it "skips a headline-only page rather than failing it" do
      news = "https://www.evs.ee/en/evs-news-2026"
      stub_request(:get, news).to_return(
        body: "<html><body><h1>EVS Teataja jaanuarikuu 2026 esimene number on ilmunud</h1></body></html>",
        headers: { "Content-Type" => "text/html" },
      )
      record = Relaton::Fetch::Record.new(id: "evs-news-2026", url: news, raw: { "slug" => "evs-news-2026" })

      expect(adapter.fetch(record, ctx)).to be_nil
      expect(log_io.string).to include("not a publication")
    end

    it "keeps a page with product data whose identifier is unparseable" do
      record = records.find { |r| r.printed_id == "evs-en-301-841-2-v1-1-12004" }

      expect(adapter.fetch(record, ctx)).to be_a(Relaton::Fetch::Document)
      expect(log_io.string).to include("keeping")
    end
  end

  describe "#file_name_for" do
    it "is the sitemap slug, not a slugging of the designation" do
      # `EVS-EN 18216:2026+A1:2026` slugs with `-plus-a1`, where the shop's own
      # slug — the published file name — is `-a1`.
      record = records.first
      document = adapter.fetch(record, ctx)

      expect(adapter.file_name_for(document)).to eq("evs-en-18216-2026")
      expect(Relaton::Fetch::Adapter.slug_for("EVS-EN 18216:2026+A1:2026")).to include("-plus-")
    end
  end
end

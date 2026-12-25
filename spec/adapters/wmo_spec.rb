# frozen_string_literal: true

require "relaton/wmo"
require "relaton/core/http_agent"

RSpec.describe Relaton::Fetch::Adapters::Wmo do
  # The Knowledge Hub is served from fixture pages: the GAW reports page is a
  # numbered list whose anchor text is only the report title, and the WMO-No. 8
  # page states its current edition on one line. Nothing is fetched per record —
  # the seed record is built from the entry itself.
  let(:adapter_class) { described_class }
  let(:adapter) { adapter_class.new }
  let(:ctx) { build_context(adapter) }

  let(:gaw_page) do
    <<~HTML
      <html><body>
        <h1>GAW Reports</h1>
        <p>289.&nbsp;<a href="https://library.wmo.int/records/item/68586-gaw-289">System and Performance Audit</a></p>
        <p>288. <a href="https://library.wmo.int/records/item/68689-gaw-288">Another report</a></p>
        <p>Not a numbered entry <a href="https://library.wmo.int/records/item/1-x">x</a></p>
      </body></html>
    HTML
  end

  let(:wmo_no_8_page) do
    <<~HTML
      <html><body>
        <h1>Guide to Instruments and Methods of Observation (WMO-No. 8)</h1>
        <p>
          <a href="https://library.wmo.int/records?refine[WMO_number][]=8">
            <strong>(WMO-No. 8), 2021/2018 edition</strong></a>
        </p>
      </body></html>
    HTML
  end

  before do
    hub = Relaton::Fetch::Adapters::Wmo::Sources::KnowledgeHub
    stub_request(:get, hub::GAW_REPORTS_PAGE).to_return(status: 200, body: gaw_page)
    stub_request(:get, hub::WMO_NO_8_PAGE).to_return(status: 200, body: wmo_no_8_page)
  end

  let(:records) { adapter.enumerate(ctx) }
  let(:fetchable_records) { records }

  let(:written_ids) do
    [
      "GAW Report No. 289",
      "GAW Report No. 288",
      "WMO-No. 8, 2021/2018 edition",
    ]
  end
  # A hub entry is a parsed Pubid::Wmo id or it is not an entry at all, so the
  # corpus holds neither a failing nor an unparseable record.
  let(:failing_id) { nil }
  let(:unparseable_id) { nil }
  # The hub states no modification date: `--since` filters nothing.
  let(:since_date) { Date.new(2020, 1, 1) }
  let(:ids_since) { written_ids }
  let(:crawl_options) { {} }

  it_behaves_like "a relaton-fetch adapter"
  it_behaves_like "a relaton-fetch crawl pipeline"

  describe "its declarations" do
    it "enumerates the Knowledge Hub itself" do
      expect(adapter_class.settings[:mode]).to eq(:enumerable)
      expect(adapter_class.resolved_item_class).to eq(Relaton::Wmo::Item)
      expect(adapter_class.pubid_class).to eq(::Pubid::Wmo::Identifier)
      expect(adapter_class.settings[:default_prefix]).to eq("WMO")
    end

    it "publishes no legacy index, because the repository postdates the migration" do
      expect(adapter_class.settings[:derives_v1]).to be(false)
    end

    it "never deletes, because the seed pass never does" do
      expect(adapter_class.settings[:prune]).to eq(:none)
    end
  end

  describe "#enumerate" do
    it "reads the numbered GAW list and the WMO-No. 8 edition line" do
      expect(records.map(&:printed_id)).to eq(written_ids)
    end

    it "carries each entry's title and e-Library link" do
      gaw = records.first

      expect(gaw.url).to eq("https://library.wmo.int/records/item/68586-gaw-289")
      expect(gaw.raw["title"]).to eq("System and Performance Audit")
    end

    it "reads the hub through the crawl's own agent" do
      records

      expect(ctx.http.hosts).to include("community.wmo.int")
    end
  end

  describe "#fetch" do
    it "writes the seed record through the WMO flavor model" do
      document = adapter.fetch(records.first, ctx)

      expect(document.item).to be_a(Relaton::Wmo::ItemData)
      expect(document.printed_id).to eq("GAW Report No. 289")
      expect(document.item.title.first.content).to eq("System and Performance Audit")
      expect(document.item.ext.doctype).to eq("report")
    end

    it "never overwrites a record data/ already carries" do
      # The e-Library walk's fuller metadata must survive the daily seed pass.
      existing = Relaton::Wmo::Item.from_hash(
        "id" => "GAW Report No. 289",
        "type" => "standard",
        "title" => [{ "content" => "Walk-crawled title", "type" => "main" }],
        "docidentifier" => [{ "content" => "GAW Report No. 289", "type" => "WMO", "primary" => true }],
        "ext" => { "doctype" => "report", "flavor" => "wmo" },
      )
      ctx.store.write(adapter.file_name_for(Relaton::Fetch::Document.new(item: existing)), existing.to_yaml)

      document = adapter.fetch(records.first, ctx)

      expect(document.item.title.first.content).to eq("Walk-crawled title")
    end
  end

  describe "#file_name_for" do
    it "is the Pubid::Wmo slug, with the id's dots as dashes" do
      documents = records.map { |record| adapter.fetch(record, ctx) }

      expect(documents.map { |doc| adapter.file_name_for(doc) })
        .to eq(%w[wmo-gaw-289 wmo-gaw-288 wmo-8-ed2021-2018])
    end
  end

  describe "#index_aliases" do
    it "adds an alias row for another docidentifier that parses as a Pubid::Wmo id" do
      item = Relaton::Wmo::Item.from_hash(
        "id" => "GAW Report No. 289",
        "type" => "standard",
        "title" => [{ "content" => "A title", "type" => "main" }],
        "docidentifier" => [
          { "content" => "GAW Report No. 289", "type" => "WMO", "primary" => true },
          { "content" => "WMO/TD-No. 9999", "type" => "WMO" },
        ],
        "ext" => { "doctype" => "report", "flavor" => "wmo" },
      )

      expect(adapter.index_aliases(item).map(&:to_s)).to eq(["WMO/TD-No. 9999"])
    end

    it "indexes both spellings, so either resolves to the same file" do
      FileUtils.mkdir_p(ctx.store.dir)
      item = Relaton::Wmo::Item.from_hash(
        "id" => "GAW Report No. 289",
        "type" => "standard",
        "title" => [{ "content" => "A title", "type" => "main" }],
        "docidentifier" => [
          { "content" => "GAW Report No. 289", "type" => "WMO", "primary" => true },
          { "content" => "WMO/TD-No. 9999", "type" => "WMO" },
        ],
        "ext" => { "doctype" => "report", "flavor" => "wmo" },
      )
      ctx.store.write("wmo-gaw-289", item.to_yaml)
      Relaton::Fetch::IndexBuilder.new(adapter_class.new, ctx).build

      rows = YAML.safe_load_file(File.join(output_root, "index-v2.yaml"),
                                 permitted_classes: [Date, Symbol])
      expect(rows.size).to eq(2)
      expect(rows.map { |row| row[:id]["series"] }).to contain_exactly("GAW", "TD")
      expect(rows.map { |row| row[:file] }).to all(eq("data/wmo-gaw-289.yaml"))
      expect(JSON.parse(File.read(File.join(output_root, "index-v2.release.json")))["count"])
        .to eq(2)
    end
  end
end

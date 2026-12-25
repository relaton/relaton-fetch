# frozen_string_literal: true

require "relaton/gb"
require "relaton/gb/gb_scraper"
require "relaton/core/http_agent"

RSpec.describe Relaton::Fetch::Adapters::Gb do
  # The portal is served from a generated listing page (the real one's markup)
  # and one recorded detail page. `GbScraper.scrapped_data` reads the printed
  # identifier off the hit, not the page, so one detail page serves every
  # record; the last hit's detail page is empty, which is the corpus's "the page
  # shape changed" case.
  let(:adapter_class) { described_class }
  let(:adapter) { adapter_class.new }
  let(:ctx) { build_context(adapter, crawl_options) }

  let(:detail_page) do
    File.read(File.expand_path("../fixtures/gb/detail-page.html", __dir__), encoding: "UTF-8")
  end

  # [code, hcno, status, release date]
  let(:rows) do
    [
      ["GB/T 1.1-2020", "A1", "现行", "2020-03-31"],
      ["GB/T 1.2-2020", "A2", "现行", "2020-03-31"],
      ["GB 2024-2016", "A3", "现行", "2016-05-13"],
      ["GB 5083-1999", "A4", "现行", "1999-05-31"],
      ["GB/Z 316-2026", "A5", "现行", "2026-11-30"],
      ["GB/Z 20539-2006", "A6", "废止", "2006-09-18"],
      ["GB/T 5606.1-2004", "A7", "现行", "2004-12-14"],
      ["GB/T 5606.2-2005", "A8", "现行", "2005-07-11"],
      ["GB/T 20223-2014", "A9", "现行", "2014-09-03"],
      ["GB/T 20223-2006", "AA", "废止", "2006-07-20"],
      ["GB 3101-1993", "AB", "现行", "1993-08-01"],
      ["GB/T 3102.1-1993", "AC", "现行", "1993-08-01"],
      ["GB/T 99999-2026", "AD", "现行", "2026-01-01"],
    ]
  end

  let(:listing_page) do
    <<~HTML
      <!DOCTYPE html>
      <html><head><script type="text/javascript">
        var p1 = '2'; var pageSize = 200; var count = 1;
      </script></head><body>
      <table class="table result_list"><tbody><tr><th>序号</th><th>标准号</th></tr></tbody>
      <tbody>
      #{
        rows.each_with_index.map do |(code, pid, status, release), index|
          "<tr><td>#{index + 1}</td>" \
            "<td><a href=\"javascript:void(0)\" onclick=\"showInfo('#{pid}');\">#{code}</a></td>" \
            "<td></td><td></td><td></td><td></td>" \
            "<td><span>#{status}</span></td><td>#{release} 00:00:00.0</td><td></td><td></td></tr>"
        end.join("\n")
      }
      </tbody></table></body></html>
    HTML
  end

  let(:listing_url) do
    "https://openstd.samr.gov.cn/bzgk/std/std_list?page=1&pageSize=200" \
      "&p.p1=2&p.p90=circulation_date&p.p91=desc"
  end

  before do
    stub_request(:get, listing_url).to_return(body: listing_page)
    stub_request(:get, %r{\Ahttp://openstd\.samr\.gov\.cn/bzgk/gb/newGbInfo\?hcno=})
      .to_return(body: detail_page)
    # The last hit's page has lost its structure.
    stub_request(:get, "http://openstd.samr.gov.cn/bzgk/gb/newGbInfo?hcno=AD")
      .to_return(body: "<html><body><p>nothing</p></body></html>")
  end

  let(:records) { adapter.enumerate(ctx) }
  let(:fetchable_records) { records.reject { |record| record.printed_id == failing_id } }

  let(:written_ids) { rows.first(12).map(&:first) }
  let(:failing_id) { "GB/T 99999-2026" }
  # Every code the catalogue prints parses, so the corpus holds no
  # "reported, never dropped" case.
  let(:unparseable_id) { nil }
  # The listing's release date is the record's date, so `--since` is real here.
  let(:since_date) { Date.new(2015, 1, 1) }
  let(:ids_since) do
    ["GB/T 1.1-2020", "GB/T 1.2-2020", "GB 2024-2016", "GB/Z 316-2026"]
  end
  let(:crawl_options) { { extra: { "types" => "2" } } }

  it_behaves_like "a relaton-fetch adapter"
  it_behaves_like "a relaton-fetch crawl pipeline"

  describe "its load" do
    # `relaton/gb` loads the flavor's model, bibliography and hits but not its
    # page scraper. The adapter calls `GbScraper.scrapped_data` per record, so
    # it has to load that file itself: a spec that required it hid the miss
    # until the nightly ran in a fresh bundle and failed before any write.
    it "loads the flavor's page scraper, so a fresh bundle has it" do
      lib = File.expand_path("../../lib", __dir__)
      script = 'require "bundler/setup"; require "relaton-fetch"; ' \
               'Relaton::Fetch::Registry.fetch!("gb"); print Relaton::Gb::GbScraper::DOC_URL'
      out = IO.popen([RbConfig.ruby, "-I", lib, "-e", script], &:read)
      status = $?

      expect(status.success?).to be(true), out
      expect(out).to eq(Relaton::Gb::GbScraper::DOC_URL)
    end
  end

  describe "its declarations" do
    it "enumerates the catalogue itself" do
      expect(adapter_class.settings[:mode]).to eq(:enumerable)
      expect(adapter_class.resolved_item_class).to eq(Relaton::Gb::Item)
      expect(adapter_class.pubid_class).to eq(::Pubid::Gb::Identifier)
      expect(adapter_class.settings[:default_prefix]).to eq("Chinese Standard")
    end

    it "publishes no legacy index, because the repository postdates the migration" do
      expect(adapter_class.settings[:derives_v1]).to be(false)
    end

    it "prunes behind the guard, which is the repository's own 90% ratio guard" do
      expect(adapter_class.settings[:prune]).to eq(:guard)
    end

    it "names its own flags" do
      expect(adapter_class.settings[:extra_options].keys).to eq(%w[types page_workers])
    end
  end

  describe "#enumerate" do
    it "reads code, hcno, status and release date from each result row" do
      expect(records.map(&:printed_id)).to eq(rows.map(&:first))
      expect(records.first.raw["hit"]).to be_a(Relaton::Gb::Hit)
      expect(records.first.raw["hit"].pid).to eq("A1")
      expect(records.first.updated_at).to eq(Date.new(2020, 3, 31))
    end

    it "walks every page the listing's own script counts" do
      two_pages = listing_page.sub("var count = 1;", "var count = 2;")
      stub_request(:get, listing_url).to_return(body: two_pages)
      stub_request(:get, "https://openstd.samr.gov.cn/bzgk/std/std_list?page=2&pageSize=200" \
                         "&p.p1=2&p.p90=circulation_date&p.p91=desc")
        .to_return(body: two_pages)

      expect(adapter.enumerate(ctx).size).to eq(rows.size)
    end

    it "reads the catalogue through the crawl's own agent" do
      records

      expect(ctx.http.hosts).to include("openstd.samr.gov.cn")
    end
  end

  describe "#fetch" do
    it "parses the detail page with the gem's own scraper, and stamps no fetch date" do
      document = adapter.fetch(records.first, ctx)

      expect(document.item).to be_a(Relaton::Gb::ItemData)
      expect(document.printed_id).to eq("GB/T 1.1-2020")
      expect(document.item.fetched).to be_nil
      expect(document.item.language).to eq(["zh"])
      expect(document.source_url).to eq("http://openstd.samr.gov.cn/bzgk/gb/newGbInfo?hcno=A1")
    end

    it "raises UpstreamChanged when the detail page carries no readable data" do
      gone = records.find { |record| record.printed_id == failing_id }

      expect { adapter.fetch(gone, ctx) }
        .to raise_error(Relaton::Fetch::Errors::UpstreamChanged, /no readable data/)
    end

    it "drops a CCS code the cnccs reference data cannot resolve" do
      document = adapter.fetch(records.first, ctx)

      expect(Array(document.item.ext.ccs).map(&:code)).to all(match(/\A[A-Z0-9]+\z/))
    end
  end

  describe "#file_name_for" do
    it "is the code, lower-cased, with every punctuation run as one dash" do
      documents = fetchable_records.map { |record| adapter.fetch(record, ctx) }

      expect(documents.map { |doc| adapter.file_name_for(doc) }).to eq(
        %w[gb-t-1-1-2020 gb-t-1-2-2020 gb-2024-2016 gb-5083-1999 gb-z-316-2026
           gb-z-20539-2006 gb-t-5606-1-2004 gb-t-5606-2-2005 gb-t-20223-2014
           gb-t-20223-2006 gb-3101-1993 gb-t-3102-1-1993],
      )
    end
  end
end

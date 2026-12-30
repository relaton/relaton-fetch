# frozen_string_literal: true

require "json"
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

  # The engineering-construction national standards (GB/GB-T/GB-Z 5xxxx) come

  # The engineering-construction national standards (GB/GB-T/GB-Z 5xxxx) come
  # from the official sources: 住房和城乡建设部 标准公告 and 国标电子书库.
  describe "the official engineering-construction source" do
    let(:mohurd) { Relaton::Fetch::Adapters::Gb::Mohurd }
    let(:ebook) { Relaton::Fetch::Adapters::Gb::Ebook }
    let(:official_mod) { Relaton::Fetch::Adapters::Gb::Official }
    let(:official_ctx) { build_context(adapter, {}) }
    let(:fixtures) { File.expand_path("../fixtures/gb", __dir__) }
    let(:article_2026) { File.read(File.join(fixtures, "mohurd_article_2026.html"), encoding: "UTF-8") }
    let(:article_2018) { File.read(File.join(fixtures, "mohurd_article_2018_revision.html"), encoding: "UTF-8") }
    let(:index_html) { File.read(File.join(fixtures, "mohurd_bzgg_index.html"), encoding: "UTF-8") }
    let(:ebook_html) { File.read(File.join(fixtures, "ebook_search_gb50016.html"), encoding: "UTF-8") }
    let(:empty_portal) do
      '<html><body><table class="table result_list"><tbody><tr><th>序号</th></tr>' \
        "<tbody></tbody></table></body></html>"
    end
    let(:fire_url) { "https://www.mohurd.gov.cn/gongkai/zc/wjk/art/2018/art_17339_235971.html" }
    let(:new_url) { "https://www.mohurd.gov.cn/gongkai/zc/wjk/art/2026/art_fa8770048aa24b159f69025548c6c812.html" }
    let(:unit_json) do
      html = <<~HTML
        <div class="pagination" rows="20" count="20" pageNo="1"></div>
        <ul>
          <li class="date"><a class="fl" href="/gongkai/zc/wjk/art/2018/art_17339_235971.html" title="住房城乡建设部关于发布国家标准《建筑设计防火规范》局部修订的公告">建筑设计防火规范</a><span class="date-info">2018-05-09</span></li>
          <li class="date"><a class="fl" href="/gongkai/zc/wjk/art/2026/art_fa8770048aa24b159f69025548c6c812.html" title="住房城乡建设部关于发布国家标准《房屋修缮工程工程量计算标准》的公告">房屋修缮</a><span class="date-info">2026-11-30</span></li>
        </ul>
      HTML
      JSON.generate({ "data" => { "html" => html } })
    end

    before do
      [1, 2, 3].each do |type|
        stub_request(:get, "https://openstd.samr.gov.cn/bzgk/std/std_list?page=1&pageSize=200" \
                           "&p.p1=#{type}&p.p90=circulation_date&p.p91=desc")
          .to_return(body: empty_portal)
      end
      stub_request(:get, mohurd::COLUMN_URL).to_return(body: index_html)
      stub_request(:get, %r{\Ahttps://www\.mohurd\.gov\.cn/api-gateway/jpaas-publish-server/front/page/build/unit\?})
        .to_return(body: unit_json)
      stub_request(:get, fire_url).to_return(body: article_2018)
      stub_request(:get, new_url).to_return(body: article_2026)
      stub_request(:get, %r{\Ahttps://ebook\.chinabuilding\.com\.cn/zbooklib/search\?})
        .to_return(body: ebook_html)
    end

    it "enumerates the official records alongside the openstd hits" do
      records = adapter.enumerate(official_ctx)
      fire = records.find { |record| record.printed_id == "GB 50016-2014" }
      fresh = records.find { |record| record.printed_id == "GB/T 51479-2026" }

      expect(fire).not_to be_nil
      expect(fire.raw["official"]).to be_a(official_mod::Record)
      expect(fire.raw["official"].printed).to eq "GB 50016-2014（2018年版）"
      expect(fire.url).to eq fire_url
      expect(fire.updated_at).to eq(Date.new(2018, 3, 30))
      expect(fresh.url).to eq new_url
      expect(fresh.updated_at).to eq(Date.new(2026, 10, 23))
    end

    it "skips the official source when --types restricts the openstd catalogue" do
      adapter.enumerate(ctx)

      expect(a_request(:get, %r{\Ahttps://www\.mohurd\.gov\.cn/})).not_to have_been_made
      expect(a_request(:get, %r{\Ahttps://ebook\.chinabuilding\.com\.cn/})).not_to have_been_made
    end

    it "reads the official pages through the crawl's own agent" do
      adapter.enumerate(official_ctx)

      expect(official_ctx.http.hosts).to include("www.mohurd.gov.cn", "ebook.chinabuilding.com.cn")
    end

    it "builds the document from the official record the enumeration read" do
      record = adapter.enumerate(official_ctx).find { |r| r.printed_id == "GB 50016-2014" }
      document = adapter.fetch(record, official_ctx)

      expect(document.item).to be_a(Relaton::Gb::ItemData)
      expect(document.printed_id).to eq "GB 50016-2014"
      expect(document.item.docidentifier.map(&:content)).to eq ["GB 50016-2014", "GB 50016-2014（2018年版）"]
      expect(document.item.title.first.content).to eq "建筑设计防火规范"
      expect(document.item.date.map { |d| [d.type, d.at.to_s] })
        .to eq [["published", "2018-03-30"], ["implemented", "2018-10-01"]]
      expect(document.item.status.stage.content).to eq "activated"
      expect(document.item.fetched).to be_nil
      expect(document.source_url).to eq record.url
      expect(adapter.file_name_for(document)).to eq "gb-50016-2014"
    end

    it "crawls the official records into the repository with the shared pipeline" do
      adapter.run(official_ctx)

      expect(output_files).to include("data/gb-50016-2014.yaml")
      expect(output_files).to include("data/gb-t-51479-2026.yaml")
      item = Relaton::Gb::Item.from_yaml(
        File.read(File.join(output_root, "data/gb-50016-2014.yaml"), encoding: "UTF-8"),
      )
      expect(item.docidentifier.first.content).to eq "GB 50016-2014"
      expect(item.ext.gbtype.topic).to eq "engineering-and-construction"
    end
  end

  describe "Mohurd" do
    let(:mohurd) { Relaton::Fetch::Adapters::Gb::Mohurd }
    let(:fixtures) { File.expand_path("../fixtures/gb", __dir__) }
    let(:article_2026) { File.read(File.join(fixtures, "mohurd_article_2026.html"), encoding: "UTF-8") }
    let(:article_2018) { File.read(File.join(fixtures, "mohurd_article_2018_revision.html"), encoding: "UTF-8") }
    let(:article_2006) { File.read(File.join(fixtures, "mohurd_article_2006.html"), encoding: "UTF-8") }

    it "reads the metadata list of the 信息公开 article template" do
      announcement = mohurd.parse_article(article_2026, "https://www.mohurd.gov.cn/a")

      expect(announcement.name).to eq "房屋修缮工程工程量计算标准"
      expect(announcement.code).to eq "GB/T 51479-2026"
      expect(announcement.published).to eq "2026-10-23"
      expect(announcement.implemented).to eq "2027-02-01"
      expect(announcement.issuer).to eq "住房城乡建设部"
      expect(announcement.revision).to be false
    end

    it "reads a 局部修订 notice and the older 普通文章页 template" do
      revision = mohurd.parse_article(article_2018, "https://www.mohurd.gov.cn/b")
      old = mohurd.parse_article(article_2006, "https://www.mohurd.gov.cn/c")

      expect(revision.code).to eq "GB 50016-2014"
      expect(revision.published).to eq "2018-03-30"
      expect(revision.implemented).to eq "2018-10-01"
      expect(revision.revision).to be true
      expect(old.code).to eq "GB 50016-2006"
      expect(old.published).to eq "2006-07-21"
      expect(old.implemented).to eq "2006-12-01"
    end

    it "keeps national-standard notices and drops the other notices" do
      expect(mohurd.national?("住房城乡建设部关于发布国家标准《房屋修缮工程工程量计算标准》的公告")).to be true
      expect(mohurd.national?("住房城乡建设部关于发布行业标准《住房公积金基础数据标准》的公告")).to be false
      expect(mohurd.national?("住房城乡建设部关于发布《建筑设计防火规范》等7项工程建设标准英文版的公告")).to be false
    end

    it "normalizes the standard number from the notice body" do
      expect(mohurd.code_of("现批准《建筑设计防火规范》为国家标准，编号为GB50016-2014，自2015年5月1日起实施。"))
        .to eq "GB 50016-2014"
      expect(mohurd.code_of("现批准国家标准《建筑设计防火规范》GB50016-2014局部修订的条文，自2018年10月1日起实施。"))
        .to eq "GB 50016-2014"
      expect(mohurd.code_of("现批准《某标准》为国家标准，编号为GB/T 1.1-2020。")).to be_nil
    end
  end

  describe "Ebook" do
    let(:ebook) { Relaton::Fetch::Adapters::Gb::Ebook }
    let(:fixtures) { File.expand_path("../fixtures/gb", __dir__) }
    let(:search_page) { File.read(File.join(fixtures, "ebook_search_gb50016.html"), encoding: "UTF-8") }

    it "reads every result card's code, title, status, dates and detail url" do
      entries = ebook.parse_page(search_page)
      current = entries.find { |entry| entry.code == "GB50016-2014(2018年版)" }
      old = entries.find { |entry| entry.code == "GB50016-2014" }

      expect(ebook.total_of(search_page)).to eq 48
      expect(current.title).to eq "建筑设计防火规范(2018年版)"
      expect(current.status).to eq "现行"
      expect(current.published).to eq "2018-03-30"
      expect(current.implemented).to eq "2018-10-01"
      expect(current.abolished).to be_nil
      expect(current.url).to include "bookID=104559"
      expect(old.status).to eq "废止"
      expect(old.abolished).to eq "2018-10-01"
    end

    it "addresses the catalogue search and the detail page" do
      expect(ebook.search_url("GB5", 2)).to include("SearchKey=GB5", "fieldType=Bookcode", "PageIndex=2")
      expect(ebook.book_url("104559")).to include "bookID=104559"
    end
  end

  describe "Official" do
    let(:official_mod) { Relaton::Fetch::Adapters::Gb::Official }
    let(:mohurd) { Relaton::Fetch::Adapters::Gb::Mohurd }
    let(:ebook) { Relaton::Fetch::Adapters::Gb::Ebook }

    def announcement(**attrs)
      mohurd::Announcement.new(**{
        url: "https://www.mohurd.gov.cn/notice", title: "住房城乡建设部关于发布国家标准《某标准》的公告",
        name: "某标准", code: "GB 50016-2014", published: "2014-08-27", implemented: "2015-05-01",
        issuer: "住房城乡建设部", doc_no: "公告第517号", revision: false, list_date: "2014-08-28",
      }.merge(attrs))
    end

    def entry(**attrs)
      merged = {
        book_id: "1", url: nil, code: "GB50016-2014", title: "建筑设计防火规范",
        status: "现行", published: "2014-08-27", implemented: "2015-05-01", abolished: nil,
      }.merge(attrs)
      merged[:url] ||= ebook.book_url(merged[:book_id])
      ebook::Entry.new(**merged)
    end

    it "splits an e-book code into the base designation and the edition note" do
      parsed = official_mod.parse_ebook_code(entry(code: "GB50016-2014(2018年版)", title: "建筑设计防火规范(2018年版)"))

      expect(parsed[:base]).to eq "GB 50016-2014"
      expect(parsed[:printed]).to eq "GB 50016-2014（2018年版）"
      expect(parsed[:title]).to eq "建筑设计防火规范"
      expect(parsed[:edition_year]).to eq "2018"
      expect(official_mod.parse_ebook_code(entry(code: "GB 50285-98", title: "道路工程制图标准"))[:base])
        .to eq "GB 50285-1998"
    end

    it "drops translations, drafts and commentary volumes" do
      expect(official_mod.draft_entry?(entry(code: "GB50016-2014（2018）英文版", title: "建筑设计防火规范（英文版）"))).to be true
      expect(official_mod.draft_entry?(entry(code: "GB50017-2017-T", title: "钢结构设计标准(条文说明)"))).to be true
      expect(official_mod.draft_entry?(entry(code: "GB50016-2014(2018年版)", title: "建筑设计防火规范(2018年版)"))).to be false
    end

    it "prefers the current edition, then the newest edition year" do
      old = entry(code: "GB50016-2014", status: "废止", abolished: "2018-10-01")
      current = entry(book_id: "104559", code: "GB50016-2014(2018年版)", status: "现行", published: "2018-03-30")
      selected = official_mod.select_entries([old, current])

      expect(selected["GB 50016-2014"].last).to be current
    end

    it "joins an edition's e-book metadata with its official announcement" do
      revision = announcement(
        url: "https://www.mohurd.gov.cn/notice/2018", published: "2018-03-30", implemented: "2018-10-01",
        revision: true, name: "建筑设计防火规范",
      )
      entries = [
        entry(code: "GB50016-2014", status: "废止", abolished: "2018-10-01"),
        entry(book_id: "104559", code: "GB50016-2014(2018年版)", title: "建筑设计防火规范(2018年版)",
              status: "现行", published: "2018-03-30", implemented: "2018-10-01"),
      ]

      record = official_mod.reconcile([announcement, revision], entries).first

      expect(record.printed).to eq "GB 50016-2014（2018年版）"
      expect(record.published).to eq "2018-03-30"
      expect(record.status).to eq "activated"
      expect(record.source).to eq "https://www.mohurd.gov.cn/notice/2018"
      expect(record.publisher.first).to eq "中华人民共和国住房和城乡建设部"
    end

    it "builds a pre-2000 record from the e-book catalogue alone" do
      entries = [entry(book_id: "57769", code: "GB 50031-91", title: "乙炔站设计规范",
                       status: "废止", published: "1991-11-15", implemented: "1992-07-01")]

      record = official_mod.reconcile([], entries).first

      expect(record.docid.to_s).to eq "GB 50031-1991"
      expect(record.source).to include "bookID=57769"
      expect(record.publisher.first).to eq "中华人民共和国建设部"
    end

    it "builds an item that round-trips through YAML and carries the official fields" do
      record = official_mod.reconcile(
        [announcement(implemented: "2018-10-01", published: "2018-03-30",
                      url: "https://www.mohurd.gov.cn/notice/2018", revision: true,
                      name: "建筑设计防火规范")],
        [entry(book_id: "104559", code: "GB50016-2014(2018年版)", title: "建筑设计防火规范(2018年版)",
               status: "现行", published: "2018-03-30", implemented: "2018-10-01")],
      ).first
      item = official_mod.build_item(record)

      expect(Relaton::Gb::Item.from_yaml(item.to_yaml).to_yaml).to eq item.to_yaml
      expect(item.docidentifier.map(&:content)).to eq ["GB 50016-2014", "GB 50016-2014（2018年版）"]
      expect(item.status.stage.content).to eq "activated"
      expect(item.ext.gbtype.topic).to eq "engineering-and-construction"
      expect(item.ext.plannumber).to eq "GB 50016"
      expect(item.source.first.content).to eq "https://www.mohurd.gov.cn/notice/2018"
    end
  end
end

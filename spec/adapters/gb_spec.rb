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

  # The engineering-construction national standards (GB/GB-T/GB-Z 5xxxx) come
  # from jianbiaoku.com: the openstd catalogue excludes them.
  describe "the jianbiaoku engineering-construction source" do
    let(:jianbiaoku) { Relaton::Fetch::Adapters::Gb::Jianbiaoku }
    let(:jianbiaoku_ctx) { build_context(adapter, {}) }
    let(:list_html) do
      File.read(File.expand_path("../fixtures/gb/jianbiaoku_list117.html", __dir__), encoding: "UTF-8")
    end
    let(:book_html) do
      File.read(File.expand_path("../fixtures/gb/jianbiaoku_book108603.html", __dir__), encoding: "UTF-8")
    end
    let(:chapter_html) do
      File.read(File.expand_path("../fixtures/gb/jianbiaoku_chapter108603.html", __dir__), encoding: "UTF-8")
    end
    let(:empty_listing) { "<html><body></body></html>" }
    let(:empty_portal) do
      '<html><body><table class="table result_list"><tbody><tr><th>序号</th></tr>' \
        "<tbody></tbody></table></body></html>"
    end

    before do
      # The openstd catalogue answers no hits in these examples; the recordings
      # are the jianbiaoku category listing, book page and first chapter.
      [1, 2, 3].each do |type|
        stub_request(:get, "https://openstd.samr.gov.cn/bzgk/std/std_list?page=1&pageSize=200" \
                           "&p.p1=#{type}&p.p90=circulation_date&p.p91=desc")
          .to_return(body: empty_portal)
      end
      (jianbiaoku::CATEGORIES - [117]).each do |category|
        stub_request(:get, jianbiaoku.page_url(category, 1)).to_return(body: empty_listing)
      end
      stub_request(:get, jianbiaoku.page_url(117, 1)).to_return(body: list_html)
      (2..jianbiaoku.page_count(list_html)).each do |page|
        stub_request(:get, jianbiaoku.page_url(117, page)).to_return(body: empty_listing)
      end
    end

    def jianbiaoku_row(id, title, designation, date)
      '<div class="book_item"><span class="book_name">' \
        "<a href=\"/webarbs/book/#{id}.shtml\">#{title}</a></span>" \
        "<span class=\"book_version\">#{designation}</span>" \
        "<span class=\"book_date\">#{date}</span></div>"
    end

    it "enumerates the engineering-construction books from the category listings" do
      records = adapter.enumerate(jianbiaoku_ctx)

      expect(records.size).to eq(26)
      fire = records.find { |record| record.printed_id == "GB 50016-2014" }
      expect(fire.url).to eq("http://www.jianbiaoku.com/webarbs/book/56160.shtml")
      expect(fire.updated_at).to eq(Date.new(2024, 6, 21))
      expect(fire.raw["jianbiaoku"]).to eq("56160")
      expect(fire.raw["book"].designation).to eq("GB 50016-2014（2018年版）")
      expect(records.map(&:printed_id)).not_to include("GB 48014-2026")
    end

    it "walks every page the listing's own count names" do
      stub_request(:get, jianbiaoku.page_url(117, 40))
        .to_return(body: jianbiaoku_row(999, "某标准", "GB 50999-2020", "2024-01-01"))

      expect(adapter.enumerate(jianbiaoku_ctx).map(&:printed_id)).to include("GB 50999-2020")
    end

    it "dedupes by book id and by base designation, the newest listing row winning" do
      page117 = jianbiaoku_row(5, "建筑设计防火规范", "GB 50016-2014（2018年版）", "2024-06-21") +
                jianbiaoku_row(6, "建筑设计防火规范", "GB 50016-2014", "2020-01-01") +
                jianbiaoku_row(7, "绿色建筑评价标准", "GB/T 50378-2019", "2019-03-13") +
                '<div class="pages_bar" data-page-count="1"></div>'
      page118 = jianbiaoku_row(5, "建筑设计防火规范", "GB 50016-2014（2018年版）", "2024-06-21")
      stub_request(:get, jianbiaoku.page_url(117, 1)).to_return(body: page117)
      stub_request(:get, jianbiaoku.page_url(118, 1)).to_return(body: page118)

      records = adapter.enumerate(jianbiaoku_ctx)

      expect(records.map(&:printed_id)).to eq(["GB 50016-2014", "GB/T 50378-2019"])
      expect(records.first.raw["jianbiaoku"]).to eq("5")
      expect(records.first.raw["book"].designation).to eq("GB 50016-2014（2018年版）")
    end

    it "skips the jianbiaoku source when --types restricts the openstd catalogue" do
      adapter.enumerate(ctx)

      expect(a_request(:get, %r{\Ahttp://www\.jianbiaoku\.com/})).not_to have_been_made
    end

    it "reads the listing through the crawl's own agent" do
      adapter.enumerate(jianbiaoku_ctx)

      expect(jianbiaoku_ctx.http.hosts).to include("www.jianbiaoku.com")
    end

    context "with one book listed" do
      let(:one_book_listing) do
        '<!DOCTYPE html><html><body>' \
          '<div class="book_item"><span class="book_name">' \
          '<a href="/webarbs/book/108603.shtml">工业建筑节能设计统一标准[附条文说明]</a></span>' \
          '<span class="book_version">GB 51245-2017</span>' \
          '<span class="book_date">2024-05-01</span></div>' \
          '<div class="pages_bar" data-page-count="1"></div>' \
          "</body></html>"
      end

      before do
        stub_request(:get, jianbiaoku.page_url(117, 1)).to_return(body: one_book_listing)
        stub_request(:get, "http://www.jianbiaoku.com/webarbs/book/108603.shtml")
          .to_return(body: book_html)
        stub_request(:get, "http://www.jianbiaoku.com/webarbs/book/108603/3206053.shtml")
          .to_return(body: chapter_html)
      end

      let(:record) { adapter.enumerate(jianbiaoku_ctx).first }

      it "builds the document from the book page and its first chapter preamble" do
        document = adapter.fetch(record, jianbiaoku_ctx)

        expect(document.item).to be_a(Relaton::Gb::ItemData)
        expect(document.printed_id).to eq("GB 51245-2017")
        expect(document.item.title.first.content).to eq("工业建筑节能设计统一标准")
        expect(document.item.date.first.at.to_s).to eq("2017-05-27")
        expect(document.item.contributor.first.organization.name.first.content)
          .to eq("中华人民共和国住房和城乡建设部")
        expect(document.item.source.first.content).to eq("http://www.jianbiaoku.com/webarbs/book/108603.shtml")
        expect(document.item.ext.gbtype.topic).to eq("engineering-and-construction")
        expect(document.item.fetched).to be_nil
        expect(document.source_url).to eq(record.url)
      end

      it "names the file after the base designation" do
        document = adapter.fetch(record, jianbiaoku_ctx)

        expect(adapter.file_name_for(document)).to eq("gb-51245-2017")
      end

      it "falls back to the listing's title and designation when the book page has no metadata" do
        stub_request(:get, "http://www.jianbiaoku.com/webarbs/book/108603.shtml")
          .to_return(body: "<html></html>")

        document = adapter.fetch(record, jianbiaoku_ctx)

        expect(document.printed_id).to eq("GB 51245-2017")
        expect(document.item.title.first.content).to eq("工业建筑节能设计统一标准")
        expect(Array(document.item.date)).to be_empty
      end

      it "propagates a missing book page as an upstream error" do
        stub_request(:get, "http://www.jianbiaoku.com/webarbs/book/108603.shtml")
          .to_return(status: 404)

        expect { adapter.fetch(record, jianbiaoku_ctx) }
          .to raise_error(Relaton::Fetch::Errors::UpstreamError)
      end

      it "crawls the book into the repository with the shared pipeline" do
        adapter.run(jianbiaoku_ctx)

        expect(output_files).to include("data/gb-51245-2017.yaml")
        item = Relaton::Gb::Item.from_yaml(
          File.read(File.join(output_root, "data/gb-51245-2017.yaml"), encoding: "UTF-8"),
        )
        expect(item.docidentifier.first.content).to eq("GB 51245-2017")
        expect(item.ext.gbtype.topic).to eq("engineering-and-construction")
      end
    end
  end

  describe "Jianbiaoku" do
    let(:jianbiaoku) { Relaton::Fetch::Adapters::Gb::Jianbiaoku }
    let(:book_html) do
      File.read(File.expand_path("../fixtures/gb/jianbiaoku_book108603.html", __dir__), encoding: "UTF-8")
    end
    let(:chapter_html) do
      File.read(File.expand_path("../fixtures/gb/jianbiaoku_chapter108603.html", __dir__), encoding: "UTF-8")
    end

    it "addresses category listings, book pages and chapters" do
      expect(jianbiaoku.page_url(117, 2)).to eq "http://www.jianbiaoku.com/webarbs/list/117/2.shtml"
      expect(jianbiaoku.book_url("108603")).to eq "http://www.jianbiaoku.com/webarbs/book/108603.shtml"
      expect(jianbiaoku.chapter_url("108603", 3206053))
        .to eq "http://www.jianbiaoku.com/webarbs/book/108603/3206053.shtml"
    end

    it "reads the title, designation and first chapter link from a book page" do
      page = jianbiaoku.parse_book(book_html, "108603")

      expect(page[:title]).to eq "工业建筑节能设计统一标准"
      expect(page[:designation]).to eq "GB 51245-2017"
      expect(page[:chapter_id]).to eq "3206053"
    end

    it "reads the announcement date and the approving ministry from the chapter preamble" do
      text = jianbiaoku.text_of(chapter_html)

      expect(jianbiaoku.published_on(text)).to eq "2017-05-27"
      expect(jianbiaoku.publisher_of(text)).to eq [
        "中华人民共和国住房和城乡建设部",
        "Ministry of Housing and Urban-Rural Development of the People's Republic of China",
      ]
    end

    it "falls back to the implementation date when no announcement date is present" do
      expect(jianbiaoku.published_on("施行日期，2018年1月1日")).to eq "2018-01-01"
      expect(jianbiaoku.published_on("自2018年10月1日起实施")).to eq "2018-10-01"
      expect(jianbiaoku.published_on("no date here")).to be_nil
      expect(jianbiaoku.publisher_of("no ministry here")).to be_nil
    end

    it "normalizes a designation through pubid and drops the edition note" do
      expect(jianbiaoku.pubid_of("GB50016-2014（2018年版）").to_s).to eq "GB 50016-2014"
      expect(jianbiaoku.pubid_of("GB/T 50378-2019").to_s).to eq "GB/T 50378-2019"
      expect(jianbiaoku.pubid_of("JGJ 64-2017")).to be_nil
    end

    it "builds an item that round-trips through YAML" do
      docid = jianbiaoku.pubid_of("GB 51245-2017")
      item = jianbiaoku.build_item(
        docid: docid, title: "工业建筑节能设计统一标准", designation: "GB 51245-2017",
        published: "2017-05-27",
        publisher: ["中华人民共和国住房和城乡建设部",
                    "Ministry of Housing and Urban-Rural Development of the People's Republic of China"],
        source: jianbiaoku.book_url("108603"),
      )
      yaml = item.to_yaml

      expect(Relaton::Gb::Item.from_yaml(yaml).to_yaml).to eq yaml
      expect(item.docidentifier.first.primary).to be true
      expect(item.ext.gbtype.scope).to eq "national"
      expect(item.ext.gbtype.mandate).to eq "mandatory"
      expect(item.ext.gbtype.topic).to eq "engineering-and-construction"
      expect(item.ext.plannumber).to eq "GB 51245"
      expect(item.ext.structuredidentifier.project_number.origyr).to eq "2017"
    end

    it "keeps the printed edition designation as a secondary identifier" do
      item = jianbiaoku.build_item(
        docid: jianbiaoku.pubid_of("GB 50016-2014（2018年版）"),
        title: "建筑设计防火规范", designation: "GB 50016-2014（2018年版）",
        source: jianbiaoku.book_url("56160"),
      )
      recommended = jianbiaoku.build_item(
        docid: jianbiaoku.pubid_of("GB/T 50378-2019"),
        title: "绿色建筑评价标准", designation: "GB/T 50378-2019",
        source: jianbiaoku.book_url("1"),
      )

      expect(item.docidentifier.map(&:content)).to eq ["GB 50016-2014", "GB 50016-2014（2018年版）"]
      expect(item.docidentifier.first.primary).to be true
      expect(item.docidentifier.last.primary).to be_falsey
      expect(recommended.ext.gbtype.mandate).to eq "recommended"
    end
  end
end

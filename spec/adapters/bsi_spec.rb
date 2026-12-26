# frozen_string_literal: true

require "json"
require "set"
require "relaton/bsi"

RSpec.describe Relaton::Fetch::Adapters::Bsi do
  # The storefront's Algolia index is served from a fixture catalogue: one
  # query per id-range page, answered from the records whose `id` falls in the
  # range, so the walk (the bound probe, then the single leaf page the fixture
  # needs) runs for real. The walk's split is exercised separately against the
  # repository's own recorded 1000-row page.
  let(:adapter_class) { described_class }
  let(:adapter) { adapter_class.new }
  let(:ctx) { build_context(adapter, crawl_options) }

  let(:fixtures) { File.expand_path("../fixtures/bsi", __dir__) }
  let(:catalogue) { JSON.parse(File.read(File.join(fixtures, "catalogue.json"), encoding: "UTF-8"))["hits"] }
  let(:endpoint) { Relaton::Fetch::Adapters::Bsi::Catalog::ENDPOINT }

  # Answer one range query from a catalogue: the records above `lo` and up to
  # `hi`, one page of them.
  def serve_catalogue(records)
    stub_request(:post, endpoint).to_return do |request|
      body = JSON.parse(request.body)
      lo, hi = body["numericFilters"].map { |f| Integer(f.delete("^0-9"), 10) }
      hits = records.select { |hit| hit["id"] > lo && (hi.nil? || hit["id"] <= hi) }
      { body: JSON.generate("hits" => hits.first(body["hitsPerPage"])), headers: { "Content-Type" => "application/json" } }
    end
  end

  before { serve_catalogue(catalogue) }

  let(:records) { adapter.enumerate(ctx) }
  let(:fetchable_records) { records.reject { |record| record.printed_id == failing_id } }

  # The designators, cleaned of the catalogue's printed suffixes, in the
  # catalogue's order.
  let(:written_ids) do
    [
      "BS EN 50054:1999", "PAS 24:2016", "BS EN ISO 9001:2015", "BS 5250:2016", "DD 8458-1:2020",
      "BS EN 60598-2-20:2015+A11:2018", "BS ISO 9001:2015", "BS 7671:2018+A1:2020", "BS 5839-6:2019",
      "BS EN 61000-3-2:2014", "SAE AS 5652A:2025", "BS EN 13670:2009", "BSI Flex 8670:2019",
    ]
  end
  # A row whose published date the catalogue spells wrongly: the mapping
  # cannot read it.
  let(:failing_id) { "BS EN 1993-1-1:2022" }
  # A standard row whose designator the grammar cannot read: a foreign
  # designation BSI resells, so the BSI grammar never accepts it. Kept, reported.
  let(:unparseable_id) { "SAE AS 5652A:2025" }
  # The catalogue's updated_at is the record's date, so `--since` is real.
  let(:since_date) { Date.new(2026, 1, 1) }
  let(:ids_since) do
    ["BS EN 50054:1999", "PAS 24:2016", "BS EN ISO 9001:2015", "BS EN 60598-2-20:2015+A11:2018",
     "BS 7671:2018+A1:2020", "BS EN 61000-3-2:2014", "SAE AS 5652A:2025"]
  end
  let(:crawl_options) { {} }

  def run_crawl(**overrides)
    ctx = build_context(adapter_class.new, overrides)
    ctx.adapter.run(ctx)
    ctx
  end

  def data_files
    Dir[File.join(output_root, "data", "*.yaml")]
  end

  def report
    JSON.parse(File.read(File.join(output_root, "crawl-report.json")))
  end

  def index_rows(name = "index-v2")
    YAML.safe_load_file(File.join(output_root, "#{name}.yaml"), permitted_classes: [Date, Symbol])
  end

  it_behaves_like "a relaton-fetch adapter"
  it_behaves_like "a relaton-fetch crawl pipeline"

  describe "its declarations" do
    it "walks the Algolia index itself" do
      expect(adapter_class.settings[:mode]).to eq(:enumerable)
      expect(adapter_class.resolved_item_class).to eq(Relaton::Bsi::Item)
      expect(adapter_class.pubid_class).to eq(::Pubid::Bsi::Identifier)
      expect(adapter_class.settings[:default_prefix]).to eq("BSI")
    end

    it "derives the legacy index, which is the printed designation" do
      expect(adapter_class.settings[:derives_v1]).to be(true)
    end

    it "never deletes, because the repository's crawl never does" do
      expect(adapter_class.settings[:prune]).to eq(:none)
    end

    it "declares no flag of its own: --force, --limit and index cover the repository's" do
      expect(adapter_class.settings[:extra_options]).to be_empty
    end
  end

  describe "#enumerate" do
    it "proves the upper bound, then reads the leaf page, through the crawl's agent" do
      records

      expect(WebMock).to have_requested(:post, endpoint)
        .with { |request| JSON.parse(request.body)["numericFilters"] == ["id > 1000000000000"] }.once
      expect(WebMock).to have_requested(:post, endpoint)
        .with { |request| JSON.parse(request.body)["numericFilters"] == ["id > 10000000000000"] }.once
      expect(WebMock).to have_requested(:post, endpoint)
        .with { |request| JSON.parse(request.body)["numericFilters"] == ["id > 0", "id <= 10000000000000"] }.once
      expect(ctx.http.requests).to eq(3)
      expect(WebMock).to have_requested(:post, endpoint)
        .with { |request| request.headers["X-Algolia-Application-Id"] ==
                          Relaton::Fetch::Adapters::Bsi::Catalog::APP_ID &&
                          request.headers["X-Algolia-Api-Key"] == Relaton::Fetch::Adapters::Bsi::Catalog::API_KEY &&
                          JSON.parse(request.body)["attributesToRetrieve"].include?("meta") }.at_least_once
    end

    it "names each record by its cleaned designator, and carries the hit" do
      record = records.find { |r| r.raw["hit"]["handle"].start_with?("bs-5839-6-2019") }

      expect(record.printed_id).to eq("BS 5839-6:2019")
      expect(record.url).to eq("#{described_class::SHOP}/products/bs-5839-6-2019-fire-detection-and-fire-alarm-systems-for-buildings")
      expect(record.updated_at).to eq("2023-08-20T00:00:00.000Z")
      expect(record.raw["hit"]["meta"]["global"]["status"]).to eq("Current")
    end

    it "strips the catalogue's printed suffixes off the designator" do
      expect(records.map(&:printed_id)).to include("BS 7671:2018+A1:2020", "BS EN 61000-3-2:2014")
      expect(records.map(&:printed_id)).not_to include(/LOOSELEAF|LAMINATED|- TC/)
    end

    # The shop prints its product form after the designation (relaton-data-bsi#4):
    # `(CD-ROM)`, `(Pack of 10 laminated)`, `CD-ROM`, `Series Kit`, `- SET`,
    # `Version 1`. It is not part of the designation, and with it the grammar
    # cannot read a row whose designation is plain.
    def designator_for(code)
      Relaton::Fetch::Adapters::Bsi::Build.designator_of(
        "meta" => { "global" => { "primaryDesignator" => [code] } },
      )
    end

    it "strips the product-form tails the catalogue prints, repeatedly" do
      expect(designator_for("BS 1339-2:2009 (CD-ROM)")).to eq("BS 1339-2:2009")
      expect(designator_for("BS 5261C:2005 (Pack of 100 laminated)")).to eq("BS 5261C:2005")
      expect(designator_for("BS EN 61000-3-3:2013+A2:2021 SET")).to eq("BS EN 61000-3-3:2013+A2:2021")
      expect(designator_for("BS EN 60512-11-8:1999 - SET")).to eq("BS EN 60512-11-8:1999")
      expect(designator_for("BS ISO/IEC 17799 GERMAN - SET")).to eq("BS ISO/IEC 17799")
      expect(designator_for("BS 8888:2017 CDROM")).to eq("BS 8888:2017")
      expect(designator_for("BS 7998-3:2002 Version 1")).to eq("BS 7998-3:2002 v1")
      expect(designator_for("PAS 9980:2022 - Hardcopy")).to eq("PAS 9980:2022")
      expect(designator_for("BS 25999-1:2006 (Spanish) (Paperback)")).to eq("BS 25999-1:2006 (Spanish)")
    end

    it "keeps a parenthesised language, a reaffirmation and a revision" do
      expect(designator_for("BS 499-2C:1999 (R12)")).to eq("BS 499-2C:1999 (R12)")
      expect(designator_for("BS 381C SET:1996 (R2002)")).to eq("BS 381C SET:1996 (R2002)")
      expect(designator_for("BS EN ISO 14001:2015 (Spanish)")).to eq("BS EN ISO 14001:2015 (Spanish)")
    end

    # relaton-bsi#22: the storefront now prefixes a shop publication's product
    # code with `SPC-` (`SPC-BS EN ISO 13485 Expert Commentary`). It is not
    # part of the designation and the BSI grammar cannot read it.
    it "strips the SPC- product code prefix off the designator" do
      hit = catalogue.first.merge(
        "handle" => "expert-commentary-for-bs-en-iso-13485-2016",
        "title" => "Expert Commentary for BS EN ISO 13485:2016",
      )
      hit["meta"] = { "global" => hit["meta"]["global"].merge(
        "primaryDesignator" => ["SPC-BS EN ISO 13485 Expert Commentary"],
      ) }
      serve_catalogue([hit])

      expect(records.map(&:printed_id)).to eq ["BS EN ISO 13485 Expert Commentary"]
    end

    it "raises UpstreamChanged when the CDN answers something that is not a result page" do
      stub_request(:post, endpoint).to_return(body: "<html>gateway timeout</html>")

      expect { adapter.enumerate(ctx) }
        .to raise_error(Relaton::Fetch::Errors::UpstreamChanged, /not an Algolia result page/)
    end
  end

  describe "the walk" do
    let(:page1) { JSON.parse(File.read(File.join(fixtures, "algolia-full-page.json"), encoding: "UTF-8")) }
    let(:page2) { JSON.parse(File.read(File.join(fixtures, "algolia-leaf-page.json"), encoding: "UTF-8")) }

    # Fixture id spans: page1 = 998 fillers at 4.0e12..4.0e12+997 plus the two
    # named hits at 6.91e12; page2's hit at 7.0e12. The hi-bound probe answers
    # empty above 10^13, so the walk covers (0, 10^13]: the parent range
    # answers full (page1), and its MEDIAN id splits the children — the left
    # leaf answers the low fillers only, the right leaf everything above.
    def median
      @median ||= page1["hits"].map { |hit| hit["id"] }.sort[page1["hits"].size / 2]
    end

    def stub_recorded_walk
      stub_request(:post, endpoint)
        .with(body: hash_including({ hitsPerPage: 1, numericFilters: ["id > 1000000000000"] }))
        .to_return(body: '{"hits":[{"id":4000000000000}]}')
      stub_request(:post, endpoint)
        .with(body: hash_including({ hitsPerPage: 1, numericFilters: ["id > 10000000000000"] }))
        .to_return(body: '{"hits":[]}')
      stub_request(:post, endpoint)
        .with(body: hash_including({ hitsPerPage: 1000, numericFilters: ["id > 0", "id <= 10000000000000"] }))
        .to_return(body: JSON.generate("hits" => page1["hits"]))
      stub_request(:post, endpoint)
        .with(body: hash_including({ hitsPerPage: 1000, numericFilters: ["id > 0", "id <= #{median}"] }))
        .to_return(body: JSON.generate("hits" => page1["hits"].select { |hit| hit["id"] <= median }))
      stub_request(:post, endpoint)
        .with(body: hash_including({ hitsPerPage: 1000,
                                     numericFilters: ["id > #{median}", "id <= 10000000000000"] }))
        .to_return(body: JSON.generate("hits" => page1["hits"].select { |hit| hit["id"] > median } + page2["hits"]))
    end

    it "splits a full page at its median until every leaf fits one page" do
      stub_recorded_walk
      records = Relaton::Fetch::Adapters::Bsi::Catalog.hits(ctx.http, logger: ctx.logger)

      expect(records.size).to eq(1001)
      expect(records.map { |hit| hit["objectID"] }.uniq.size).to eq(1001)
      expect(records.first(2).map { |hit| hit["handle"] })
        .to eq(["electrical-apparatus-for-the-detection-and-measurement-of-combustible-gases",
                "pas-24-2016-enhanced-security-performance-requirements"])
      expect(records.last["handle"]).to eq("bs-en-iso-9001-2015-quality-management-systems")
      expect(log_io.string).to include("walked 1001 records")
    end

    it "drops a range that is full at minimum width, loudly, instead of looping" do
      duplicates = Array.new(1000) do |i|
        { "objectID" => "dup-#{i}", "id" => 6911772983461, "handle" => "dup-#{i}", "title" => "t",
          "product_type" => "standard", "updated_at" => "2026-01-01T00:00:00.000Z",
          "meta" => { "global" => { "primaryDesignator" => ["BS 1:2020"] } } }
      end
      stub_request(:post, endpoint)
        .with(body: hash_including({ numericFilters: ["id > 6911772983460", "id <= 6911772983461"] }))
        .to_return(body: JSON.generate("hits" => duplicates))
      records = []

      Relaton::Fetch::Adapters::Bsi::Catalog.walk(records, Set.new, 6911772983460, 6911772983461, ctx.http, ctx.logger)

      expect(records.size).to eq(1000)
      expect(log_io.string).to include("full and unsplittable at median; 1000 records dropped")
    end
  end

  describe "#fetch" do
    let(:record) { records.find { |r| r.printed_id == "BS EN 50054:1999" } }

    it "maps the hit onto the flavor model with the repository's own mapping" do
      document = adapter.fetch(record, ctx)
      item = document.item

      expect(item).to be_a(Relaton::Bsi::ItemData)
      expect(item.docidentifier.first.content).to eq("BS EN 50054:1999")
      expect(item.docidentifier.first.type).to eq("BSI")
      expect(item.title.map(&:type)).to eq(%w[title-intro title-main main])
      expect(item.title.first.content)
        .to eq("Electrical apparatus for the detection and measurement of combustible gases")
      expect(item.date.first.type).to eq("published")
      expect(item.date.first.from.to_s).to eq("1999-06-15")
      expect(item.status.stage.content).to eq("Withdrawn")
      expect(item.contributor.first.role.first.type).to eq("publisher")
      expect(item.contributor.first.organization.name.first.content).to eq("British Standards Institution")
      expect(item.copyright.first.from).to eq("1999")
      expect(item.ext.ics.first.code).to eq("13.220.50")
      expect(item.ext.ics.first.text).to eq("Fire-resistance of building materials and elements")
      expect(item.ext.doctype.content).to eq("standard")
      expect(item.ext.flavor).to eq("bsi")
      expect(item.ext.structuredidentifier.first.project_number.content).to eq("BS EN 50054")
      expect(item.ext.structuredidentifier.first.project_number.origyr).to eq("1999")
      expect(item.source.first.content).to eq("#{described_class::SHOP}/products/electrical-apparatus-for-the-detection-and-measurement-of-combustible-gases")
      expect(item.id).to eq("BSEN500541999")
      expect(document.provenance).to include("record_id" => "BS EN 50054:1999",
                                             "file_name" => "electrical-apparatus-for-the-detection-and-measurement-of-combustible-gases")
    end

    it "rides the doctype's special cases on the designator" do
      pas = records.find { |r| r.printed_id == "PAS 24:2016" }
      flex = records.find { |r| r.printed_id == "BSI Flex 8670:2019" }

      expect(adapter.fetch(pas, ctx).item.ext.doctype.content).to eq("publicly-available-specification")
      expect(adapter.fetch(flex, ctx).item.ext.doctype.content).to eq("flex-standard")
    end

    it "builds the published corpus's own content for a co-published row" do
      # The repository's published record for the same catalogue row (its
      # designator parses into an ISO identifier, which index-v2 skips).
      published = Relaton::Bsi::Item.from_yaml(
        File.read(File.join(fixtures, "records/general-principles-on-the-design-of-structures-for-durability.yaml"),
                  encoding: "UTF-8"),
      )
      hit = catalogue.first.dup
      hit["handle"] = "general-principles-on-the-design-of-structures-for-durability"
      hit["title"] = "General principles on the design of structures for durability"
      hit["meta"] = { "global" => { "primaryDesignator" => ["ISO 13823:2008"], "publishedDate" => "2008-06-14",
                                    "publisher" => "ISO", "status" => "Under Review" } }
      record = Relaton::Fetch::Record.new(id: "ISO 13823:2008", url: "#{described_class::SHOP}/products/#{hit['handle']}",
                                          raw: { "hit" => hit, "designator" => "ISO 13823:2008" })
      crawled = adapter.fetch(record, ctx).item

      expect(crawled.docidentifier.map { |d| [d.content, d.type] }).to eq(published.docidentifier.map { |d| [d.content, d.type] })
      expect(crawled.title.map { |t| [t.type, t.content] }).to eq(published.title.map { |t| [t.type, t.content] })
      expect(crawled.date.map { |d| [d.type, d.from.to_s] }).to eq(published.date.map { |d| [d.type, d.from.to_s] })
      expect(crawled.contributor.first.organization.name.first.content).to eq("ISO")
      expect(crawled.status.stage.content).to eq("Under Review")
      expect(crawled.ext.structuredidentifier.first.project_number.content).to eq("ISO 13823")
      expect(crawled.source.first.content).to eq(published.source.first.content)
    end

    it "keeps a standard row whose designator the grammar cannot read" do
      odd = records.find { |r| r.printed_id == unparseable_id }

      expect(adapter.fetch(odd, ctx).item.docidentifier.first.content).to eq("SAE AS 5652A:2025")
      expect(log_io.string).to include("keeping sae-as-5652a-2025: unparseable designator")
    end

    it "skips a non-standard row whose designator the grammar cannot read, and a row with none" do
      kit = catalogue.first.dup
      kit["handle"] = "bsi-marketing-kit"
      kit["title"] = "BSI marketing kit"
      kit["product_type"] = "marketing-kit"
      kit["meta"] = { "global" => { "primaryDesignator" => ["BSI marketing kit"] } }
      bare = catalogue.first.dup
      bare["handle"] = "a-handbook"
      bare["title"] = "A handbook"
      bare["meta"] = { "global" => {} }

      expect(adapter.fetch(Relaton::Fetch::Record.new(id: "BSI marketing kit", raw: { "hit" => kit, "designator" => "BSI marketing kit" }), ctx)).to be_nil
      expect(adapter.fetch(Relaton::Fetch::Record.new(id: "a-handbook", raw: { "hit" => bare, "designator" => nil }), ctx)).to be_nil
      expect(log_io.string).to include("skipping bsi-marketing-kit: unparseable designator", "product_type \"marketing-kit\"")
      expect(log_io.string).to include("skipping a-handbook: no designator")
    end

    it "does not map a hit whose stored record already covers its updated_at" do
      first = records.first
      ctx.store.write(first.raw["hit"]["handle"], adapter.fetch(first, ctx).item.to_yaml)
      hit = first.raw["hit"].dup
      hit["title"] = "A title changed upstream but not its updated_at"
      changed = Relaton::Fetch::Record.new(id: first.printed_id, url: first.url, raw: { "hit" => hit, "designator" => first.printed_id })

      expect(adapter.fetch(changed, ctx).item.title.first.content)
        .to eq("Electrical apparatus for the detection and measurement of combustible gases")
    end

    it "maps it again when --force is given, or when the hit is newer than the record" do
      first = records.first
      ctx.store.write(first.raw["hit"]["handle"], adapter.fetch(first, ctx).item.to_yaml)
      hit = first.raw["hit"].dup
      hit["title"] = "Electrical apparatus - Changed requirements"
      hit["updated_at"] = "2030-01-01T00:00:00.000Z"
      changed = Relaton::Fetch::Record.new(id: first.printed_id, url: first.url,
                                           updated_at: hit["updated_at"], raw: { "hit" => hit, "designator" => first.printed_id })

      expect(adapter.fetch(changed, ctx).item.title.first.content).to eq("Electrical apparatus")
    end

    it "raises UpstreamChanged when the row cannot be mapped" do
      gone = records.find { |r| r.printed_id == failing_id }

      expect { adapter.fetch(gone, ctx) }
        .to raise_error(Relaton::Fetch::Errors::UpstreamChanged, /could not be mapped/)
    end
  end

  describe "#parse_pubid" do
    it "answers a BSI identifier for the catalogue's own designators" do
      expect(adapter.parse_pubid("BS EN 50054:1999")).to be_a(::Pubid::Bsi::Identifier)
      expect(adapter.parse_pubid("BS ISO 9001:2015")).to be_a(::Pubid::Bsi::Identifier)
    end

    it "refuses a designator that parses into another flavor's identifier" do
      expect { adapter.parse_pubid("ISO 13823:2008") }
        .to raise_error(Relaton::Fetch::Errors::Error, /not a BSI one/)
    end

    it "routes a foreign publisher's designation by its prefix, before parsing" do
      expect { adapter.parse_pubid("ASTM D4175 - 23a") }
        .to raise_error(Relaton::Fetch::Errors::Error, /foreign publisher's designation/)
      expect { adapter.parse_pubid("SAE J3117/2_202209:2022") }
        .to raise_error(Relaton::Fetch::Errors::Error, /foreign publisher's designation/)
      expect { adapter.parse_pubid("ISO/IEC 27001:2013") }
        .to raise_error(Relaton::Fetch::Errors::Error, /foreign publisher's designation/)
    end

    it "refuses a designation that parses into another flavor's identifier" do
      expect { adapter.parse_pubid("CWA 15455:2005") }
        .to raise_error(Relaton::Fetch::Errors::Error, /parses as a Pubid::CenCenelec/)
    end
  end

  describe "the indexes" do
    it "keep a co-published row in index-v1 and leave it out of index-v2" do
      co_published = catalogue.first.dup
      co_published["handle"] = "general-principles-on-the-design-of-structures-for-durability"
      co_published["id"] = 7100000000001
      co_published["title"] = "General principles on the design of structures for durability"
      co_published["meta"] = { "global" => { "primaryDesignator" => ["ISO 13823:2008"], "publishedDate" => "2008-06-14",
                                            "publisher" => "ISO", "status" => "Under Review" } }
      serve_catalogue(catalogue + [co_published])
      run_crawl

      expect(index_rows.map { |row| row[:id].to_s }).not_to include("ISO 13823:2008")
      expect(index_rows("index-v1").map { |row| row[:id] }).to include("ISO 13823:2008", unparseable_id)
      expect(data_files.size).to eq(written_ids.size + 1)
      expect(report["lists"]["unindexed"].map { |row| row["id"] })
        .to contain_exactly(unparseable_id, "ISO 13823:2008")
      expect(log_io.string).to include("foreign publisher's designation")
    end
  end
end

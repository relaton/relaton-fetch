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
  # A standard row whose designator the BSI grammar cannot read: a foreign
  # designation BSI resells. Kept and reported by `fetch`; in `index-v2` it is
  # keyed by the foreign publisher's own pubid (see "the indexes").
  let(:resold_id) { "SAE AS 5652A:2025" }
  # Every designator in the fixture catalogue indexes: BSI's own under its BSI
  # pubid, the resold SAE row under the SAE one.
  let(:unparseable_id) { nil }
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
      expect(adapter_class.pubid_class).to eq(::Pubid::Identifier)
      expect(adapter_class.settings[:default_prefix]).to eq("BSI")
    end

    it "indexes under the base class, because its rows mix flavors" do
      expect(adapter_class.settings[:pubid_flavor]).to eq(:Bsi)
      expect(adapter_class::FOREIGN_FLAVORS.first(2)).to eq(%i[Astm Sae])
      # The CSA-led dual designations route through the CSA flavour, which
      # delegates its ASME-led canonical (relaton-data-bsi#2).
      expect(adapter_class::FOREIGN_FLAVORS).to include(:Csa)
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
      expect(designator_for("BS EN 13306:2017 (PDF)")).to eq("BS EN 13306:2017")
      expect(designator_for("BS ISO 9001:2015 (PDF Format)")).to eq("BS ISO 9001:2015")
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
      odd = records.find { |r| r.printed_id == resold_id }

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

  # relaton-fetch#59: a catalogue row prints a spelling the grammar
  # normalises on parse (`PD CLC IEC/TR 61508-0:2019` renders
  # `PD CLC IEC TR 61508-0:2019`, `BIP 2044:2020` renders `BS 2044:2020`,
  # `ASIS/BSI BCM.01:2010` renders `BS BCM.01:2010`). The document's
  # docidentifier carries the rendered form, so the catalogue id and the
  # docid are two spellings of one identifier: validation compares the
  # canonical designation, not the raw strings.
  describe "#validate across record-id spelling variants" do
    def document_for(printed)
      hit = catalogue.first.dup
      hit["handle"] = "spelling-variant-#{printed.gsub(/[^a-z0-9]+/i, '-').downcase}"
      hit["title"] = "Spelling variant"
      hit["meta"] = { "global" => { "primaryDesignator" => [printed],
                                     "publishedDate" => "2019-01-01" } }
      record = Relaton::Fetch::Record.new(
        id: printed,
        url: "#{described_class::SHOP}/products/#{hit['handle']}",
        raw: { "hit" => hit, "designator" => printed },
      )
      document = adapter.fetch(record, ctx)
      document.file_name ||= adapter.file_name_for(document)
      document
    end

    [
      ["PD CLC IEC/TR 61508-0:2019", "PD CLC IEC TR 61508-0:2019"],
      ["BIP 2044:2020", "BS 2044:2020"],
      ["ASIS/BSI BCM.01:2010", "BS BCM.01:2010"],
    ].each do |printed, rendered|
      it "accepts #{printed.inspect}, whose docidentifier renders #{rendered.inspect}" do
        document = document_for(printed)

        expect(document.item.docidentifier.first.content).to eq(rendered)
        expect(document.provenance["record_id"]).to eq(printed)
        expect(adapter.validate(document, ctx)).to be(true)
      end
    end

    it "still rejects a document that is a different standard" do
      document = document_for("BIP 2044:2020")
      wrong = document.dup
      wrong.provenance = { "record_id" => "BIP 2045:2020" }

      expect { adapter.validate(wrong, ctx) }
        .to raise_error(Relaton::Fetch::Errors::ValidationError) do |error|
               expect(error.field).to be(:docidentifier)
             end
    end
  end

  # relaton-fetch#62: a stored record written by an earlier crawl or grammar
  # can carry a docid that no longer names the row's current designator
  # (`EP 210` stored as `BS 210`, `BS EN 61526:2007` stored as `BS EN IEC
  # 61526:2007`). It must be mapped again rather than handed on as fresh and
  # rejected on every crawl.
  describe "freshness across a stale stored docidentifier" do
    def stale_record_for(printed, stored_docid:)
      hit = catalogue.first.dup
      hit["handle"] = "stale-#{printed.gsub(/[^a-z0-9]+/i, '-').downcase}"
      hit["title"] = "Stale stored record"
      hit["updated_at"] = "2020-01-01T00:00:00.000Z"
      hit["meta"] = { "global" => { "primaryDesignator" => [printed],
                                     "publishedDate" => "2019-01-01" } }
      stored = {
        "id" => "STALE",
        "fetched" => "2026-12-16",
        "type" => "standard",
        "docidentifier" => [{ "content" => stored_docid, "type" => "BSI", "primary" => true }],
      }
      ctx.store.write(hit["handle"], stored.to_yaml)
      Relaton::Fetch::Record.new(
        id: printed,
        url: "#{described_class::SHOP}/products/#{hit['handle']}",
        updated_at: hit["updated_at"],
        raw: { "hit" => hit, "designator" => printed },
      )
    end

    [
      ["EP 210", "BS 210", "EP 210"],
      ["BS EN 61526:2007", "BS EN IEC 61526:2007", "BS EN 61526:2007"],
      ["BIP 0009:2020", "BS 0009:2020 (Pdf)", "BS 0009:2020"],
    ].each do |printed, stored_docid, remapped|
      it "re-maps #{printed.inspect}, stored as #{stored_docid.inspect}" do
        record = stale_record_for(printed, stored_docid: stored_docid)
        document = adapter.fetch(record, ctx)

        expect(document.item.docidentifier.first.content).to eq(remapped)
        expect(adapter.validate(document, ctx)).to be(true)
      end
    end
  end

  describe "#parse_pubid" do
    it "answers a BSI identifier for the catalogue's own designators" do
      expect(adapter.parse_pubid("BS EN 50054:1999")).to be_a(::Pubid::Bsi::Identifier)
      expect(adapter.parse_pubid("BS ISO 9001:2015")).to be_a(::Pubid::Bsi::Identifier)
      expect(adapter.parse_pubid("BSI Flex 8670:2019")).to be_a(::Pubid::Bsi::Identifier)
    end

    # BSI resells other publishers' standards under the publisher's own
    # designation (relaton-data-bsi#4). The record stays BSI's; the index key
    # is the foreign publisher's identifier.
    it "routes a resold designation to its publisher's grammar" do
      astm = adapter.parse_pubid("ASTM A0001-00R05")

      expect(astm).to be_a(::Pubid::Astm::Identifiers::Standard)
      expect(astm.to_s).to eq("ASTM A0001-00(R05)")
      expect(adapter.parse_pubid("SAE J3117/2_202209:2022")).to be_a(::Pubid::Sae::Identifier)
      expect(adapter.parse_pubid("ASME B5.50-2015")).to be_a(::Pubid::Asme::Identifiers::Standard)
      expect(adapter.parse_pubid("API PUBL 4613:1994")).to be_a(::Pubid::Api::Identifiers::Publication)
      expect(adapter.parse_pubid("AAMI TIR30:2011 (2016)")).to be_a(::Pubid::Aami::Identifiers::Standard)
      expect(adapter.parse_pubid("UL 508A")).to be_a(::Pubid::Ul::Identifiers::Standard)
      expect(adapter.parse_pubid("ISO 17097:2024")).to be_a(::Pubid::Iso::Identifiers::InternationalStandard)
      expect(adapter.parse_pubid("IEC 62629-1-2:2021")).to be_a(::Pubid::Iec::Identifiers::InternationalStandard)
      expect(adapter.parse_pubid("EN 13306:2016")).to be_a(::Pubid::CenCenelec::Identifiers::EuropeanNorm)
      expect(adapter.parse_pubid("ANSI X9.62-2005")).to be_a(::Pubid::Ansi::Identifiers::Standard)
    end

    # The BSI grammar reads a co-published row into another flavor's identifier
    # (`Pubid::Bsi::Identifier.parse("ISO 13823:2008")` answers an ISO one):
    # the row used to be refused for that, and is keyed by the foreign parse.
    it "routes a designation the BSI grammar reads as another flavor's identifier" do
      expect(adapter.parse_pubid("ISO 13823:2008")).to be_a(::Pubid::Iso::Identifiers::InternationalStandard)
      expect(adapter.parse_pubid("CWA 15455:2005")).to be_a(::Pubid::CenCenelec::Identifiers::CenWorkshopAgreement)
    end

    it "keeps the declared order where two grammars claim one designation" do
      expect(adapter.parse_pubid("ISO/IEC 27001:2013")).to be_a(::Pubid::Iso::Identifiers::InternationalStandard)
    end

    it "raises for a designation no grammar reads" do
      expect { adapter.parse_pubid("BSI Shade gauge") }
        .to raise_error(Relaton::Fetch::Errors::Error, /no reseller grammar reads it/)
      expect { adapter.parse_pubid("BSI Unknown Product") }
        .to raise_error(Relaton::Fetch::Errors::Error, /no reseller grammar reads it/)
    end

    it "recognises the curated catalogue products as index exceptions" do
      expect(adapter.index_exception?("Cyber Essentials")).to be(true)
      expect(adapter.index_exception?("ASME Complete Set:2019")).to be(true)
      expect(adapter.index_exception?("BS 5950-1:2000")).to be(false)
    end
  end

  describe "the indexes" do
    # A standard row BSI resells under the publisher's own designation, and one
    # whose designator no grammar reads.
    let(:resold) do
      catalogue.first.dup.merge(
        "handle" => "standard-specification-for-pipe-thread-identifiers",
        "id" => 7100000000002,
        "title" => "Standard Specification for Pipe, Thread Identifiers",
        "meta" => { "global" => { "primaryDesignator" => ["ASTM A0001-00R05"], "publishedDate" => "2005-01-14",
                                  "publisher" => "ASTM", "status" => "Current" } },
      )
    end
    let(:unreadable) do
      catalogue.first.dup.merge(
        "handle" => "specification-for-brass-tubes",
        "id" => 7100000000003,
        "title" => "Specification for brass tubes",
        "meta" => { "global" => { "primaryDesignator" => ["BSI Unknown Product"], "publishedDate" => "1947-04-01",
                                  "status" => "Withdrawn" } },
      )
    end
    let(:curated_product) do
      catalogue.first.dup.merge(
        "handle" => "cyber-essentials",
        "id" => 7100000000004,
        "title" => "Cyber Essentials",
        "meta" => { "global" => { "primaryDesignator" => ["Cyber Essentials"], "publishedDate" => "2022-03-03",
                                  "status" => "Current" } },
      )
    end
    let(:co_published) do
      catalogue.first.dup.merge(
        "handle" => "general-principles-on-the-design-of-structures-for-durability",
        "id" => 7100000000001,
        "title" => "General principles on the design of structures for durability",
        "meta" => { "global" => { "primaryDesignator" => ["ISO 13823:2008"], "publishedDate" => "2008-06-14",
                                  "publisher" => "ISO", "status" => "Under Review" } },
      )
    end

    def row_id(printed)
      index_rows.find { |row| row[:file].include?(printed) }&.dig(:id)
    end

    before { serve_catalogue(catalogue + [resold, unreadable, curated_product, co_published]) }

    it "key a resold designation by its own publisher's pubid, and keep the BSI spelling in index-v1" do
      run_crawl

      id = row_id("standard-specification-for-pipe-thread-identifiers")
      expect(id["_type"]).to eq("pubid:astm:standard")
      expect(id).to include("number" => "0001", "letter" => "A", "year" => "2000", "reapproval" => "R05")
      # The record's own docidentifier is untouched: the record stays BSI's.
      stored = Relaton::Bsi::Item.from_yaml(File.read(data_files.find { |f| f.include?("standard-specification-for-pipe") }))
      expect(stored.docidentifier.first.content).to eq("ASTM A0001-00R05")
      expect(stored.docidentifier.first.type).to eq("BSI")
      # The printed BSI spelling is what index-v1 keeps.
      expect(index_rows("index-v1").map { |row| row[:id] }).to include("ASTM A0001-00R05")
    end

    it "key a co-published row by the flavor its designation parses into" do
      run_crawl

      expect(row_id("general-principles-on-the-design-of-structures-for-durability")["_type"])
        .to eq("pubid:iso:international-standard")
      expect(index_rows("index-v1").map { |row| row[:id] }).to include("ISO 13823:2008")
    end

    it "key a true BSI designation by its Pubid::Bsi identifier" do
      run_crawl

      expect(row_id("electrical-apparatus-for-the-detection-and-measurement-of-combustible-gases")["_type"])
        .to start_with("pubid:bsi:")
      expect(index_rows("index-v1").map { |row| row[:id] }).to include("BS EN 50054:1999")
    end

    it "leave a designation no grammar reads unindexed, with the reason counted" do
      run_crawl

      expect(index_rows.map { |row| row[:file] }).not_to include(a_string_including("specification-for-brass-tubes"))
      unindexed = report["lists"]["unindexed"]
      expect(unindexed.map { |row| row["id"] }).to include("BSI Unknown Product")
      expect(unindexed.find { |row| row["id"] == "BSI Unknown Product" }["error"])
        .to include("no reseller grammar reads it")
      expect(report["counts"]["records_unindexed"]).to eq(unindexed.size)
      expect(log_io.string).to include("no reseller grammar reads it")
    end

    it "leave a curated catalogue product out without listing it unindexed" do
      run_crawl

      expect(index_rows.map { |row| row[:file] }).not_to include(a_string_including("cyber-essentials"))
      expect(report["lists"]["unindexed"].map { |row| row["id"] }).not_to include("Cyber Essentials")
      # index-v1 still carries the record under its printed designation.
      expect(index_rows("index-v1").map { |row| row[:id] }).to include("Cyber Essentials")
    end
  end
end

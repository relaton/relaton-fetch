# frozen_string_literal: true

require "digest"
require "fileutils"
require "json"
require "relaton/cen"
require "relaton/core/http_agent"

RSpec.describe Relaton::Fetch::Adapters::Cen do
  # The portal is served from fixtures: its landing page, its search form, and
  # one result page per search scope — the committee, deliverable-type and
  # reference-prefix facets the enumeration partitions on, two of which say
  # they truncated, which is what drives the split. Each detail page is the
  # same template filled in with a document's own values; one answers a page
  # with no Title row, which is the corpus's "the page shape changed" case.
  let(:adapter_class) { described_class }
  let(:adapter) { adapter_class.new }
  let(:ctx) { build_context(adapter, crawl_options) }

  let(:fixtures) { File.expand_path("../fixtures/cen", __dir__) }

  let(:landing_page) { File.read(File.join(fixtures, "landing.html"), encoding: "UTF-8") }
  let(:portal_page) { File.read(File.join(fixtures, "portal-page.html"), encoding: "UTF-8") }
  let(:detail_template) { File.read(File.join(fixtures, "detail-page.html"), encoding: "UTF-8") }

  PORTAL = "https://standards.cencenelec.eu"
  SEARCH_PAGE = "#{PORTAL}/ords/f?p=CEN:105"
  ACCEPT_URL = "#{PORTAL}/ords/wwv_flow.accept?p_context=205:105:2703590886759"
  RESULT_URL = %r{\A#{Regexp.escape(PORTAL)}/ords/f\?cs=[0-9A-F]+&p=205:105::::::\z}.freeze
  COOKIE = "PORTAL_ID=2703590886759; Path=/ords; HttpOnly"

  # A document as the portal lists it (the committee column of its result
  # row) and as its detail page states it: the committee heading, the title,
  # the status, the date of availability, the ICS list and the relations.
  Document = Struct.new(:code, :project, :committee_code, :committee_title, :committee,
                        :intro, :title, :abstract, :status, :dav, :ics, :relations,
                        keyword_init: true) do
    # A document with the abstract the fixture pages carry.
    def self.build(code, title:, project:, committee_code:, committee_title:, status: "Published",
                   dav:, ics: [], relations: {}, intro: "")
      new(
        code: code, project: project, committee_code: committee_code,
        committee_title: committee_title, committee: committee_code, intro: intro,
        title: title, abstract: "Scope of #{code}: #{title.downcase}.", status: status,
        dav: dav, ics: ics, relations: relations,
      )
    end

    # The implementation dates the portal states for a document: the whole
    # ladder for a published one, the two first rungs (stated as "-") for a
    # draft that has not reached them.
    def dates
      return { "date of Ratification (DOR) (1)" => "-", "date of Availability (DAV) (2)" => "-" } if dav == "-"

      year = dav[0, 4].to_i
      { "date of Ratification (DOR) (1)" => Date.new(year, 7, 16).to_s,
        "date of Availability (DAV) (2)" => dav,
        "date of Announcement (DOA) (3)" => Date.new(year + 1, 2, 28).to_s,
        "date of Publication (DOP) (4)" => Date.new(year + 1, 5, 31).to_s,
        "date of Withdrawal (DOW) (5)" => Date.new(year + 1, 5, 31).to_s }
    end
  end


  MAINTENANCE = { committee_code: "CEN/TC 319", committee_title: "Maintenance" }.freeze

  DOCUMENTS = [
    Document.build("EN 13306:2017", project: "59457", **MAINTENANCE, intro: "Maintenance",
             title: "Maintenance terminology", dav: "2017-11-29",
             ics: ["01.040.03 - Services. Company organization, management and quality. " \
                   "Administration. Transport. Sociology (Vocabularies)",
                   "03.080.10 - Maintenance services. Facilities management"],
             relations: { "Supersedes" => "EN 13306:2010", "Superseded by" => "prEN 13306 rev" }),
    Document.build("EN 10025-4:2019+A1:2022", project: "62079", committee_code: "CEN/TC 459",
             committee_title: "Structural steels", intro: "Structural steels",
             title: "Technical delivery conditions for thermo-mechanically rolled fine grain " \
                    "structural steels", dav: "2022-09-28",
             ics: ["77.140.10 - Heat-treatable steels"],
             relations: { "Supersedes" => "EN 10025-4:2019" }),
    Document.build("EN 1090-1:2009", project: "48226", committee_code: "CEN/TC 135",
             committee_title: "Executing of steel and aluminium structures",
             title: "Execution of steel structures and aluminium structures - Part 1: Evaluation " \
                    "of conformity of structural components", dav: "2009-06-01",
             ics: ["77.150.10 - Iron and steel structures"]),
    Document.build("EN 1993-1-1:2005", project: "41940", committee_code: "CEN/TC 250",
             committee_title: "Structural Eurocodes",
             title: "Eurocode 3: Design of steel structures - Part 1-1: General rules and rules " \
                    "for buildings", dav: "2005-05-18", status: "Superseded",
             ics: ["91.010.01 - Construction industry in general"],
             relations: { "Superseded by" => "EN 1993-1-1:2022" }),
    Document.build("EN ISO 9001:2015", project: "72552", committee_code: "CEN/CLC/JTC 1",
             committee_title: "Quality management",
             title: "Quality management systems - Requirements", dav: "2015-11-06",
             ics: ["03.120.10 - Quality management and quality assurance"],
             relations: { "Supersedes" => "EN ISO 9001:2008" }),
    Document.build("EN ISO 14001:2015", project: "72870", committee_code: "CEN/CLC/JTC 1",
             committee_title: "Environmental management",
             title: "Environmental management systems - Requirements with guidance for use",
             dav: "2015-11-30", ics: ["13.020.10 - Environmental management"],
             relations: { "Supersedes" => "EN ISO 14001:2004" }),
    Document.build("EN 13306:2001", project: "15327", **MAINTENANCE,
             title: "Maintenance terminology", dav: "2001-08-16", status: "Withdrawn",
             ics: ["01.040.03 - Services. Company organization, management and quality. " \
                   "Administration. Transport. Sociology (Vocabularies)"],
             relations: { "Superseded by" => "EN 13306:2010" }),
    Document.build("prEN 13306 rev", project: "82478", **MAINTENANCE, intro: "Maintenance",
             title: "Maintenance terminology", status: "Preliminary", dav: "-",
             relations: { "Supersedes" => "EN 13306:2017" }),
    Document.build("CEN ISO/TS 21003-7:2019", project: "70784", committee_code: "CEN/TC 348",
             committee_title: "Building services",
             title: "Building services - Management and maintenance - Part 7: Maintenance " \
                    "of building services installations", dav: "2019-06-19",
             ics: ["91.140.01 - Installations in buildings in general"]),
    Document.build("HD 21.11 S1:1995/A1:2001", project: "22871", committee_code: "CLC/TC 20",
             committee_title: "Electric cables", title: "Cables of rated voltages up to and " \
                                                              "including 450/750 V - Part 11: Flexible cables",
             dav: "2001-09-14", status: "Withdrawn", ics: ["29.060.20 - Cables"]),
    Document.build("CLC/TR 50620:2015", project: "66609", committee_code: "CLC/TC 111",
             committee_title: "Environment", title: "Development of horizontal standardization " \
                                                       "for environmental aspects of electrotechnical products",
             dav: "2015-09-01"),
    Document.build("EN 71-3:2019+A1:2021", project: "68100", committee_code: "CEN/TC 52",
             committee_title: "Safety of toys",
             title: "Safety of toys - Part 3: Migration of certain elements",
             dav: "2021-06-09", ics: ["97.200.50 - Toys"],
             relations: { "Supersedes" => "EN 71-3:2019" }),
  ].freeze

  # The document whose detail page lost the shape the scraper reads.
  GONE = Document.build("EN 13306:2010", project: "30889", **MAINTENANCE, intro: "Maintenance",
                  title: "Maintenance terminology", status: "Withdrawn", dav: "2010-06-16").freeze

  # The result of one search scope — `[rows, truncated]` — keyed by the facets
  # the enumeration submits: `[committee, deliverable type, reference]`, nil
  # for a facet the search did not restrict.
  SCOPES = {
    # The committee whose whole result truncates: split on the deliverable
    # type; the EN part still truncates, so it is split on the reference
    # prefix, and only its "EN 1%" part lists anything.
    ["1257357", nil, "%"] => [%w[EN\ 13306:2017 EN\ 10025-4:2019+A1:2022
                                EN\ 1090-1:2009 EN\ 1993-1-1:2005], true],
    ["1257357", "EN", "%"] => [%w[EN\ 13306:2017 EN\ 10025-4:2019+A1:2022
                                 EN\ 1090-1:2009 EN\ 1993-1-1:2005], true],
    ["1257357", "EN", "EN 1%"] => [%w[EN\ 13306:2017 EN\ 10025-4:2019+A1:2022
                                      EN\ 1090-1:2009 EN\ 1993-1-1:2005], false],
    # The committee that lists the maintenance family: a record the first
    # committee's partition already yielded, and the one whose page is gone.
    ["3654152", nil, "%"] => [%w[EN\ 13306:2001 EN\ 13306:2010 prEN\ 13306\ rev
                                 EN\ 10025-4:2019+A1:2022 CEN\ ISO/TS\ 21003-7:2019
                                 HD\ 21.11\ S1:1995/A1:2001 CLC/TR\ 50620:2015
                                 EN\ 71-3:2019+A1:2021], false],
    ["3078518", nil, "%"] => [%w[EN\ ISO\ 9001:2015 EN\ ISO\ 14001:2015], false],
  }.freeze

  def session_token(key)
    Digest::SHA1.hexdigest(key.inspect)[0, 32].upcase
  end

  def cs(code)
    Digest::SHA1.hexdigest(code)[0, 32].upcase
  end

  def work_item(project)
    "00319#{project.to_s[-2..]}"
  end

  def detail_url(code, project)
    "#{PORTAL}/ords/f?p=CEN:110:::::FSP_PROJECT,FSP_ORG_ID:#{project},6300&cs=#{cs(code)}"
  end

  def document_for(code)
    DOCUMENTS.find { |document| document.code == code } || GONE
  end

  def full_title(document)
    [document.intro, document.title].reject(&:empty?).join(" - ")
  end

  # One result line as the portal renders it.
  def result_row(code)
    document = document_for(code)

    <<~HTML
      <tr>
        <td>#{document.committee}</td>
        <td>
          <strong>
            <a href="f?p=CEN:110:::::FSP_PROJECT,FSP_ORG_ID:#{document.project},6300&cs=#{cs(code)}">#{code}</a>
          </strong> (WI=#{work_item(document.project)})<br/>#{full_title(document)}</td>
        <td>#{document.status}</td>
        <td>
          <a href="f?p=CEN:35:::::FSP_SURR_WI,FSP_ORG_ID:#{document.project},6300&cs=#{cs(code)}">
            <img src="/img/shopping-cart.png"/>
          </a>
        </td>
      </tr>
    HTML
  end

  # The result page for one search scope: the search form again (the next
  # search is posted from it), the result table, the count the page shows, and
  # the portal's own words when it truncated.
  def result_page(key)
    rows, truncated = SCOPES[key] || [[], false]
    table = +%(<table class="dashlist" width="100%" cellspacing="0" cellpadding="0" border="0">\n)
    table << %(  <thead>\n    <tr><th style="width:20%;"><div class="title">Committee</div></th>\n)
    table << %(        <th style="width:50%;"><div class="title">Reference, Title</div></th>\n)
    table << %(        <th style="width:20%;"><div class="title">Status</div></th>\n)
    table << %(        <th class="last" style="width:10%;"><div class="title">Sales Points</div></th></tr>\n  </thead>\n)
    table << "  <tbody>\n"
    rows.each { |code| table << result_row(code) }
    table << "  </tbody>\n</table>\n"
    table << %(<input style="width: 80px !important" name="" readonly type="text" )
    table << %(class="list-num" value="#{truncated ? 1000 : rows.size}" />\n)
    table << "<p>Your search returned more than 1000 rows. Only the first 1000 " \
             "are displayed.</p>\n" if truncated
    portal_page.sub("<!--RESULTS-->", table)
  end

  def date_row(label, at)
    <<~HTML
      <tr>
        <th class="detail" align="left" width="60%">#{label}</th>
        <td>#{at}</td>
      </tr>
    HTML
  end

  def relation_row(type, code)
    document = document_for(code)

    <<~HTML
      <tr>
        <th class="detail" align="left" width="45%">#{type}</th>
        <td>
          <a href="f?p=CEN:110:::::FSP_PROJECT:#{document.project}&cs=#{cs(code)}">#{code}</a>
        </td>
      </tr>
    HTML
  end

  # A detail page filled in with one document's own values.
  def detail_page(document)
    detail_template
      .gsub("{{COMMITTEE_CODE}}", document.committee_code)
      .gsub("{{COMMITTEE_TITLE}}", document.committee_title)
      .gsub("{{REFERENCE}}", document.code)
      .gsub("{{TITLE}}", full_title(document))
      .gsub("{{WORK_ITEM}}", work_item(document.project))
      .gsub("{{ABSTRACT}}", document.abstract)
      .gsub("{{STATUS}}", document.status)
      .gsub("{{DAV}}", document.dav)
      .gsub("{{ICS}}", document.ics.map { |ics| "#{ics}<br/>" }.join)
      .gsub("{{DATES}}", document.dates.map { |label, at| date_row(label, at) }.join)
      .gsub("{{RELATIONS}}", document.relations.map { |type, code| relation_row(type, code) }.join)
  end

  # The scope behind a search POST: the control ids it restricted.
  def scope_of(body)
    fields = URI.decode_www_form(body.to_s)
    value_of = lambda do |id|
      index = fields.index { |(name, key)| name == "f10" && key == id }
      index && fields[index + 1][1]
    end
    head = value_of.call("HEAD_LIST")
    [value_of.call("TC_CODE_LIST"), head && !head.empty? ? head : nil, value_of.call("STAND_REF")]
  end

  # The bodies of the searches the crawl posted.
  let(:posted) { [] }
  # The session token each search's result page answers to, by scope.
  let(:sessions) { {} }

  def serve_portal(&page_for)
    stub_request(:post, ACCEPT_URL).to_return do |request|
      posted << request.body.to_s
      key = scope_of(request.body)
      sessions[session_token(key)] = key
      { status: 302, headers: { "Location" => "#{PORTAL}/ords/f?cs=#{session_token(key)}&p=205:105::::::" } }
    end
    stub_request(:get, RESULT_URL).to_return do |request|
      key = sessions[request.uri.to_s[%r{cs=([0-9A-F]+)&}, 1]]
      { body: page_for.call(key), headers: { "Set-Cookie" => COOKIE } }
    end
  end

  before do
    stub_request(:get, "#{PORTAL}/").to_return(body: landing_page)
    stub_request(:get, SEARCH_PAGE).to_return(body: portal_page, headers: { "Set-Cookie" => COOKIE })
    serve_portal { |key| result_page(key) }

    (DOCUMENTS + [GONE]).each do |document|
      stub_request(:get, detail_url(document.code, document.project)).to_return(
        body: detail_page(document), headers: { "Content-Type" => "text/html" },
      )
    end
    # The page that lost its shape: no Title row, no committee heading.
    stub_request(:get, detail_url(GONE.code, GONE.project)).to_return(
      body: "<html><body><p>Your session has expired. Please navigate to the search " \
            "page.</p></body></html>",
      headers: { "Content-Type" => "text/html" },
    )
  end

  let(:records) { adapter.enumerate(ctx) }
  let(:fetchable_records) { records.reject { |record| record.printed_id == failing_id } }

  # The enumeration order: the truncating committee's "EN 1%" partition first,
  # then the other committees in the select's order.
  let(:enumerated_ids) do
    [
      "EN 13306:2017", "EN 10025-4:2019+A1:2022", "EN 1090-1:2009", "EN 1993-1-1:2005",
      "EN ISO 9001:2015", "EN ISO 14001:2015",
      "EN 13306:2001", "EN 13306:2010", "prEN 13306 rev", "CEN ISO/TS 21003-7:2019",
      "HD 21.11 S1:1995/A1:2001", "CLC/TR 50620:2015", "EN 71-3:2019+A1:2021",
    ]
  end
  let(:written_ids) { enumerated_ids - [failing_id] }
  let(:failing_id) { "EN 13306:2010" }
  let(:unparseable_id) { "prEN 13306 rev" }
  # A portal row carries no date, so `--since` filters nothing.
  let(:since_date) { Date.new(2020, 1, 1) }
  let(:ids_since) { written_ids }
  let(:crawl_options) { {} }

  # The shared pipeline group's own helpers, for the examples below that run
  # a crawl outside it.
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

  it_behaves_like "a relaton-fetch adapter"
  it_behaves_like "a relaton-fetch crawl pipeline"

  describe "its declarations" do
    it "walks the portal itself" do
      expect(adapter_class.settings[:mode]).to eq(:enumerable)
      expect(adapter_class.resolved_item_class).to eq(Relaton::Cen::Item)
      expect(adapter_class.pubid_class).to eq(::Pubid::CenCenelec::Identifier)
      expect(adapter_class.settings[:default_prefix]).to eq("CEN")
    end

    it "publishes no legacy index, as the repository does not" do
      expect(adapter_class.settings[:derives_v1]).to be(false)
    end

    it "prunes behind the guard, which is the repository's 90% rule" do
      expect(adapter_class.settings[:prune]).to eq(:guard)
    end

    it "names its one own flag" do
      expect(adapter_class.settings[:extra_options].keys).to eq(["committee"])
    end
  end

  describe "#enumerate" do
    it "lists every row once, by printed code, across the partitions" do
      expect(records.map(&:printed_id)).to eq(enumerated_ids)
    end

    it "carries each row's detail page url and the search's own columns" do
      record = records.first

      expect(record.url).to eq(detail_url("EN 13306:2017", "59457"))
      expect(record.raw["row"].committee).to eq("CEN/TC 319")
      expect(record.raw["row"].status).to eq("Published")
    end

    it "opens the session once, and posts every search through the crawl's agent" do
      records

      expect(WebMock).to have_requested(:get, "#{PORTAL}/").once
      expect(WebMock).to have_requested(:get, SEARCH_PAGE).once
      expect(ctx.http.hosts).to include("standards.cencenelec.eu")
      expect(ctx.http.requests).to eq(2 + posted.size)
      # Four distinct committees — the select lists one twice. The truncating
      # one splits five ways on the deliverable type, and its EN part ten
      # ways: the ten digits under the one family its rows name ("EN ").
      expect(posted.size).to eq(4 + 5 + 10)
    end

    it "sends the form's own fields, the facet it restricts, and every status" do
      records
      fields = URI.decode_www_form(posted.first)
      tc = fields.index { |(name, key)| name == "f10" && key == "TC_CODE_LIST" }

      expect(fields.take(2)).to eq([["p_flow_id", "205"], ["p_flow_step_id", "105"]])
      expect(fields[tc + 1]).to eq(["f11", "1257357"])
      expect(fields.select { |(name, _)| name == "f21" }.map(&:last))
        .to contain_exactly("S1", "S2", "S3", "S4", "S5", "S6", "S7")
      # a select submits its placeholder, never the option the result page
      # shows as selected, and the submit button is not sent
      expect(fields).not_to include(["f11", "CWA"])
      expect(fields.map(&:first)).not_to include("PGO")
    end

    it "narrows a truncating committee to the deliverable type, then the reference" do
      records
      scopes = posted.map { |body| scope_of(body) }

      # depth-first: a part that still truncates is narrowed before the next
      # deliverable type is asked for
      expect(scopes.take(16)).to eq(
        [["1257357", nil, "%"], ["1257357", "CWA", "%"], ["1257357", "EN", "%"]] +
        (0..9).map { |digit| ["1257357", "EN", "EN #{digit}%"] } +
        [["1257357", "HD", "%"], ["1257357", "TR", "%"], ["1257357", "TS", "%"]],
      )
      expect(scopes.last(3)).to eq([["3078518", nil, "%"], ["1257145", nil, "%"],
                                    ["3654152", nil, "%"]])
    end

    it "carries the session cookie and the page as Referer" do
      records

      expect(WebMock).to have_requested(:post, ACCEPT_URL)
        .with { |request| request.headers["Cookie"] == "PORTAL_ID=2703590886759" }.at_least_once
      expect(WebMock).to have_requested(:post, ACCEPT_URL)
        .with { |request| request.headers["Referer"] == SEARCH_PAGE }.once
      expect(WebMock).to have_requested(:post, ACCEPT_URL)
        .with { |request| request.headers["Referer"].match?(RESULT_URL) }.at_least_once
    end

    it "restricts the walk to one committee under --committee" do
      restricted = build_context(adapter_class.new, extra: { committee: "3654152" })

      expect(adapter.enumerate(restricted).map(&:printed_id))
        .to eq(["EN 13306:2001", "EN 13306:2010", "prEN 13306 rev", "EN 10025-4:2019+A1:2022",
                "CEN ISO/TS 21003-7:2019", "HD 21.11 S1:1995/A1:2001", "CLC/TR 50620:2015",
                "EN 71-3:2019+A1:2021"])
      expect(restricted.http.requests).to eq(3)
    end

    it "reads the rows back from --rows-file and asks the portal for nothing" do
      rows_file = File.join(output_root, "rows.json")
      run_crawl(rows_file: rows_file)
      cached = JSON.parse(File.read(rows_file))
      expect(cached.map { |row| row["code"] }).to eq(enumerated_ids)

      restarted = build_context(adapter_class.new, rows_file: rows_file)
      restarted.adapter.prepare(restarted)

      expect(restarted.adapter.enumerate(restarted).map(&:printed_id)).to eq(enumerated_ids)
      expect(restarted.http.requests).to be_zero
      expect(log_io.string).to include("loaded #{enumerated_ids.size} rows from #{rows_file}")
    end

    it "does not write the rows cache on a dry run" do
      rows_file = File.join(output_root, "rows.json")

      run_crawl(rows_file: rows_file, dry_run: true)

      expect(File.exist?(rows_file)).to be(false)
    end

    it "re-opens a stale session and sends the search again" do
      # The first result page comes back without the form: not a result page
      # at all but a session that expired, so the search is posted again from
      # a freshly opened session — and no partition is read as empty.
      served = 0
      serve_portal do |key|
        served += 1
        served == 1 ? "<html><body><p>Session expired</p></body></html>" : result_page(key)
      end

      expect(adapter.enumerate(ctx).map(&:printed_id)).to eq(enumerated_ids)
      expect(log_io.string).to include("re-opening the session, attempt 2 of 3")
      expect(WebMock).to have_requested(:get, SEARCH_PAGE).twice
    end

    it "raises UpstreamChanged when a truncating scope can be split no further" do
      # Every scope truncates and lists nothing: there is no family token to
      # narrow the reference with.
      empty = portal_page.sub("<!--RESULTS-->", <<~HTML)
        <table class="dashlist"><tbody></tbody></table>
        <input class="list-num" value="1000" />
        <p>Your search returned more than 1000 rows. Only the first 1000 are displayed.</p>
      HTML
      serve_portal { |_key| empty }

      expect { adapter.enumerate(ctx) }
        .to raise_error(Relaton::Fetch::Errors::UpstreamChanged, /cannot split/)
    end
  end

  describe "#fetch" do
    let(:maintenance) { records.find { |record| record.printed_id == "EN 13306:2017" } }

    it "parses the page with the flavor's own scraper" do
      document = adapter.fetch(records.first, ctx)

      expect(document.item).to be_a(Relaton::Cen::ItemData)
      expect(document.printed_id).to eq("EN 13306:2017")
      expect(document.item.title.map(&:content)).to include("Maintenance terminology")
      expect(document.item.date.map { |d| [d.type, d.at.to_s] })
        .to include(["published", "2018-05-31"], ["obsoleted", "2018-05-31"])
      expect(document.item.ext.ics.map(&:code)).to eq(%w[01.040.03 03.080.10])
      expect(document.item.contributor.first.organization.subdivision.first.name.first.content)
        .to eq("Maintenance")
      expect(document.source_url).to eq(detail_url("EN 13306:2017", "59457"))
      expect(document.item.source.first.content).to eq(detail_url("EN 13306:2017", "59457"))
    end

    it "builds the published record's own bibliographic content" do
      # The published corpus was produced by this scraper; the crawl's record
      # and the repository's differ only in what the portal states today.
      published = Relaton::Cen::Item.from_yaml(
        File.read(File.join(fixtures, "records/en-13306-2017.yaml"), encoding: "UTF-8"),
      )
      crawled = adapter.fetch(maintenance, ctx).item

      expect(crawled.docidentifier.map(&:content)).to eq(published.docidentifier.map(&:content))
      expect(crawled.title.map { |t| [t.type, t.content] })
        .to eq(published.title.map { |t| [t.type, t.content] })
      expect(crawled.date.map { |d| [d.type, d.at.to_s] })
        .to eq(published.date.map { |d| [d.type, d.at.to_s] })
      expect(crawled.relation.map(&:type)).to eq(published.relation.map(&:type))
      expect(crawled.ext.structuredidentifier.first.docnumber).to eq("13306")
      expect(crawled.ext.ics.map(&:code)).to eq(published.ext.ics.map(&:code))
      expect(crawled.contributor.first.organization.subdivision.map(&:name).map(&:first).map(&:content))
        .to eq(published.contributor.first.organization.subdivision.map(&:name).map(&:first).map(&:content))
    end

    it "keeps a draft whose designation the grammar cannot read" do
      draft = records.find { |record| record.printed_id == unparseable_id }
      document = adapter.fetch(draft, ctx)

      expect(document.printed_id).to eq("prEN 13306 rev")
      expect(document.item.status.stage.content).to eq("Preliminary")
      # The portal states "-" for a date it has not reached; the model drops
      # the unparsable date and keeps the entry, as the published draft shows.
      expect(document.item.date.map(&:type)).to eq(%w[adapted issued])
      expect(document.item.date.map(&:at)).to all(be_nil)
    end

    it "raises UpstreamChanged when the page lost the shape the scraper reads" do
      gone = records.find { |record| record.printed_id == failing_id }

      expect { adapter.fetch(gone, ctx) }
        .to raise_error(Relaton::Fetch::Errors::UpstreamChanged, /could not be read/)
    end
  end

  describe "#complete?" do
    it "is false for a crawl restricted to one committee" do
      expect(adapter.complete?(ctx)).to be(true)

      ctx.options.extra[:committee] = "3654152"
      expect(adapter.complete?(ctx)).to be(false)
    end

    it "never prunes a committee crawl, however little of the corpus it saw" do
      written_ids.each do |printed|
        name = Relaton::Fetch::Adapter.slug_for(printed)
        FileUtils.mkdir_p(File.join(output_root, "data"))
        File.write(File.join(output_root, "data", "#{name}.yaml"), "id: old\n")
      end

      ctx = run_crawl(extra: { committee: "3654152" })

      expect(data_files.size).to eq(written_ids.size)
      expect(report["counts"]["records_pruned"]).to eq(0)
      expect(ctx.telemetry.count(:prune_refused)).to eq(0)
      expect(log_io.string).not_to include("prune refused")
      expect(File.exist?(File.join(output_root, "tombstones.yaml"))).to be(false)
    end
  end

  describe "#file_name_for" do
    it "keeps a consolidated identifier apart from its amendment" do
      consolidated = records.find { |record| record.printed_id == "EN 10025-4:2019+A1:2022" }

      expect(adapter.file_name_for(adapter.fetch(consolidated, ctx)))
        .to eq("en-10025-4-2019-plus-a1-2022")
    end
  end
end

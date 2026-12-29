# frozen_string_literal: true

# The flavor's scraper, which the adapter calls inside `#fetch`. Naming the
# constant in a spec loads it the same way.
require "relaton/omg/scraper"

RSpec.describe Relaton::Fetch::Adapters::Omg do
  # The catalog is served from fixture pages: the landing page's JSON-LD names
  # two specifications, each About page names its versions, and every version
  # page is the recorded AMI4CCM page with the requested version in its
  # `Version:` field — the field the flavor's Scraper renders the designation
  # from. `UML 2.5` answers 404, which is the corpus's "the page is gone" case.
  let(:adapter_class) { described_class }
  let(:adapter) { adapter_class.new }
  let(:ctx) { build_context(adapter) }
  let(:spec_page) { File.read(File.expand_path("../fixtures/omg/spec-page.html", __dir__), encoding: "UTF-8") }

  let(:landing_page) do
    <<~HTML
      <html><head><script type="application/ld+json">[ {
        "@id" : "https://www.omg.org/spec/About",
        "http://www.w3.org/2002/07/owl#imports" : [ {
          "@id" : "https://www.omg.org/spec/UML/About-UML"
        }, {
          "@id" : "https://www.omg.org/spec/AMI4CCM/About-AMI4CCM"
        } ]
      } ]</script></head></html>
    HTML
  end

  let(:about_uml) do
    <<~HTML
      <html><body>
        <a href="https://www.omg.org/spec/UML/2.5.1/About-UML">UML 2.5.1</a>
        <a href="/spec/UML/2.0/beta/2/About-UML">UML 2.0 beta 2</a>
        <a href="https://www.omg.org/spec/UML/2.1.1/About-UML">UML 2.1.1</a>
        <a href="https://www.omg.org/spec/UML/2.5/About-UML">UML 2.5</a>
        <a href="https://www.omg.org/spec/UML/2.5.1/PDF">PDF</a>
        <a href="/spec/UML/About-UML">About</a>
      </body></html>
    HTML
  end

  let(:about_ami4ccm) do
    <<~HTML
      <html><body>
        <a href="https://www.omg.org/spec/AMI4CCM/1.0/About-AMI4CCM">AMI4CCM 1.0</a>
      </body></html>
    HTML
  end

  # Every version page is the recorded AMI4CCM page with its own version, its
  # own acronym and its own URL — a page's `This Document:` link names the
  # version the page belongs to, which is the catalog's spelling of it.
  def spec_page_for(version, acronym: "AMI4CCM", path: nil)
    path ||= version.gsub(" ", "/")
    spec_page
      .gsub("<span>1.0</span>", "<span>#{version}</span>")
      .gsub("AMI4CCM", acronym)
      .gsub("/spec/#{acronym}/1.0", "/spec/#{acronym}/#{path}")
  end

  before do
    stub_request(:get, "https://www.omg.org/spec").to_return(body: landing_page)
    stub_request(:get, "https://www.omg.org/spec/UML/About-UML").to_return(body: about_uml)
    stub_request(:get, "https://www.omg.org/spec/AMI4CCM/About-AMI4CCM").to_return(body: about_ami4ccm)
    stub_request(:get, "https://www.omg.org/spec/AMI4CCM/1.0").to_return(body: spec_page_for("1.0"))
    stub_request(:get, "https://www.omg.org/spec/UML/2.0/beta/2").to_return(body: spec_page_for("2.0 beta 2", acronym: "UML"))
    stub_request(:get, "https://www.omg.org/spec/UML/2.1.1").to_return(body: spec_page_for("2.1.1", acronym: "UML"))
    stub_request(:get, "https://www.omg.org/spec/UML/2.5.1").to_return(body: spec_page_for("2.5.1", acronym: "UML"))
    stub_request(:get, "https://www.omg.org/spec/UML/2.5").to_return(status: 404, body: "not found")
  end

  let(:records) { adapter.enumerate(ctx) }
  let(:fetchable_records) { records.reject { |record| record.printed_id == failing_id } }

  let(:written_ids) do
    [
      "OMG AMI4CCM 1.0",
      "OMG UML 2.0 beta 2",
      "OMG UML 2.1.1",
      "OMG UML 2.5.1",
    ]
  end
  let(:failing_id) { "OMG UML 2.5" }
  # Every designation the catalog yields parses, so the corpus holds no
  # "reported, never dropped" case.
  let(:unparseable_id) { nil }
  # The catalog carries no date: a version page states a publication date, but
  # that is not when the record changed, so `--since` filters nothing.
  let(:since_date) { Date.new(2020, 1, 1) }
  let(:ids_since) { written_ids }
  let(:crawl_options) { {} }

  it_behaves_like "a relaton-fetch adapter"
  it_behaves_like "a relaton-fetch crawl pipeline"

  describe "its declarations" do
    it "enumerates the catalog itself" do
      expect(adapter_class.settings[:mode]).to eq(:enumerable)
      expect(adapter_class.resolved_item_class).to eq(Relaton::Omg::Item)
      expect(adapter_class.pubid_class).to eq(::Pubid::Omg::Identifier)
      expect(adapter_class.settings[:default_prefix]).to eq("OMG")
    end

    it "derives the legacy index, which holds every document" do
      expect(adapter_class.settings[:derives_v1]).to be(true)
    end

    it "stays under the rate that omg.org throttles" do
      expect(adapter_class.settings[:delay]).to eq(1.2)
    end

    it "never deletes, because the repository's crawl never does" do
      # `Build` writes and updates; `Indexer` rebuilds both indexes over
      # whatever data/ holds. A document that disappeared from the catalog is a
      # source's silence, not a deletion.
      expect(adapter_class.settings[:prune]).to eq(:none)
    end
  end

  describe "#enumerate" do
    it "walks the landing page's acronyms and each About page's versions" do
      expect(records.map(&:printed_id)).to eq(
        [
          "OMG AMI4CCM 1.0",
          "OMG UML 2.0 beta 2",
          "OMG UML 2.1.1",
          "OMG UML 2.5",
          "OMG UML 2.5.1",
        ],
      )
    end

    it "addresses each version page the way the flavor's scraper does" do
      expect(records.map(&:url)).to include(
        "https://www.omg.org/spec/UML/2.0/beta/2",
        "https://www.omg.org/spec/AMI4CCM/1.0",
      )
    end

    it "carries the repository's own file name for each version" do
      expect(records.map { |record| record.raw["slug"] }).to eq(
        %w[ami4ccm-1.0 uml-2.0-beta-2 uml-2.1.1 uml-2.5 uml-2.5.1],
      )
    end

    it "reads the listing through the crawl's own agent" do
      records

      expect(ctx.http.hosts).to include("www.omg.org")
    end

    it "restricts the crawl to --acronyms without reading the landing page" do
      ctx.options.extra[:acronyms] = "UML,AMI4CCM"

      expect(adapter.enumerate(ctx).map(&:printed_id)).to eq(
        ["OMG AMI4CCM 1.0", "OMG UML 2.0 beta 2", "OMG UML 2.1.1", "OMG UML 2.5", "OMG UML 2.5.1"],
      )
      expect(WebMock).not_to have_requested(:get, "https://www.omg.org/spec")
    end
  end

  describe "#fetch" do
    it "parses the version page with the flavor's own scraper" do
      document = adapter.fetch(records.first, ctx)

      expect(document.item).to be_a(Relaton::Omg::ItemData)
      expect(document.printed_id).to eq("OMG AMI4CCM 1.0")
      expect(document.item.title.first.content).to eq("Asynchronous Method Invocation for CCM")
    end

    it "names the document with its own designation, not the catalog's spelling" do
      # The catalog spells a version `1.5 beta1` where the page prints
      # `1.5 beta`; the designation of record is the page's, so the pipeline's
      # row-identity check reads it from the document.
      document = adapter.fetch(records.first, ctx)

      expect(document.provenance).to include("record_id" => "OMG AMI4CCM 1.0")
    end

    it "paces the version page as one of the crawl's own requests" do
      record = records.first

      expect { adapter.fetch(record, ctx) }.to change(ctx.http, :requests).by(1)
    end

    it "retries a version page that omg.org throttled" do
      record = records.first
      stub_request(:get, record.url)
        .to_return({ status: 429, headers: { "Retry-After" => "0" } }, { body: spec_page_for("1.0") })

      expect(adapter.fetch(record, ctx).printed_id).to eq("OMG AMI4CCM 1.0")
      expect(ctx.http.throttled).to eq(1)
    end

    it "raises Throttled with the server's hint when omg.org keeps throttling" do
      record = records.first
      stub_request(:get, record.url).to_return(status: 429, headers: { "Retry-After" => "0" })

      expect { adapter.fetch(record, ctx) }
        .to raise_error(Relaton::Fetch::Errors::Throttled, /OMG AMI4CCM 1\.0/) do |error|
          expect(error).to have_attributes(retry_after: 0, status: 429, url: record.url)
        end
    end

    it "raises UpstreamError with the status, without a retry, when omg.org refuses the page" do
      record = records.first
      stub_request(:get, record.url).to_return(status: 403)

      expect { adapter.fetch(record, ctx) }
        .to raise_error(an_instance_of(Relaton::Fetch::Errors::UpstreamError)
          .and(having_attributes(status: 403)))
      expect(WebMock).to have_requested(:get, record.url).once
    end

    it "raises UpstreamChanged when a version page has no document" do
      gone = records.find { |record| record.printed_id == failing_id }

      expect { adapter.fetch(gone, ctx) }
        .to raise_error(Relaton::Fetch::Errors::UpstreamChanged, /has no document/)
    end
  end

  describe "#file_name_for" do
    it "is the repository's own slug: acronym and version, dashes for spaces" do
      documents = fetchable_records.map { |record| adapter.fetch(record, ctx) }

      expect(documents.map { |doc| adapter.file_name_for(doc) })
        .to eq(%w[ami4ccm-1.0 uml-2.0-beta-2 uml-2.1.1 uml-2.5.1])
    end
  end

  describe "#index_aliases — the catalog spelling beside the page's own" do
    # The catalog links a version it spells `2.5/Beta1` (`OMG UML 2.5 Beta1`);
    # the page prints `2.5 beta` in its Version field. Six published records
    # are like that, and the cutover dropped the 21 rows the legacy indexer had
    # accumulated under the catalog spellings (261 rows to 240).
    let(:beta_page) { spec_page_for("2.5 beta", acronym: "UML", path: "2.5/Beta1") }
    let(:beta_record) do
      Relaton::Fetch::Record.new(
        id: "OMG UML 2.5 Beta1",
        url: "https://www.omg.org/spec/UML/2.5/Beta1",
        raw: { "acronym" => "UML", "version" => "2.5 Beta1", "slug" => "uml-2.5-beta1" },
      )
    end

    before do
      stub_request(:get, "https://www.omg.org/spec/UML/2.5/Beta1").to_return(body: beta_page)
    end

    it "answers the catalog's spelling, parsed, when the page prints another" do
      item = adapter.fetch(beta_record, ctx).item

      expect(item.docidentifier.find(&:primary).content).to eq("OMG UML 2.5 beta")
      expect(adapter.index_aliases(item).map(&:to_s)).to eq(["OMG UML 2.5 Beta1"])
    end

    it "answers nothing when the page prints the catalog's own spelling" do
      item = adapter.fetch(records.first, ctx).item

      expect(adapter.index_aliases(item)).to be_empty
    end

    it "publishes the alias row beside the record's own row" do
      stub_request(:get, "https://www.omg.org/spec").to_return(body: <<~HTML)
        <html><head><script type="application/ld+json">[ {
          "@id" : "https://www.omg.org/spec/About",
          "http://www.w3.org/2002/07/owl#imports" : [ {
            "@id" : "https://www.omg.org/spec/UML/About-UML"
          } ]
        } ]</script></head></html>
      HTML
      stub_request(:get, "https://www.omg.org/spec/UML/About-UML").to_return(body: <<~HTML)
        <html><body>
          <a href="https://www.omg.org/spec/UML/2.5/Beta1/About-UML">UML 2.5 Beta1</a>
        </body></html>
      HTML

      described_class.new.run(build_context(described_class.new, crawl_options))

      rows = YAML.safe_load_file(File.join(output_root, "index-v2.yaml"),
                                 permitted_classes: [Date, Symbol])
      expect(rows.map { |row| row[:file] }).to all(eq("data/uml-2.5-beta1.yaml"))
      expect(rows.map { |row| row[:id] }).to contain_exactly(
        { "_type" => "pubid:omg:specification", "acronym" => "UML", "version" => "2.5 beta" },
        { "_type" => "pubid:omg:specification", "acronym" => "UML", "version" => "2.5 Beta1" },
      )
    end
  end
end

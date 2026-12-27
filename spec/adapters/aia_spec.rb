# frozen_string_literal: true

require "relaton/aia"

RSpec.describe Relaton::Fetch::Adapters::Aia do
  # The corpus is the standards page as AIA publishes it (2026-12-27), holding
  # two of the fourteen NAS/NASM mailings it links, and those two mailings'
  # `pdftotext -layout` text under `fixtures/aia/mailings/` — 35 standards
  # between them, covering every column shape: a designation range, a style
  # suffix, a compound status code and a cancelled standard.
  let(:adapter_class) { described_class }
  let(:adapter) { adapter_class.new }
  let(:ctx) { build_context(adapter, crawl_options) }

  let(:fixture_dir) { File.expand_path("../fixtures/aia", __dir__) }

  def body(file)
    File.read(File.join(fixture_dir, file), encoding: "UTF-8")
  end

  # The mailings the fixture page links, by the file name AIA gives them.
  let(:uploads) { "https://www.aia-aerospace.org/wp-content/uploads/" }
  let(:mailings) do
    { "25-10-NAS-Mailing-31-October-2025.pdf" => "25-10.txt",
      "26-10-NAS-Mailing-31-October-2026.pdf" => "26-10.txt" }
  end

  before do
    stub_request(:get, Relaton::Fetch::Adapters::Aia::STANDARDS)
      .to_return(status: 200, body: body("standards.html"),
                 headers: { "Content-Type" => "text/html; charset=UTF-8" })
    mailings.each_key do |pdf|
      stub_request(:get, "#{uploads}#{pdf}")
        .to_return(status: 200, body: "%PDF-1.4 #{pdf} %%EOF\n",
                   headers: { "Content-Type" => "application/pdf" })
    end
    # `pdftotext` is an external binary, and it is this dataset's boundary: it
    # is stubbed here the way WebMock stubs an HTTP answer, so the mapping under
    # test — a mailing's layout text split into rows, each row's title rebuilt
    # from the fragments its cell was centred on — runs on every machine.
    allow(adapter_class).to receive(:pdf_text) do |payload|
      _, text = mailings.find { |pdf, _| payload.to_s.include?(pdf) }
      text && body("mailings/#{text}")
    end
  end

  let(:records) { adapter.enumerate(ctx) }
  let(:fetchable_records) { records }

  # One record per mailing row, in the mailing's own order.
  let(:written_ids) do
    %w[
      NA0132\ Rev\ 3 NAS488\ Rev\ 6 NAS679\ Rev\ 12 NAS1121-NAS1128\ Rev\ 15
      NAS1514\ Rev\ 3 NAS1676\ Rev\ 4 NAS1722\ Rev\ 5 NAS1740\ Rev\ 10
      NAS1773\ Rev\ 3 NAS1775\ Rev\ 4 NAS2842-NAS2850\ Rev\ 6 NASM320\ Rev\ 4
      NASM21056\ Rev\ 3 NASM27980\ Rev\ 3 NASM51862\ Rev\ 3
    ]
  end
  # Every designation in the corpus parses: the grammar reads a designation
  # range and a style suffix whole.
  let(:unparseable_id) { nil }
  let(:failing_id) { nil }
  # Every row carries the date its mailing was circulated, so `--since` a date
  # after it filters the whole corpus out.
  let(:since_date) { Date.new(2025, 1, 1) }
  let(:ids_since) { written_ids }
  let(:crawl_options) { {} }

  it_behaves_like "a relaton-fetch adapter"
  it_behaves_like "a relaton-fetch crawl pipeline"

  describe "its declarations" do
    it "enumerates the mailings the standards page links" do
      expect(adapter_class.settings[:mode]).to eq(:enumerable)
      expect(adapter_class.resolved_item_class).to eq(Relaton::Aia::Item)
      expect(adapter_class.pubid_class).to eq(::Pubid::Aia::Identifier)
      expect(adapter_class.settings[:default_prefix]).to eq("AIA")
    end

    it "names the standards page as its source" do
      expect(adapter_class.settings[:source_url]).to eq "https://www.aia-aerospace.org/standards/"
    end

    it "states the memorandum's own status legend" do
      expect(adapter_class::LEGEND).to include("**" => "New Revision", "X" => "Cancelled",
                                               "R" => "Reaffirmed", "RA" => "Reactivated")
    end

    it "publishes no legacy index, because the repository postdates the migration" do
      expect(adapter_class.settings[:derives_v1]).to be(false)
    end
  end

  describe "#enumerate" do
    it "lists one record per mailing row, in the mailings' order" do
      expect(records.map(&:printed_id)).to eq(written_ids)
    end

    it "names the mailing each row was read from as its source" do
      expect(records.map(&:url).uniq).to eq ["https://www.aia-aerospace.org/wp-content/uploads/" \
                                             "25-10-NAS-Mailing-31-October-2025.pdf"]
    end

    it "carries each row's own columns, and the date the mailing was circulated" do
      row = records.find { |r| r.printed_id == "NAS1514 Rev 3" }.raw
      expect(row).to include("designation" => "NAS1514", "revision" => "3",
                             "status" => "R,S", "project" => "P755AIA-22424S")
      expect(row["title"]).to eq(
        "RADIOGRAPHIC STANDARD FOR CLASSIFICATION OF FUSION WELD DISCONTINUITIES",
      )
      expect(records.find { |r| r.printed_id == "NAS1514 Rev 3" }.updated_at)
        .to eq Date.new(2025, 10, 31)
    end

    it "asks for the text of each mailing it downloads" do
      records

      expect(adapter_class).to have_received(:pdf_text).once
      expect(WebMock).to have_requested(:get, /25-10-NAS-Mailing.*\.pdf\z/).once
      expect(WebMock).not_to have_requested(:get, /26-10-NAS-Mailing.*\.pdf\z/)
    end

    it "raises UpstreamChanged for a standards page that links no mailing" do
      stub_request(:get, Relaton::Fetch::Adapters::Aia::STANDARDS)
        .to_return(status: 200, body: "<html><body></body></html>")

      expect { adapter.enumerate(ctx) }.to raise_error(Relaton::Fetch::Errors::UpstreamChanged, /links no NAS\/NASM mailing/)
    end

    it "raises UpstreamError when a mailing cannot be read as text" do
      allow(adapter_class).to receive(:pdf_text).and_return(nil)

      expect { adapter.enumerate(ctx) }
        .to raise_error(Relaton::Fetch::Errors::UpstreamError, /could not be read as text/)
    end
  end

  describe "#fetch" do
    it "maps a mailing row through the flavor's parser" do
      record = records.find { |r| r.printed_id == "NAS1514 Rev 3" }
      document = adapter.fetch(record, ctx)

      expect(document.item).to be_a(Relaton::Aia::ItemData)
      expect(document.printed_id).to eq("NAS1514 Rev 3")
      expect(document.item.status.stage.content).to eq("reaffirmed")
      expect(document.item.date.map { |d| [d.type, d.at.to_s] })
        .to eq([["circulated", "2025-10-31"]])
      expect(document.provenance).to include("record_id" => "NAS1514 Rev 3",
                                             "revision" => "3",
                                             "status_code" => "R,S")
    end

    # The 26-10 mailing carries a cancelled standard; the crawl corpus holds the
    # 25-10 one, so the row is read out of its text for this example.
    it "stages a cancelled row as cancelled" do
      row = Relaton::Fetch::Adapters::Aia::MailingText.rows(body("mailings/26-10.txt"))
                                                     .find { |r| r["designation"] == "NAS9927" }
      url = "#{uploads}26-10-NAS-Mailing-31-October-2026.pdf"
      record = Relaton::Fetch::Record.new(
        id: Relaton::Aia::Designation.for(row["designation"], row["revision"]).canonical,
        url: url, raw: row.merge("url" => url),
      )

      expect(adapter.fetch(record, ctx).item.status.stage.content).to eq("cancelled")
    end
  end

  describe Relaton::Fetch::Adapters::Aia::MailingText do
    it "splits a mailing into rows, rebuilding each title from its centred cell" do
      rows = described_class.rows(body("mailings/25-10.txt"))

      expect(rows.size).to eq 15
      expect(rows.first).to include(
        "designation" => "NA0132", "revision" => "3", "status" => "**",
        "project" => "P755AIA-17446", "date" => "October 31, 2025",
        "title" => "SCREW, CAPTIVE, PAN HEAD, OFFSET CRUCIFORM RECESS, " \
                   "TITANIUM, 660 MPa SHEAR, METRIC",
      )
    end

    it "reads the table's own header to find the title column" do
      # The two mailings print their columns at different widths.
      expect(described_class.rows(body("mailings/26-10.txt")).size).to eq 20
    end

    it "ignores the memorandum's own furniture and its status legend" do
      titles = described_class.rows(body("mailings/26-10.txt")).map { |row| row["title"] }

      expect(titles.join(" ")).not_to include("AIA STANDARDS MEMORANDUM")
      expect(titles.join(" ")).not_to include("New Revision")
      expect(titles.join(" ")).not_to include("Aerospace Industries Association of America, Inc.")
    end

    it "reads a wrapped date from the fragments its column carries" do
      # 26-09 prints its date column narrow: the date is split across the lines
      # above and below each row (`September 30,` / `2026`).
      rows = described_class.rows(body("mailings/26-09.txt"))

      expect(rows.size).to eq 15
      expect(rows.first).to include("designation" => "NA0075-NA0076",
                                    "date" => "September 30, 2026")
      expect(rows.first["title"]).to start_with("NUT, CAPTIVE WASHER,")
    end

    it "answers no row for a text that carries none" do
      expect(described_class.rows("AIA STANDARDS MEMORANDUM\n")).to be_empty
    end
  end
end

# frozen_string_literal: true

RSpec.describe Relaton::Fetch::Adapters::Reference do
  # The fixture corpus, in the order rows.yml lists it. The reference adapter
  # is the pipeline's own: a spec-only adapter, so these specs are as much the
  # pipeline's contract as the adapter's.
  let(:adapter_class) { described_class }
  let(:adapter) { adapter_class.new }
  let(:ctx) { build_context(adapter, extra: { fixture: reference_fixture }) }
  let(:records) { adapter.enumerate(ctx) }

  let(:written_ids) do
    [
      "ISO 9001:2015",
      "ISO 14001:2015",
      "ISO 55001:2014",
      "ISO 13485:2016",
      "ISO/IEC 27001:2022",
      "ISO 22000:2018",
      "ISO 31000:2018",
      "ISO 50001:2018",
      "ISO 45001:2018",
      "ISO 22301:2019",
      "ISO TR 12345 rev",
    ]
  end
  let(:failing_id) { "ISO 99999:2026" }
  let(:unparseable_id) { "ISO TR 12345 rev" }
  let(:since_date) { Date.new(2018, 1, 1) }
  let(:ids_since) do
    [
      "ISO/IEC 27001:2022",
      "ISO 22000:2018",
      "ISO 31000:2018",
      "ISO 50001:2018",
      "ISO 45001:2018",
      "ISO 22301:2019",
      "ISO TR 12345 rev",
    ]
  end

  it_behaves_like "a relaton-fetch adapter" do
    let(:fetchable_records) { records.reject { |r| r.raw["fail"] } }
    let(:fetchable_record)  { fetchable_records.first }
  end

  it_behaves_like "a relaton-fetch crawl pipeline" do
    let(:crawl_options) { { extra: { fixture: reference_fixture } } }
  end

  describe "being spec-only" do
    it "is hidden from the CLI's list unless --all is given" do
      expect(adapter_class.settings[:spec_only]).to be(true)
      expect(Relaton::Fetch::Registry.datasets).not_to include("reference")
      expect(Relaton::Fetch::Registry.datasets(include_spec_only: true)).to include("reference")
    end
  end

  describe "#enumerate" do
    it "reads the rows fixture the --fixture option names" do
      expect(records.size).to eq(written_ids.size + 1)
      expect(records.first.url).to start_with("https://www.iso.org/")
      expect(records.first.raw["path"]).to end_with("records/iso-9001-2015.yaml")
    end

    it "raises when no fixture is given" do
      ctx.options.extra.clear

      expect { adapter.enumerate(ctx) }.to raise_error(Relaton::Fetch::Errors::Error, /--fixture/)
    end

    # The corpus's unparseable row is what makes the "reported, never dropped"
    # specs meaningful. If pubid ever learns to read that designation, the
    # fixture needs a different one — this is the failure that says so.
    it "keeps its unparseable fixture id unparseable" do
      # The refusal is the contract; the wording is not. pubid's parse errors
      # read "Failed to match …" on one Ruby and "Unexpected end of input …" on
      # another, and a message match turned that difference into a red leg.
      expect { ::Pubid::Iso::Identifier.parse(unparseable_id) }
        .to raise_error(StandardError)
    end
  end

  describe "#fetch" do
    it "raises UpstreamChanged for a row that carries `fail`" do
      row = records.find { |r| r.raw["fail"] }

      expect { adapter.fetch(row, ctx) }
        .to raise_error(Relaton::Fetch::Errors::UpstreamChanged, /results table/)
    end

    it "stamps the fetch date, which is what --resume reads" do
      document = adapter.fetch(records.first, ctx)

      expect(document.item.fetched.to_s).to eq(Date.today.to_s)
    end
  end
end

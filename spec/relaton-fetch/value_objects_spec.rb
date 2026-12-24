# frozen_string_literal: true

RSpec.describe Relaton::Fetch::Record do
  it "carries the catalogue row's fields" do
    record = described_class.new(id: "ISO 9001:2015", url: "https://example.test/9001",
                                 updated_at: Date.new(2015, 9, 15), raw: { "k" => "v" })

    expect(record.printed_id).to eq("ISO 9001:2015")
    expect(record.url).to eq("https://example.test/9001")
    expect(record.updated_at).to eq(Date.new(2015, 9, 15))
    expect(record.raw).to eq("k" => "v")
  end

  it "is valid only with a designation" do
    expect(described_class.new(id: "ISO 1").valid?).to be(true)
    expect(described_class.new(id: "  ").valid?).to be(false)
  end

  describe "#updated_since?" do
    it "is true when no date is given" do
      expect(described_class.new(id: "x", updated_at: nil).updated_since?(nil)).to be(true)
    end

    it "compares the record's own updated_at" do
      record = described_class.new(id: "x", updated_at: Date.new(2018, 1, 1))

      expect(record.updated_since?(Date.new(2018, 1, 1))).to be(true)
      expect(record.updated_since?(Date.new(2018, 1, 2))).to be(false)
    end

    it "keeps a record with no updated_at (unknown is not old)" do
      expect(described_class.new(id: "x", updated_at: nil).updated_since?(Date.new(2020, 1, 1))).to be(true)
    end

    it "keeps a record whose updated_at is not a date" do
      expect(described_class.new(id: "x", updated_at: "not a date").updated_since?(Date.new(2020, 1, 1)))
        .to be(true)
    end
  end
end

RSpec.describe Relaton::Fetch::Document do
  let(:item) { SpecAdapters.iso_item("ISO 9001:2015") }
  let(:document) do
    described_class.new(item: item, file_name: "iso-9001-2015", fetched_at: Date.today,
                        source_url: "https://example.test/9001",
                        provenance: { "record_id" => "ISO 9001:2015" })
  end

  it "reports its primary designation" do
    expect(document.printed_id).to eq("ISO 9001:2015")
    expect(document.primary_docid.content).to eq("ISO 9001:2015")
  end

  it "names its file with the extension" do
    expect(document.file).to eq("iso-9001-2015.yaml")
  end
end

RSpec.describe "the error taxonomy" do
  it "makes every error class an Errors::Error" do
    [
      Relaton::Fetch::Errors::UpstreamError,
      Relaton::Fetch::Errors::Throttled,
      Relaton::Fetch::Errors::UpstreamChanged,
      Relaton::Fetch::Errors::ValidationError,
      Relaton::Fetch::Errors::IndexBuildError,
      Relaton::Fetch::Errors::UnknownDataset,
    ].each do |klass|
      expect(klass.ancestors).to include(Relaton::Fetch::Errors::Error)
    end
  end

  it "makes Throttled an UpstreamError that carries its Retry-After" do
    error = Relaton::Fetch::Errors::Throttled.new(nil, retry_after: 30, url: "https://example.test")

    expect(error).to be_a(Relaton::Fetch::Errors::UpstreamError)
    expect(error.retry_after).to eq(30)
    expect(error.status).to eq(429)
    expect(error.message).to include("throttled")
  end

  it "carries the HTTP status and url on an UpstreamError" do
    error = Relaton::Fetch::Errors::UpstreamError.new(nil, status: 503, url: "https://example.test")

    expect(error.status).to eq(503)
    expect(error.message).to include("503")
  end

  it "carries the field on a ValidationError" do
    error = Relaton::Fetch::Errors::ValidationError.new("bad", field: :docidentifier)

    expect(error.field).to eq(:docidentifier)
  end

  it "names the dataset on an UnknownDataset" do
    error = Relaton::Fetch::Errors::UnknownDataset.new("nope")

    expect(error.dataset).to eq("nope")
    expect(error.message).to include("nope")
  end
end

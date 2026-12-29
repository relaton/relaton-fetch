# frozen_string_literal: true

RSpec.describe Relaton::Fetch::Telemetry do
  subject(:telemetry) { described_class.new(logger: spec_logger, io: @annotations, annotations: true) }

  it "counts what the pipeline tells it" do
    telemetry.increment(:records_seen)
    telemetry.increment(:records_written, 3)

    expect(telemetry.count(:records_seen)).to eq(1)
    expect(telemetry.count(:records_written)).to eq(3)
  end

  it "reports every counter, including the zeros" do
    counts = telemetry.snapshot.fetch("counts")

    expect(counts.keys).to eq(described_class::COUNTERS.map(&:to_s))
    expect(counts["records_failed"]).to eq(0)
  end

  it "keeps a list per record() call and counts it" do
    telemetry.record(:failed, { "id" => "ISO 1", "error" => "UpstreamChanged" })

    expect(telemetry.count(:records_failed)).to eq(1)
    expect(telemetry.list(:failed)).to eq([{ "id" => "ISO 1", "error" => "UpstreamChanged" }])
  end

  describe "#mostly_failed?" do
    def count_records(seen:, failed:)
      telemetry.increment(:records_seen, seen)
      failed.times { |i| telemetry.record(:failed, { "id" => i.to_s }) }
    end

    it "is false when nothing was seen" do
      expect(telemetry).not_to be_mostly_failed
    end

    it "is false when exactly half of the records failed" do
      count_records(seen: 4, failed: 2)

      expect(telemetry).not_to be_mostly_failed
    end

    it "is true when more than half of the records failed" do
      count_records(seen: 5, failed: 3)

      expect(telemetry).to be_mostly_failed
    end

    it "counts the failures that the capped list drops" do
      failed = described_class::LIST_MAX + 1
      count_records(seen: failed + 1, failed: failed)

      expect(telemetry).to be_mostly_failed
    end
  end

  it "caps a list and says it was truncated" do
    (described_class::LIST_MAX + 5).times { |i| telemetry.record(:failed, { "id" => i.to_s }) }

    expect(telemetry.list(:failed).size).to eq(described_class::LIST_MAX)
    expect(telemetry.snapshot.fetch("lists_truncated")).to eq(["failed"])
  end

  it "counts upstream errors by kind" do
    telemetry.upstream_error(Relaton::Fetch::Errors::Throttled.new(nil))
    telemetry.upstream_error(Relaton::Fetch::Errors::UpstreamChanged.new("x"))

    expect(telemetry.upstream_errors).to eq("Throttled" => 1, "UpstreamChanged" => 1)
  end

  it "times a block" do
    telemetry.time(:fetch) { 1 + 1 }

    expect(telemetry.snapshot.fetch("timings")).to have_key("fetch")
  end

  it "emits a GitHub warning annotation" do
    telemetry.warn("failed ISO 1")

    expect(@annotations.string).to include("::warning title=relaton-fetch::failed ISO 1")
    expect(log_io.string).to include("failed ISO 1")
  end

  it "emits a GitHub error annotation and escapes a newline" do
    telemetry.error("prune refused\nre-run with --force")

    expect(@annotations.string).to include("prune refused%0Are-run with --force")
  end

  it "does not emit annotations off a runner" do
    quiet = described_class.new(logger: spec_logger, io: @annotations, annotations: false)

    quiet.warn("failed ISO 1")

    expect(@annotations.string).to be_empty
    expect(log_io.string).to include("failed ISO 1")
  end

  it "writes crawl-report.json with the run's identity" do
    adapter = Relaton::Fetch::Adapters::Reference.new
    ctx = build_context(adapter, extra: { fixture: reference_fixture })
    ctx.telemetry.increment(:records_seen)
    path = ctx.telemetry.write_report(ctx)

    report = JSON.parse(File.read(path))
    expect(path).to eq(File.join(output_root, "crawl-report.json"))
    expect(report).to include(
      "version" => 1, "dataset" => "reference",
      "repository" => "relaton/relaton-data-reference", "run_id" => "424242",
      "source_revision" => "cafebabe",
    )
    expect(report.fetch("lists")).to have_key("failed")
  end
end

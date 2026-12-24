# frozen_string_literal: true

RSpec.describe Relaton::Fetch::Checker do
  let(:adapter) { Relaton::Fetch::Adapters::Reference.new }
  let(:ctx) { build_context(adapter, extra: { fixture: reference_fixture }) }

  def seed(printed, yaml = nil)
    FileUtils.mkdir_p(ctx.store.dir)
    name = Relaton::Fetch::Adapter.slug_for(printed)
    File.write(File.join(ctx.store.dir, "#{name}.yaml"), yaml || SpecAdapters.iso_item(printed).to_yaml)
    name
  end

  it "passes on data that round-trips" do
    seed("ISO 9001:2015")
    seed("ISO 14001:2015")

    checker = described_class.new(adapter, ctx).run

    expect(checker.ok?).to be(true)
    expect(checker.checked).to eq(2)
    expect(checker.exit_code).to eq(0)
  end

  it "reports the file and the field of a mutated record" do
    name = seed("ISO 9001:2015")
    path = File.join(ctx.store.dir, "#{name}.yaml")
    # A field whose value the model will not write back: an integer where the
    # model holds a string.
    File.write(path, File.read(path, encoding: "UTF-8").sub(/^docnumber: '9001'/, "docnumber: 9001"))

    checker = described_class.new(adapter, ctx).run

    expect(checker.ok?).to be(false)
    expect(checker.exit_code).to eq(1)
    failure = checker.failures.first
    expect(failure.file).to eq("data/#{name}.yaml")
    expect(failure.field).to eq(:docnumber)
    expect(log_io.string).to include("docnumber", "round-trip mismatch")
  end

  it "reports a record with no primary docidentifier" do
    name = seed("ISO 9001:2015")
    path = File.join(ctx.store.dir, "#{name}.yaml")
    File.write(path, File.read(path, encoding: "UTF-8").sub("  primary: true\n", ""))

    checker = described_class.new(adapter, ctx).run

    expect(checker.failures.first.field).to eq(:docidentifier)
    expect(checker.failures.first.message).to include("no primary docidentifier")
  end

  it "reports a record that does not parse at all, and keeps checking the rest" do
    seed("ISO 9001:2015")
    FileUtils.mkdir_p(ctx.store.dir)
    File.write(File.join(ctx.store.dir, "broken.yaml"), "---\n\tnot: [yaml\n")

    checker = described_class.new(adapter, ctx).run

    expect(checker.checked).to eq(2)
    expect(checker.ok?).to be(false)
    expect(checker.failures.map(&:file)).to include("data/broken.yaml")
  end

  it "checks only the glob it is given" do
    seed("ISO 9001:2015")
    seed("ISO 14001:2015")

    checker = described_class.new(adapter, ctx,
                                  glob: File.join(ctx.store.dir, "iso-9001-2015.yaml")).run

    expect(checker.checked).to eq(1)
  end
end

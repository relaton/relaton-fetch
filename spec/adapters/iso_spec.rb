# frozen_string_literal: true

# The flavor's fetcher, which the adapter requires inside `#fetch` (relaton
# lazy-loads it). Naming the constant in a spec loads it the same way.
require "relaton/iso/data_fetcher"

RSpec.describe Relaton::Fetch::Adapters::Iso do
  include_context "a passthrough source"

  # The fixture corpus is the published corpus's own serialization, copied from
  # relaton-data-iso: a plain standard, two joint ISO/CIE standards (one of them
  # the record the designation overlay amends — kept here as the feed writes it,
  # without its CIE designation), a joint ISO/IEC standard and an amendment.
  # Every published designation parses, so the corpus holds no "reported, never
  # dropped" case; the pubid smoke test that guards the crawl is spec'd on its
  # own below.
  let(:adapter_class) { described_class }
  let(:flavor_fetcher) { Relaton::Iso::DataFetcher }
  let(:token) { "ghp_#{'x' * 36}" }

  let(:written_ids) do
    [
      "ISO 1:2002",
      "ISO 10526:2007",
      "ISO 11664-1:2007",
      "ISO 9001:2015",
      "ISO 9001:2015/Amd 1:2024",
      "ISO/IEC 27001:2022",
    ]
  end
  let(:unparseable_id) { nil }
  # The reporting token is a declared positional: every crawl here carries one,
  # and not one example may let it reach a log line or the report.
  let(:crawl_options) { { positionals: { "GITHUB_TOKEN" => token } } }

  # The legacy rows the repository published for these records, pinned verbatim:
  # they are **pubid-v1 hashes**, which this process cannot derive (pubid v1's
  # constants collide with the v2 ones the gem runs on), so the shared examples
  # read the expected ids from here instead of deriving them through
  # `#legacy_row_id_for`.
  let(:published_legacy_rows) do
    YAML.safe_load_file(File.join(fixture_dir, "legacy-index.yml"),
                        permitted_classes: [Symbol, Date, Time])
  end

  # The pubid-v1 child the adapter spawns. A spec cannot install pubid v1 beside
  # pubid v2, so the child is a real process that reproduces what the
  # repository's `build_index_v1.rb` publishes for this corpus: the pinned
  # rows, for the records the run actually produced (the script indexes
  # `data/**` and `static/**` off the disk).
  let(:legacy_script) do
    rows = File.join(fixture_dir, "legacy-index.yml")
    File.join(output_root, described_class::LEGACY_SCRIPT).tap do |path|
      File.write(path, <<~RUBY)
        require "yaml"
        rows = YAML.safe_load_file(#{rows.inspect}, permitted_classes: [Symbol, Date, Time])
        rows = rows.select { |row| File.exist?(row[:file]) }
        File.write(#{described_class::LEGACY_INDEX.inspect}, YAML.dump(rows))
      RUBY
    end
  end

  let(:static_dir) { File.expand_path("../fixtures/iso/static", __dir__) }
  let(:static_record) { File.basename(Dir[File.join(static_dir, "*.yaml")].first) }

  # The pinned rows of the crawled records — what the child publishes for a run
  # that produced no static tree (the shared examples' `expected_legacy_row_ids`
  # is answered the same way, inside the group).
  def data_legacy_row_ids
    published_legacy_rows.select { |row| row[:file].start_with?("data/") }.map { |row| row[:id] }
  end

  def seed_static
    FileUtils.mkdir_p(File.join(output_root, "static"))
    FileUtils.cp(Dir[File.join(static_dir, "*.yaml")], File.join(output_root, "static"))
  end

  def seed_overlay
    FileUtils.cp(File.join(fixture_dir, "joint-identifiers.yaml"), output_root)
  end

  it_behaves_like "a relaton-fetch adapter"
  it_behaves_like "a relaton-fetch crawl pipeline" do
    # The child has to exist before a run derives the legacy index. It is a file
    # in the output root, which is where the repository carries it — so it is
    # created for every example except the dry run, which writes nothing at all
    # and whose shared example asserts the tree is still empty.
    before do |example|
      legacy_script unless example.example_group.description == "--dry-run"
    end

    # The legacy rows are the child's, not this process's: see
    # `published_legacy_rows` above. The shared examples crawl without the
    # static tree, so the child publishes the data rows only; the static
    # record's row is covered by the static-tree example below.
    def expected_legacy_row_ids
      published_legacy_rows.select { |row| row[:file].start_with?("data/") }.map { |row| row[:id] }
    end
  end

  describe "its declarations" do
    it "is a passthrough over the ISO Open Data feed" do
      expect(adapter_class.settings[:mode]).to eq(:passthrough)
      expect(adapter_class.settings[:sources]).to eq(%w[iso-open-data])
    end

    it "wraps the ISO flavor's model and pubid grammar" do
      expect(adapter_class.resolved_item_class).to eq(Relaton::Iso::Item)
      expect(adapter_class.pubid_class).to eq(::Pubid::Iso::Identifier)
      expect(adapter_class.settings[:default_prefix]).to eq("ISO")
    end

    it "never prunes, exactly as the repository's crawler never does" do
      expect(adapter_class.settings[:prune]).to eq(:none)
      expect(adapter_class.prune?).to be(false)
    end

    it "declares the two positional arguments, the token a shaped secret" do
      source, token = adapter_class.settings[:positionals]
      expect(source).to include(name: "SOURCE", secret: false, required: false)
      expect("iso-open-data-all").to match(source[:match])
      expect("ghp_x").not_to match(source[:match])
      expect(token).to include(name: "GITHUB_TOKEN", secret: true)
    end

    it "stages the feed's Last-Modified cursor" do
      expect(adapter_class.settings[:commit_paths]).to eq(%w[last_modified.txt])
    end
  end

  describe "#prepare" do
    let(:adapter) { adapter_class.new }

    it "passes while pubid parses the sample designations" do
      expect { adapter.prepare(build_context(adapter, crawl_options)) }.not_to raise_error
    end

    it "refuses the crawl, before anything is wiped, when pubid cannot parse" do
      # relaton-data-iso#42: a missing parser made every id "unparseable", the
      # fetch wiped data/ and the index came out empty.
      stub_const("Relaton::Fetch::Adapters::Iso::PUBID_SAMPLES", ["NOT AN ISO DESIGNATION"])

      expect { adapter.prepare(build_context(adapter, crawl_options)) }
        .to raise_error(Relaton::Fetch::Errors::ValidationError, /pubid cannot parse/)
    end

    it "hands the fetcher its reporting token through the environment, never the log" do
      previous = ENV["GITHUB_TOKEN"]
      adapter.prepare(build_context(adapter, crawl_options))

      expect(ENV["GITHUB_TOKEN"]).to eq(token)
      expect(log_io.string).not_to include(token)
    ensure
      ENV["GITHUB_TOKEN"] = previous
    end
  end

  describe "#fetch" do
    let(:adapter) { adapter_class.new }

    it "hands the fetcher the declared source and no prune, exactly as crawler.rb does" do
      ctx = build_context(adapter, crawl_options)
      record = adapter.enumerate(ctx).first

      adapter.fetch(record, ctx)

      expect(source_calls.first.source).to eq("iso-open-data")
      expect(source_calls.first.opts).to include(prune: false, format: "yaml")
      expect(source_calls.first.output).to eq(File.join(output_root, "data"))
    end

    it "hands it the forced renewal the SOURCE positional names" do
      ctx = build_context(adapter, positionals: { "SOURCE" => "iso-open-data-all", "GITHUB_TOKEN" => token })
      record = adapter.enumerate(ctx).first

      adapter.fetch(record, ctx)

      expect(source_calls.first.source).to eq("iso-open-data-all")
    end
  end

  describe "#after_crawl — the joint-identifier overlay" do
    let(:adapter) { adapter_class.new }

    def ctx_with_records
      ctx = build_context(adapter, crawl_options)
      FileUtils.mkdir_p(ctx.store.dir)
      source_records.each do |path|
        File.write(File.join(ctx.store.dir, File.basename(path)),
                   File.read(path, encoding: "UTF-8"), encoding: "UTF-8")
      end
      seed_overlay
      ctx
    end

    def docids_of(ctx, name)
      item = Relaton::Iso::Item.from_yaml(File.read(File.join(ctx.store.dir, name), encoding: "UTF-8"))
      item.docidentifier.map { |did| [did.content, did.type, did.primary] }
    end

    it "appends the joint CIE designation the feed does not carry, and stages the record" do
      ctx = ctx_with_records

      adapter.after_crawl(ctx)

      expect(docids_of(ctx, "iso-10526-2007.yaml"))
        .to include(["CIE S 014-2/E:2006", "CIE", true])
      expect(ctx.staged_paths).to include(File.join(ctx.store.dir, "iso-10526-2007.yaml"))
    end

    it "re-applies the overlay to a record that already carries the designation" do
      ctx = ctx_with_records
      # The crawl skipped (the feed unchanged): the record on disk is the one the
      # last rebuild wrote, overlay and all.
      expect(docids_of(ctx, "iso-11664-1-2007.yaml")).to include(["CIE S 014-1/E:2006", "CIE", true])

      adapter.after_crawl(ctx)

      expect(docids_of(ctx, "iso-11664-1-2007.yaml").count { |did| did[0].start_with?("CIE ") }).to eq(1)
      expect(docids_of(ctx, "iso-11664-1-2007.yaml")).to include(["CIE S 014-1/E:2006", "CIE", true])
    end

    it "leaves a record the overlay does not name alone" do
      ctx = ctx_with_records
      before = File.read(File.join(ctx.store.dir, "iso-9001-2015.yaml"), encoding: "UTF-8")

      adapter.after_crawl(ctx)

      expect(File.read(File.join(ctx.store.dir, "iso-9001-2015.yaml"), encoding: "UTF-8")).to eq(before)
      expect(ctx.staged_paths).not_to include(File.join(ctx.store.dir, "iso-9001-2015.yaml"))
    end

    it "is a no-op without the overlay file, and rewrites nothing on a dry run" do
      ctx = build_context(adapter, crawl_options)
      FileUtils.mkdir_p(ctx.store.dir)
      path = File.join(ctx.store.dir, "iso-10526-2007.yaml")
      File.write(path, File.read(source_records.first, encoding: "UTF-8"), encoding: "UTF-8")

      expect { adapter.after_crawl(ctx) }.not_to raise_error
      ctx.options.dry_run = true
      seed_overlay
      expect { adapter.after_crawl(ctx) }.not_to raise_error
      expect(ctx.staged_paths).to be_empty
    end

    it "puts the reporting token back after the crawl" do
      ctx = build_context(adapter, crawl_options)
      previous = ENV["GITHUB_TOKEN"]
      adapter.prepare(ctx)
      adapter.after_crawl(ctx)

      expect(ENV["GITHUB_TOKEN"]).to eq(previous)
    ensure
      ENV["GITHUB_TOKEN"] = previous
    end
  end

  describe "#derive_v1_rows" do
    let(:adapter) { adapter_class.new }

    def seed_records(ctx)
      FileUtils.mkdir_p(ctx.store.dir)
      source_records.each do |path|
        File.write(File.join(ctx.store.dir, File.basename(path)),
                   File.read(path, encoding: "UTF-8"), encoding: "UTF-8")
      end
    end

    it "runs the repository's legacy builder as a child process, from the output root" do
      legacy_script
      ctx = build_context(adapter, crawl_options)
      seed_records(ctx)
      record = adapter.enumerate(ctx).first
      adapter.fetch(record, ctx)

      rows = adapter.derive_v1_rows(ctx)

      expect(rows.map(&:last)).to contain_exactly(*source_records.map do |path|
        "data/#{File.basename(path)}"
      end)
      expect(rows.map(&:first)).to eq(data_legacy_row_ids)
      expect(log_io.string).to include("build_index_v1.rb")
    end

    it "declines on a skipped crawl, leaving the committed index-v1 untouched" do
      legacy_script
      ctx = build_context(adapter, crawl_options)
      committed = File.join(output_root, "index-v1.yaml")
      File.write(committed, "---\n- :id: PUBLISHED ROW\n  :file: data/published.yaml\n")
      stand_in_for(flavor_fetcher, source_records, answers: false)
      record = adapter.enumerate(ctx).first
      adapter.fetch(record, ctx)

      expect(adapter.derive_v1_rows(ctx)).to be_nil

      adapter_class.new.run(ctx)
      expect(File.read(committed)).to eq("---\n- :id: PUBLISHED ROW\n  :file: data/published.yaml\n")
      expect(log_io.string).to include("declined")
    end

    it "declines when the child wrote no row, so no legacy index is published" do
      legacy_script
      File.write(legacy_script, "")
      ctx = build_context(adapter, crawl_options)

      expect(adapter.derive_v1_rows(ctx)).to be_nil

      expect(File.exist?(File.join(output_root, "index-v1.yaml"))).to be(false)
    end

    it "fails the index build when the child fails" do
      File.write(legacy_script, "abort 'pubid v1 is not installed'\n")
      ctx = build_context(adapter, crawl_options)
      record = adapter.enumerate(ctx).first
      adapter.fetch(record, ctx)

      expect { adapter.derive_v1_rows(ctx) }.to raise_error(Relaton::Fetch::Errors::Error)
    end
  end

  describe "the static tree" do
    it "indexes the hand-kept record beside the crawled ones, and the legacy index too" do
      legacy_script
      seed_static

      adapter_class.new.run(build_context(adapter_class.new, crawl_options))

      rows = YAML.safe_load_file(File.join(output_root, "index-v2.yaml"),
                                 permitted_classes: [Date, Symbol])
      expect(rows.map { |row| row[:file] }).to include("static/#{static_record}")
      expect(JSON.parse(File.read(File.join(output_root, "index-v2.release.json")))["count"])
        .to eq(7)
      v1 = YAML.safe_load_file(File.join(output_root, "index-v1.yaml"),
                               permitted_classes: [Date, Symbol])
      expect(v1.map { |row| row[:file] }).to include("static/#{static_record}")
      # The rewrite is byte-identical to what the child wrote: one writer for
      # the index's shape, the pipeline's.
      expect(File.read(File.join(output_root, "index-v1.yaml"), encoding: "UTF-8"))
        .to eq(File.read(File.join(fixture_dir, "legacy-index.yml"), encoding: "UTF-8"))
    end
  end

  describe "the cursor file" do
    # The legacy child, which a run that rebuilt spawns: it has to be there for
    # the run to reach the stage list.
    before { legacy_script }

    it "is listed in the stage file when the fetch wrote it" do
      File.write(File.join(output_root, "last_modified.txt"), "Wed, 09 Dec 2026 00:41:56 GMT")

      adapter_class.new.run(build_context(adapter_class.new, crawl_options))

      staged = File.readlines(File.join(output_root, ".relaton-fetch-stage.txt")).map(&:strip)
      expect(staged).to include("last_modified.txt")
    end

    it "is left out of the stage file when the crawl was a no-op" do
      adapter_class.new.run(build_context(adapter_class.new, crawl_options))

      staged = File.readlines(File.join(output_root, ".relaton-fetch-stage.txt")).map(&:strip)
      expect(staged).not_to include("last_modified.txt")
    end
  end

  describe "the reporting token" do
    it "never reaches a log line or the crawl report" do
      legacy_script
      ctx = build_context(adapter_class.new, crawl_options)
      adapter_class.new.run(ctx)

      expect(log_io.string).not_to include(token)
      expect(File.read(File.join(output_root, "crawl-report.json"))).not_to include(token)
      expect(File.read(File.join(output_root, "provenance.json"))).not_to include(token)
    end
  end
end

# frozen_string_literal: true

# The flavor's fetcher, which the adapter requires inside `#fetch` (relaton
# lazy-loads it). Naming the constant in a spec loads it the same way.
require "relaton/eu/data_fetcher"

RSpec.describe Relaton::Fetch::Adapters::Eu do
  include_context "a passthrough source"

  # The fixture corpus is the published corpus's own serialization, copied from
  # relaton-data-eu: three regulations (one a `Regulation (EU)`, one a delegated
  # act), a decision and two directives (one an implementing act) — the three act
  # types CELLAR sector 3 covers, with and without an ELI type subtype. The
  # fixture the repository's own specs keep is the first, a copy of the relaton
  # gem's `spec/eu/fixtures/data/` (titles in 24 languages). Every published
  # designation parses, so the corpus holds no "reported, never dropped" case.
  let(:adapter_class) { described_class }
  let(:flavor_fetcher) { Relaton::Eu::DataFetcher }

  let(:written_ids) do
    [
      "EU Regulation 1227/2011",
      "EU Regulation 2022/1",
      "EU Regulation 2022/2554",
      "EU Decision 1025/2013",
      "EU Directive 2012/1",
      "EU Directive 2014/53",
    ]
  end
  let(:unparseable_id) { nil }
  # The shared examples crawl the full source explicitly: an argument-less run
  # picks its source by the calendar, which is spec'd on its own below.
  let(:crawl_options) { { positionals: { "MODE" => "full" } } }

  # The rows the repository published for these records, pinned verbatim: the
  # index a rebuild writes is byte-compatible with them — same keys, same key
  # order — which is what the subtype examples below hold it to.
  let(:published_rows) do
    YAML.safe_load_file(File.join(fixture_dir, "published-rows.yml"),
                        permitted_classes: [Symbol, Date, Time])
  end

  def since_file
    File.join(output_root, described_class::SINCE_FILE)
  end

  # The argument-less rule is a date, so the examples fix the clock.
  def at_midmonth
    allow(Time).to receive(:now).and_return(Time.utc(2026, 12, 25, 14, 37))
  end

  def at_first_of_month
    allow(Time).to receive(:now).and_return(Time.utc(2026, 12, 1, 14, 37))
  end

  it_behaves_like "a relaton-fetch adapter"
  it_behaves_like "a relaton-fetch crawl pipeline"

  describe "its declarations" do
    it "is a passthrough over the CELLAR full crawl" do
      expect(adapter_class.settings[:mode]).to eq(:passthrough)
      expect(adapter_class.settings[:sources]).to eq(%w[eu-cellar])
    end

    it "wraps the plain Bib model and the EU pubid grammar" do
      # EU items are `Relaton::Bib::ItemData`: the flavor has no Item of its own.
      expect(adapter_class.resolved_item_class).to eq(Relaton::Bib::Item)
      expect(adapter_class.pubid_class).to eq(::Pubid::Eu::Identifier)
      expect(adapter_class.settings[:default_prefix]).to eq("EU")
    end

    it "lets the fetcher prune a full run, and publishes no legacy index" do
      expect(adapter_class.settings[:prune]).to eq(:guard)
      expect(adapter_class.prune?).to be(true)
      expect(adapter_class.settings[:derives_v1]).to be(false)
    end

    it "declares the mode positional and the cursor file" do
      expect(adapter_class.settings[:positionals].map { |entry| entry[:name] }).to eq(["MODE"])
      expect(adapter_class.settings[:commit_paths]).to eq(%w[cellar-since.txt])
    end
  end

  describe "the source it picks" do
    let(:adapter) { adapter_class.new }

    def fetch_with(mode)
      ctx = build_context(adapter, positionals: mode && { "MODE" => mode })
      record = adapter.enumerate(ctx).first
      adapter.fetch(record, ctx)
      source_calls.last
    end

    it "is the full crawl, with prune, when the argument says full" do
      call = fetch_with("full")

      expect(call.source).to eq("eu-cellar")
      expect(call.opts).to include(prune: true, format: "yaml")
    end

    it "is the updates crawl, without prune whatever --prune says, when the argument says updates" do
      call = fetch_with("updates")

      expect(call.source).to eq("eu-cellar-updates")
      expect(call.opts).to include(prune: false)
    end

    it "follows --no-prune through on a full run" do
      ctx = build_context(adapter, prune: false, positionals: { "MODE" => "full" })
      record = adapter.enumerate(ctx).first

      adapter.fetch(record, ctx)

      expect(source_calls.first.opts).to include(prune: false)
    end

    it "refuses a mode it does not know, as the repository's crawler aborts" do
      expect { fetch_with("everything") }
        .to raise_error(Relaton::Fetch::Errors::ValidationError, /unknown EU crawl mode/)
    end

    describe "with no argument — the daily cron's command line" do
      it "is a full crawl when the repository has no cellar-since.txt yet" do
        at_midmonth

        expect(fetch_with(nil).source).to eq("eu-cellar")
      end

      it "is a full crawl on the first day of the month (UTC)" do
        at_first_of_month
        File.write(since_file, "2026-11-30T14:37:00Z\n")

        expect(fetch_with(nil).source).to eq("eu-cellar")
      end

      it "is an update run on every other day of the month" do
        at_midmonth
        File.write(since_file, "2026-12-24T14:37:00Z\n")

        call = fetch_with(nil)

        expect(call.source).to eq("eu-cellar-updates")
        expect(call.opts).to include(prune: false)
      end

      it "is still the full crawl after the fetch wrote the cursor" do
        # The decision is made once per run: a full run that writes cellar-since.txt
        # must not read itself back as an update run before it has pruned.
        at_midmonth
        ctx = build_context(adapter)
        adapter.prepare(ctx)
        record = adapter.enumerate(ctx).first
        File.write(since_file, "2026-12-25T14:37:00Z\n")

        adapter.fetch(record, ctx)

        expect(source_calls.last.source).to eq("eu-cellar")
      end
    end
  end

  describe "#prepare" do
    let(:adapter) { adapter_class.new }

    def seed_indexes
      File.write(File.join(output_root, "index-v2.yaml"), "---\n- :id: STALE\n  :file: data/stale.yaml\n")
      File.write(File.join(output_root, "index-v2.zip"), "stale")
      File.write(File.join(output_root, "index-v1.yaml"), "---\n- :id: PUBLISHED ROW\n  :file: data/frozen.yaml\n")
    end

    it "removes the index files of a full run — and no legacy index, and no record" do
      seed_indexes
      FileUtils.mkdir_p(File.join(output_root, "data"))
      File.write(File.join(output_root, "data", "act.yaml"), "id: act\n")

      adapter.prepare(build_context(adapter, crawl_options))

      expect(File.exist?(File.join(output_root, "index-v2.yaml"))).to be(false)
      expect(File.exist?(File.join(output_root, "index-v2.zip"))).to be(false)
      expect(File.exist?(File.join(output_root, "index-v1.yaml"))).to be(true)
      expect(File.exist?(File.join(output_root, "data", "act.yaml"))).to be(true)
    end

    it "keeps the index of an update run, which adds the changed acts to it" do
      seed_indexes

      adapter.prepare(build_context(adapter, positionals: { "MODE" => "updates" }))

      expect(File.exist?(File.join(output_root, "index-v2.yaml"))).to be(true)
    end

    it "deletes nothing on a dry run" do
      seed_indexes
      ctx = build_context(adapter, crawl_options.merge(dry_run: true))

      adapter.prepare(ctx)

      expect(File.exist?(File.join(output_root, "index-v2.yaml"))).to be(true)
    end
  end

  describe "#index_pubid — the ELI type subtype the designation does not print" do
    let(:adapter) { adapter_class.new }

    def item_named(name)
      Relaton::Bib::Item.from_yaml(File.read(File.join(fixture_dir, "records", name), encoding: "UTF-8"))
    end

    # The row the index carries for one record, as the file spells it.
    def index_rows
      YAML.safe_load_file(File.join(output_root, "index-v2.yaml"),
                          permitted_classes: [Date, Symbol])
    end

    it "keys an implementing act on its printed designation, with the subtype" do
      item = item_named("eu-directive-2012-1.yaml")
      printed = item.docidentifier.find(&:primary).content

      key = adapter.index_pubid(adapter.parse_pubid(printed), item)

      expect(key.to_s).to eq("EU Directive 2012/1")
      expect(key.subtype).to eq("impl")
      expect(key.to_hash).to eq(published_rows.find { |row| row[:file] == "data/eu-directive-2012-1.yaml" }[:id])
    end

    it "keys a delegated act the same way, and a plain act unchanged" do
      delegated = item_named("eu-regulation-2022-1.yaml")
      plain = item_named("eu-regulation-1227-2011.yaml")

      expect(adapter.index_pubid(adapter.parse_pubid("EU Regulation 2022/1"), delegated).subtype).to eq("del")
      expect(adapter.index_pubid(adapter.parse_pubid("EU Regulation 1227/2011"), plain).subtype).to be_nil
    end

    it "reads the subtype off the record's own ELI, the one the flavor's parser wrote" do
      item = item_named("eu-directive-2012-1.yaml")
      eli = item.docidentifier.find { |docid| docid.type.to_s == "ELI" }

      expect(eli.content).to eq("http://data.europa.eu/eli/dir_impl/2012/1/oj")
      # The same reader the parser keyed the record with.
      expect(adapter.class.pubid_class.parse(eli.content).subtype).to eq("impl")
    end

    it "leaves the printed designation alone where the record states no subtype" do
      item = item_named("eu-decision-1025-2013.yaml")
      item.docidentifier.delete_if { |docid| docid.type.to_s == "ELI" }

      key = adapter.index_pubid(adapter.parse_pubid("EU Decision 1025/2013"), item)

      expect(key.to_hash).to eq("number_first" => true, "_type" => "pubid:eu:decision",
                                "number" => "1025", "year" => "2013")
    end

    it "keeps the key when the record's ELI is one pubid cannot read" do
      item = item_named("eu-regulation-1227-2011.yaml")
      item.docidentifier.find { |docid| docid.type.to_s == "ELI" }.content =
        "http://data.europa.eu/eli/reg_unknown/2011/1227/oj"

      key = adapter.index_pubid(adapter.parse_pubid("EU Regulation 1227/2011"), item)

      expect(key.to_hash).to eq(published_rows.find { |row| row[:file] == "data/eu-regulation-1227-2011.yaml" }[:id])
    end

    it "publishes every row in the shape the repository published it, subtype included" do
      adapter_class.new.run(build_context(adapter_class.new, crawl_options))

      # Row for row, as the file spells each one — keys and key order both: the
      # published index is the byte-compatible shape, its own row order the
      # pipeline's (which a rebuild re-derives from the corpus).
      expect(index_rows.to_h { |row| [row[:file], row[:id].to_yaml] })
        .to eq(published_rows.to_h { |row| [row[:file], row[:id].to_yaml] })
      expect(JSON.parse(File.read(File.join(output_root, "index-v2.release.json")))["count"])
        .to eq(published_rows.size)
    end
  end

  describe "#complete?" do
    let(:adapter) { adapter_class.new }

    it "is false on an update run: the run saw the changed works, not the catalogue" do
      ctx = build_context(adapter, positionals: { "MODE" => "updates" })
      adapter.prepare(ctx)

      expect(adapter.complete?(ctx)).to be(false)
    end

    it "is the pipeline's own answer on a full run" do
      ctx = build_context(adapter, crawl_options)
      adapter.prepare(ctx)
      expect(adapter.complete?(ctx)).to be(true)

      ctx.options.limit = 1
      expect(adapter.complete?(ctx)).to be(false)
    end
  end

  describe "the cursor file" do
    it "is listed in the stage file when the fetch wrote it" do
      File.write(since_file, "2026-12-25T14:37:00Z\n")

      adapter_class.new.run(build_context(adapter_class.new, crawl_options))

      staged = File.readlines(File.join(output_root, ".relaton-fetch-stage.txt")).map(&:strip)
      expect(staged).to include("cellar-since.txt")
    end

    it "is left out of the stage file when the crawl wrote none" do
      adapter_class.new.run(build_context(adapter_class.new, crawl_options))

      staged = File.readlines(File.join(output_root, ".relaton-fetch-stage.txt")).map(&:strip)
      expect(staged).not_to include("cellar-since.txt")
    end
  end
end

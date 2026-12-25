# frozen_string_literal: true

# The flavor's fetcher, which the adapter requires inside `#fetch` (relaton
# lazy-loads it). Naming the constant in a spec loads it the same way.
require "relaton/plateau/data_fetcher"

RSpec.describe Relaton::Fetch::Adapters::Plateau do
  include_context "a passthrough source"

  # The fixture corpus is the published corpus's own serialization, copied from
  # relaton-data-plateau: a handbook in its main volume, one in main + appendix
  # (two documents of one edition, which the volume label keeps apart), two plain
  # editions and two technical reports — every shape the corpus has. Every
  # published designation parses, so the corpus holds no "reported, never dropped"
  # case.
  let(:adapter_class) { described_class }
  let(:flavor_fetcher) { Relaton::Plateau::DataFetcher }

  let(:written_ids) do
    [
      "PLATEAU Handbook #00 第5.0版 本編",
      "PLATEAU Handbook #00 第6.0版 本編＋付録",
      "PLATEAU Handbook #01 第1.0版",
      "PLATEAU Handbook #02 第1.0版",
      "PLATEAU Technical Report #01",
      "PLATEAU Technical Report #100",
    ]
  end
  let(:unparseable_id) { nil }
  let(:crawl_options) { {} }

  # The rows the repository published for these records, pinned verbatim.
  let(:published_legacy_rows) do
    YAML.safe_load_file(File.join(fixture_dir, "legacy-index.yml"),
                        permitted_classes: [Symbol, Date, Time])
  end

  # The stand-in serves both sources the whole corpus, so the second source
  # rewrites what the first wrote: the run counts the writes (twelve) while the
  # tree holds one copy of each record (six) — which is exactly the shape that
  # makes "prune once, after both" the only sane rule.

  it_behaves_like "a relaton-fetch adapter"
  it_behaves_like "a relaton-fetch crawl pipeline"

  describe "its declarations" do
    it "is a passthrough over the two MLIT libraries" do
      expect(adapter_class.settings[:mode]).to eq(:passthrough)
      expect(adapter_class.settings[:sources])
        .to eq(%w[plateau-handbooks plateau-technical-reports])
    end

    it "wraps the PLATEAU flavor's model and pubid grammar" do
      expect(adapter_class.resolved_item_class).to eq(Relaton::Plateau::Item)
      expect(adapter_class.pubid_class).to eq(::Pubid::Plateau::Identifier)
      expect(adapter_class.settings[:default_prefix]).to eq("PLATEAU")
    end

    it "prunes once, after both sources" do
      expect(adapter_class.settings[:prune_unwritten]).to be(true)
      expect(adapter_class.settings[:prune]).to eq(:guard)
    end
  end

  describe "#fetch" do
    let(:adapter) { adapter_class.new }
    let(:ctx) { build_context(adapter) }

    it "hands each library its own source name" do
      adapter.enumerate(ctx).each { |record| adapter.fetch(record, ctx) }

      expect(source_calls.map(&:source))
        .to eq(%w[plateau-handbooks plateau-technical-reports])
    end

    it "hands neither source a prune: the pipeline prunes once, after both" do
      record = adapter.enumerate(ctx).first

      adapter.fetch(record, ctx)

      # The repository drives ONE fetcher instance and calls `prune_unwritten` once
      # for exactly this reason: a fetcher told to prune per source would delete
      # every record the sources after it have not written yet.
      expect(source_calls.first.opts).to include(prune: false)
    end
  end

  describe "pruning" do
    def seed(name)
      FileUtils.mkdir_p(File.join(output_root, "data"))
      File.write(File.join(output_root, "data", "#{name}.yaml"), "id: stale\n")
    end

    it "deletes what neither source wrote, once, after both" do
      adapter_class.new.run(build_context(adapter_class.new))
      seed("plateau-handbook-99-90")

      ctx = build_context(adapter_class.new, force: true)
      adapter_class.new.run(ctx)

      expect(File.exist?(File.join(output_root, "data", "plateau-handbook-99-90.yaml")))
        .to be(false)
      expect(ctx.telemetry.count(:records_pruned)).to eq(1)
      expect(YAML.safe_load_file(File.join(output_root, "tombstones.yaml")))
        .to include(a_hash_including("file" => "data/plateau-handbook-99-90.yaml"))
    end

    it "refuses to delete more than a tenth of the tree without --force" do
      adapter_class.new.run(build_context(adapter_class.new))
      seed("plateau-handbook-99-90")
      seed("plateau-handbook-99-91")

      ctx = build_context(adapter_class.new)
      adapter_class.new.run(ctx)

      expect(ctx.telemetry.count(:prune_refused)).to eq(1)
      expect(log_io.string).to include("prune refused")
      expect(File.exist?(File.join(output_root, "data", "plateau-handbook-99-90.yaml")))
        .to be(true)
    end

    it "prunes nothing after a partial crawl" do
      adapter_class.new.run(build_context(adapter_class.new))
      seed("plateau-handbook-99-90")

      adapter_class.new.run(build_context(adapter_class.new, limit: 1))

      expect(File.exist?(File.join(output_root, "data", "plateau-handbook-99-90.yaml")))
        .to be(true)
    end

    it "prunes nothing at all under --no-prune, whose promise is \"never deletes\"" do
      adapter_class.new.run(build_context(adapter_class.new))
      seed("plateau-handbook-99-90")

      ctx = build_context(adapter_class.new, prune: false)
      adapter_class.new.run(ctx)

      expect(File.exist?(File.join(output_root, "data", "plateau-handbook-99-90.yaml")))
        .to be(true)
      expect(ctx.telemetry.count(:records_pruned)).to eq(0)
    end
  end

  describe "#derive_v1_rows" do
    let(:adapter) { adapter_class.new }

    it "derives one legacy row per structured row, in the published plain-string form" do
      adapter_class.new.run(build_context(adapter_class.new))
      ctx = build_context(adapter)

      rows = adapter.derive_v1_rows(ctx)

      expect(rows).to contain_exactly(*published_legacy_rows.map { |row| [row[:id], row[:file]] })
    end

    it "keeps the volume label apart, which is two documents of one edition" do
      adapter_class.new.run(build_context(adapter_class.new))

      rows = YAML.safe_load_file(File.join(output_root, "index-v1.yaml"),
                                 permitted_classes: [Date, Symbol])

      ids = rows.map { |row| row[:id] }
      expect(ids).to include("PLATEAU Handbook #00 5.0 本編")
      expect(ids).to include("PLATEAU Handbook #00 6.0 本編＋付録")
    end

    it "declines when there is no structured index to derive from" do
      expect(adapter.derive_v1_rows(build_context(adapter))).to be_nil
    end
  end

  describe "#legacy_row_id_for" do
    let(:adapter) { adapter_class.new }

    it "maps every shape the corpus has" do
      expect(adapter.legacy_row_id_for("PLATEAU Handbook #00 第5.0版 本編"))
        .to eq("PLATEAU Handbook #00 5.0 本編")
      expect(adapter.legacy_row_id_for("PLATEAU Handbook #00 第6.0版 本編＋付録"))
        .to eq("PLATEAU Handbook #00 6.0 本編＋付録")
      expect(adapter.legacy_row_id_for("PLATEAU Handbook #01 第1.0版"))
        .to eq("PLATEAU Handbook #01 1.0")
      expect(adapter.legacy_row_id_for("PLATEAU Technical Report #01"))
        .to eq("PLATEAU Technical Report #01 1.0")
    end

    it "gives a technical report the edition its canonical form omits" do
      expect(adapter.legacy_row_id_for("PLATEAU Technical Report #101"))
        .to eq("PLATEAU Technical Report #101 1.0")
    end

    # The mapping's `else` — raise rather than leak canonical text into the
    # plain-string index — is unreachable through pubid today: the grammar accepts
    # only the four designations above (an annex-bearing form does not parse at
    # all), so there is no designation to hand it. It stays as the guard the
    # repository's own `legacy_latin` has, for the shape the corpus grows into.
  end

  describe "the index key" do
    it "is the parsed designation, volume included: the printed id says it all" do
      adapter_class.new.run(build_context(adapter_class.new))

      rows = YAML.safe_load_file(File.join(output_root, "index-v2.yaml"),
                                 permitted_classes: [Date, Symbol])
      volumes = rows.to_h { |row| [row[:file], row[:id]["volume"]] }
      expect(volumes["data/plateau-handbook-00-50-main.yaml"]).to eq("本編")
      expect(volumes["data/plateau-handbook-00-60-with-appendix.yaml"]).to eq("本編＋付録")
      expect(volumes["data/plateau-handbook-01-10.yaml"]).to be_nil
    end
  end

  describe "the index row order" do
    # relaton-data-plateau publishes a handbook's editions NEWEST FIRST — the
    # order MLIT lists them in, and the order the fetcher writes `index-v2` in.
    # Every edition of `#00` shares one pubid root number, so a rebuild that
    # sorted by pubid alone put edition 1.0 where the repository has always
    # answered 6.0: a first-match consumer of `#00` changed edition.
    let(:fetched_index) { File.join(fixture_dir, "fetched-index.yml") }
    let(:published_order) do
      YAML.safe_load_file(fetched_index, permitted_classes: [Date, Symbol]).map { |row| row[:file] }
    end

    it "keeps the order the fetcher wrote: the newest edition of a handbook first" do
      FileUtils.cp(fetched_index, File.join(output_root, "index-v2.yaml"))

      adapter_class.new.run(build_context(adapter_class.new))

      files = YAML.safe_load_file(File.join(output_root, "index-v2.yaml"),
                                  permitted_classes: [Date, Symbol]).map { |row| row[:file] }
      expect(files.select { |file| file.include?("plateau-handbook-00") }).to eq(
        %w[data/plateau-handbook-00-60-with-appendix.yaml data/plateau-handbook-00-50-main.yaml]
      )
      expect(files).to eq(published_order)
    end
  end
end

# frozen_string_literal: true

# The flavor's fetcher, which the adapter requires inside `#fetch` (relaton
# lazy-loads it). Naming the constant in a spec loads it the same way.
require "relaton/bipm/data_fetcher"

RSpec.describe Relaton::Fetch::Adapters::Bipm do
  include_context "an instance-API source"

  # The fixture corpus is the published corpus's own serialization, copied from
  # relaton-data-bipm: a CIPM decision and a CGPM resolution (committee
  # documents, keyed on their docnumber, each with a French docidentifier the
  # index deliberately leaves out), a CCAUV meeting, and a Metrologia article
  # and volume (no docnumber at all, keyed on their printed designation). The
  # one record that owns two index rows — the SI Brochure, merged from its E and
  # F RXL — is pinned under `alias/` and spec'd on its own: the shared crawl
  # examples count one row per record. The curated CIPM MRA document under
  # `static/` is pinned beside it, for `index_paths` and the legacy index.
  let(:adapter_class) { described_class }
  let(:flavor_fetcher) { Relaton::Bipm::DataFetcher }
  let(:records_dir) { File.join(fixture_dir, "records") }
  let(:outcomes_records) do
    %w[2001-90-1.yaml 1901-01.yaml 11.yaml].map { |name| File.join(records_dir, name) }
  end
  let(:metrologia_records) do
    %w[metrologia-1-1-1.yaml metrologia-9.yaml].map { |name| File.join(records_dir, name) }
  end
  # One fetcher instance, three `fetch(source)` calls: the stand-in serves each
  # checkout's own records. The brochure's record is the two-row one (above).
  let(:instance_sources) do
    {
      described_class::OUTCOMES => outcomes_records,
      described_class::BROCHURE => [],
      described_class::METROLOGIA => metrologia_records,
    }.then { |by_source| { "fetch" => by_source } }
  end
  let(:harvest_sequence) { described_class::SOURCES.map { "fetch" } }
  let(:source_records) { (outcomes_records + metrologia_records).sort }

  let(:written_ids) do
    [
      "CIPM DECN 90-1 (2001)",
      "CGPM RES 1 (1901)",
      "CCAUV 11st Meeting (2017)",
      "Metrologia 1 1 1",
      "Metrologia 9",
    ]
  end
  let(:unparseable_id) { nil }
  let(:token) { "ghp_#{'x' * 36}" }
  let(:crawl_options) { { positionals: { "RELATON_CI_PAT" => token } } }

  let(:alias_record) { File.join(fixture_dir, "alias", "si-brochure.yaml") }
  let(:static_record) { File.join(fixture_dir, "static", "cipm", "2005-06-v-4.yaml") }

  def checkout_path(source)
    File.join(output_root, source)
  end

  # The three checkouts, already in the output root — as a local rerun has
  # them, and as the repository's `.gitignore` guarantees CI has not. The clone
  # and the brochure build are `#prepare`'s and are spec'd on their own below,
  # against local repositories: the suite forbids the network.
  def seed_checkouts
    described_class::SOURCES.each { |source| FileUtils.mkdir_p(checkout_path(source)) }
  end

  # A local git repository standing in for one of the three upstreams, with the
  # files the adapter reads, on the branch the adapter clones.
  def local_repo(name, branch: "main", files: {})
    path = File.join(output_root, "upstream", name)
    FileUtils.mkdir_p(path)
    files.each do |rel, content|
      target = File.join(path, rel)
      FileUtils.mkdir_p(File.dirname(target))
      File.write(target, content)
    end
    system("git", "init", "-q", "-b", "main", path, out: File::NULL, err: File::NULL)
    system("git", "-C", path, "add", "-f", ".", out: File::NULL, err: File::NULL)
    system("git", "-C", path, "-c", "user.name=fixture", "-c", "user.email=fixture@example.invalid",
           "commit", "-q", "-m", "fixture", out: File::NULL, err: File::NULL)
    system("git", "-C", path, "branch", branch, out: File::NULL, err: File::NULL) if branch != "main"
    path
  end

  def load_item(path)
    Relaton::Bipm::Item.from_yaml(File.read(path, encoding: "UTF-8"))
  end

  def seed_records(ctx, *paths)
    FileUtils.mkdir_p(ctx.store.dir)
    paths.each { |path| File.write(File.join(ctx.store.dir, File.basename(path)), File.read(path, encoding: "UTF-8")) }
  end

  it_behaves_like "a relaton-fetch adapter"
  it_behaves_like "a relaton-fetch crawl pipeline" do
    before { seed_checkouts }
  end

  describe "its declarations" do
    it "is a passthrough that declares no sources: one fetcher instance, three fetches" do
      expect(adapter_class.settings[:mode]).to eq(:passthrough)
      expect(adapter_class.settings[:sources]).to be_empty
      expect(adapter_class::SOURCES).to eq(%w[bipm-data-outcomes bipm-si-brochure rawdata-bipm-metrologia])
    end

    it "wraps the BIPM flavor's model and pubid grammar" do
      expect(adapter_class.resolved_item_class).to eq(Relaton::Bipm::Item)
      expect(adapter_class.pubid_class).to eq(::Pubid::Bipm::Identifier)
      expect(adapter_class.settings[:default_prefix]).to eq("BIPM")
    end

    it "publishes both indexes and prunes the one tree once, behind the guard" do
      expect(adapter_class.settings[:index_name]).to eq("index-v2")
      expect(adapter_class.settings[:derives_v1]).to be(true)
      expect(adapter_class.settings[:prune]).to eq(:guard)
      expect(adapter_class.settings[:prune_unwritten]).to be(true)
      # Each fetch is the flavor's own `fetch(source)`: no `prune:` keyword
      # reaches it, and the pipeline prunes once, after all three.
      expect(adapter_class.prune? && !adapter_class.settings[:prune_unwritten]).to be(false)
    end

    it "declares one secret positional, shaped as a GitHub PAT, and no cursor file" do
      entry = adapter_class.settings[:positionals].first
      expect(entry).to include(name: "RELATON_CI_PAT", secret: true, required: false)
      expect("github_pat_abcdefghij").to match(entry[:match])
      expect("gho_abcdefghij").to match(entry[:match])
      expect("force").not_to match(entry[:match])
      # The repository commits no cursor: the checkouts are gitignored inputs.
      expect(adapter_class.settings[:commit_paths]).to be_empty
    end
  end

  describe "#prepare" do
    let(:adapter) { adapter_class.new }

    it "uses the three checkouts as they are, and clones and builds nothing" do
      seed_checkouts
      ctx = build_context(adapter, crawl_options)
      seed_records(ctx, source_records.first)

      adapter.prepare(ctx)

      expect(log_io.string).not_to include("cloning")
      expect(log_io.string).not_to include("bundle update")
      expect(ctx.store.paths.size).to eq(1)
    end

    it "clones nothing and touches nothing on a dry run" do
      ctx = build_context(adapter, crawl_options.merge(dry_run: true))

      adapter.prepare(ctx)

      expect(described_class::SOURCES.none? { |source| Dir.exist?(checkout_path(source)) }).to be(true)
      expect(log_io.string).not_to include("cloning")
    end

    it "clones the two public checkouts and the private one at its pinned branch, then builds the brochure" do
      repos = {
        described_class::OUTCOMES => local_repo("outcomes", files: { "cgpm/meetings-en/meeting-03.yml" => "a: 1\n" }),
        described_class::BROCHURE => local_repo(
          "brochure",
          files: {
            "Gemfile" => "source \"https://rubygems.org\"\n",
            "metanorma.yml" => <<~YAML,
              metanorma:
                source:
                  files:
                  - sources/collection.yml
                  - sources/si-brochure-en.adoc
            YAML
            "sources/collection.yml" => "manifest:\n  docref:\n  - file: si-brochure-fr.adoc\n",
            "sources/si-brochure-en.adoc" => "= x\n",
            "sources/si-brochure-fr.adoc" => "= y\n",
          },
        ),
        described_class::METROLOGIA => local_repo(
          "metrologia", branch: described_class::METROLOGIA_BRANCH,
                         files: { "data/2025-03-05T03_27_48_content/0026-1394/0026-1394_1/1_1/1_1_1/metv1i1p1.xml" => "<article/>\n" },
        ),
      }
      stub_const("Relaton::Fetch::Adapters::Bipm::SOURCE_URLS", repos)
      # The build script is the repository's metanorma workaround, run under the
      # clone's own Gemfile; here it stands in for the site build's output.
      stub_const("Relaton::Fetch::Adapters::Bipm::BUILD_SOURCE",
                 "require 'fileutils'\n" \
                 "FileUtils.mkdir_p('_site/documents/si-brochure')\n" \
                 "File.write('_site/documents/si-brochure/si-brochure-en.rxl', '<x/>')\n")

      adapter.prepare(build_context(adapter, crawl_options))

      expect(File.exist?(File.join(checkout_path(described_class::OUTCOMES), "cgpm/meetings-en/meeting-03.yml"))).to be(true)
      expect(File.exist?(File.join(checkout_path(described_class::METROLOGIA), "data/2025-03-05T03_27_48_content"))).to be(true)
      # The collection entry became its docref files; the script ran in the clone.
      config = YAML.load_file(File.join(checkout_path(described_class::BROCHURE), "metanorma.yml"))
      expect(config["metanorma"]["source"]["files"])
        .to eq(["sources/si-brochure-fr.adoc", "sources/si-brochure-en.adoc"])
      expect(File.exist?(File.join(checkout_path(described_class::BROCHURE), described_class::BUILD_SCRIPT))).to be(true)
      expect(File.exist?(File.join(checkout_path(described_class::BROCHURE), "_site/documents/si-brochure/si-brochure-en.rxl"))).to be(true)
      expect(log_io.string).to include("cloning #{repos[described_class::METROLOGIA]}")
      expect(log_io.string).to include("bundle update")
    end

    it "puts the token in the private clone's URL only, and never in the log" do
      repos = {
        described_class::OUTCOMES => local_repo("outcomes", files: { "a.yml" => "a: 1\n" }),
        described_class::BROCHURE => local_repo("brochure", files: { "Gemfile" => "source \"https://rubygems.org\"\n" }),
        # A source git cannot reach: it fails on the URL the token is embedded
        # in and prints what it tried — which must arrive masked, or not at all.
        described_class::METROLOGIA => "https://127.0.0.1:1/relaton/rawdata-bipm-metrologia.git",
      }
      stub_const("Relaton::Fetch::Adapters::Bipm::SOURCE_URLS", repos)

      expect { adapter.prepare(build_context(adapter, crawl_options)) }
        .to raise_error(Relaton::Fetch::Errors::Error, /cannot clone/)

      expect(log_io.string).to include("cloning #{repos[described_class::METROLOGIA]}")
      expect(log_io.string).not_to include(token)
      expect(Dir.exist?(checkout_path(described_class::METROLOGIA))).to be(false)
    end

    it "refuses to start the private clone without a PAT, before anything is cloned" do
      stub_const("Relaton::Fetch::Adapters::Bipm::SOURCES", [described_class::METROLOGIA])
      ctx = build_context(adapter, positionals: { "RELATON_CI_PAT" => "not-a-token" })

      expect { adapter.prepare(ctx) }
        .to raise_error(Relaton::Fetch::Errors::ValidationError, /no rawdata-bipm-metrologia token/)
      expect(Dir.exist?(checkout_path(described_class::METROLOGIA))).to be(false)
    end

    it "masks the token out of whatever git prints, verbatim" do
      ctx = build_context(adapter, crawl_options)

      expect(ctx.mask("fatal: unable to access 'https://#{token}@github.com/x.git'"))
        .to eq("fatal: unable to access 'https://***@github.com/x.git'")
    end
  end

  describe "#fetch — the three sources on one instance" do
    let(:adapter) { adapter_class.new }

    # The fetcher's own `Relaton::Index` pool entry is process-wide; the
    # pipeline closes it after its rebuild, a bare `#fetch` example does not.
    after { Relaton::Index.close(described_class.dataset) }

    it "fetches the three checkouts in the crawler's order, on one instance" do
      ctx = build_context(adapter, crawl_options)
      record = adapter.enumerate(ctx).first

      adapter.fetch(record, ctx)

      expect(instance_fetchers.size).to eq(1)
      expect(instance_calls.map(&:args)).to eq(described_class::SOURCES.map { |source| [source] })
      expect(File.exist?(ctx.index_path)).to be(true)
    end

    it "answers the fetcher's ledger as the paths this run wrote — the nested tree included" do
      ctx = build_context(adapter, crawl_options)
      record = adapter.enumerate(ctx).first

      adapter.fetch(record, ctx)

      expect(adapter.written_paths(ctx)).to contain_exactly(*source_records.map do |path|
        File.join(ctx.store.dir, File.basename(path))
      end)
    end

    it "answers no ledger before a fetch ran, so the modification-time rule applies" do
      expect(adapter.written_paths(build_context(adapter))).to be_nil
    end
  end

  describe "#index_paths" do
    let(:adapter) { adapter_class.new }

    it "indexes every crawled record, then the curated static tree" do
      ctx = build_context(adapter)
      seed_records(ctx, source_records.first)
      FileUtils.mkdir_p(File.join(output_root, "static", "cipm"))
      File.write(File.join(output_root, "static", "cipm", "2005-06-v-4.yaml"),
                 File.read(static_record, encoding: "UTF-8"))

      paths = adapter.index_paths(ctx)

      expect(paths.last(2)).to eq([File.join(ctx.store.dir, File.basename(source_records.first)),
                                   File.join(output_root, "static", "cipm", "2005-06-v-4.yaml")])
    end
  end

  describe "#index_pubid and #index_aliases — the key the crawl files a record under" do
    let(:adapter) { adapter_class.new }

    it "keys a committee document on its docnumber, which is its printed designation" do
      item = load_item(outcomes_records.first)
      printed = item.docidentifier.find(&:primary).content

      expect(adapter.index_pubid(adapter.parse_pubid(printed), item).to_s).to eq("CIPM DECN 90-1 (2001)")
    end

    it "keys a Metrologia record on its printed designation: it carries no docnumber" do
      item = load_item(metrologia_records.first)
      printed = item.docidentifier.find(&:primary).content

      expect(adapter.index_pubid(adapter.parse_pubid(printed), item).to_s).to eq("Metrologia 1 1 1")
    end

    it "leaves the French docidentifier of a committee document out: one row per document" do
      expect(adapter.index_aliases(load_item(outcomes_records.first))).to be_empty
      expect(adapter.index_aliases(load_item(outcomes_records.last))).to be_empty
    end

    it "gives the SI Brochure one row per language file, as SiBrochureParser indexes it" do
      item = load_item(alias_record)
      key = adapter.index_pubid(adapter.parse_pubid(item.docidentifier.find(&:primary).content), item)

      expect(key.to_s).to eq("BIPM SI Brochure 9e v3.01 (2019/2024, E)")
      expect(adapter.index_aliases(item).map(&:to_s))
        .to contain_exactly("BIPM SI Brochure 9e v3.01 (2019/2024, E)",
                            "BIPM SI Brochure sur le SI 9e v3.01 (2019/2024, F)")
    end
  end

  describe "#derive_v1_rows — the legacy bespoke index" do
    let(:adapter) { adapter_class.new }

    it "keys every record with the retained Id parser, over data/ and static/" do
      ctx = build_context(adapter)
      seed_records(ctx, *source_records)
      FileUtils.mkdir_p(File.join(output_root, "static", "cipm"))
      File.write(File.join(output_root, "static", "cipm", "2005-06-v-4.yaml"),
                 File.read(static_record, encoding: "UTF-8"))

      rows = adapter.derive_v1_rows(ctx)

      expect(rows).to contain_exactly(
        [{ group: "CIPM", type: "DECN", number: "90-1", year: "2001" }, "data/2001-90-1.yaml"],
        [{ group: "CGPM", type: "RES", number: "1", year: "1901" }, "data/1901-01.yaml"],
        [{ group: "CCAUV", type: "Meeting", number: "11", year: "2017" }, "data/11.yaml"],
        [{ group: "Metrologia", number: "1 1 1" }, "data/metrologia-1-1-1.yaml"],
        [{ group: "Metrologia", number: "9" }, "data/metrologia-9.yaml"],
      )
      # The curated CIPM MRA document names a `CIPM/2005-06(REV)` docnumber the
      # legacy grammar reads no candidate of — skipped with a warning, as the
      # repository skips it, and kept in data/ and index-v2.
      expect(log_io.string).to include("index-v1: no legacy id for static/cipm/2005-06-v-4.yaml")
    end

    it "reads the SI Brochure's row from its docnumber, the one candidate the grammar accepts" do
      ctx = build_context(adapter)
      FileUtils.mkdir_p(ctx.store.dir)
      File.write(File.join(ctx.store.dir, "si-brochure.yaml"), File.read(alias_record, encoding: "UTF-8"))

      expect(adapter.derive_v1_rows(ctx))
        .to eq([[{ group: "SI", type: "Brochure" }, "data/si-brochure.yaml"]])
    end

    it "lists a record the YAML parser cannot read, and derives the rest" do
      ctx = build_context(adapter)
      seed_records(ctx, source_records.first)
      File.write(File.join(ctx.store.dir, "broken.yaml"), "title: [unterminated\n")

      rows = adapter.derive_v1_rows(ctx)

      expect(rows.size).to eq(1)
      expect(ctx.telemetry.list(:unindexed).first).to include("file" => "data/broken.yaml")
    end

    it "answers the shared examples' row id for a printed designation" do
      expect(adapter.legacy_row_id_for("CCAUV 11st Meeting (2017)"))
        .to eq(group: "CCAUV", type: "Meeting", number: "11", year: "2017")
      expect(adapter.legacy_row_id_for("Metrologia 1 1 1")).to eq(group: "Metrologia", number: "1 1 1")
    end
  end

  describe "pruning the one tree" do
    let(:adapter) { adapter_class.new }

    # A crawl of the whole pipeline: the three checkouts are in place, the
    # stand-in writes the corpus the way the fetchers do, and the pipeline
    # prunes what they did not write — from the fetcher's ledger
    # ({#written_paths}), not from the mtimes.
    def crawl_tree(ctx)
      seed_checkouts
      adapter.run(ctx)
      ctx
    end

    it "deletes what the three sources no longer carry, with a tombstone, and keeps the rest" do
      # One record of six is over the 10% guard, as it is not in the real
      # 7,920-record tree: `--force` lets the guard delete it.
      ctx = build_context(adapter, crawl_options.merge(force: true))
      seed_records(ctx, source_records.first)
      File.write(File.join(ctx.store.dir, "withdrawn.yaml"), "id: withdrawn\n")

      crawl_tree(ctx)

      expect(File.exist?(File.join(ctx.store.dir, "withdrawn.yaml"))).to be(false)
      expect(ctx.store.paths.size).to eq(source_records.size)
      expect(ctx.telemetry.count(:records_pruned)).to eq(1)
      tombstones = YAML.safe_load_file(File.join(output_root, "tombstones.yaml"))
      expect(tombstones.first["id"]).to eq("withdrawn")
      expect(log_io.string).not_to include("prune refused")
    end

    it "keeps a record whose mtime predates the run because the fetcher saw it — it was not rewritten" do
      # Yesterday's tree, every file a day old. Today's fetchers processed all
      # five records again and found them unchanged: the writes were skipped,
      # the mtimes never moved, and only the modification-time rule would read
      # the whole tree as stale.
      ctx = build_context(adapter, crawl_options)
      seed_records(ctx, *source_records)
      ctx.store.paths.each { |path| File.utime(Time.now - 86_400, Time.now - 86_400, path) }

      crawl_tree(ctx)

      expect(ctx.store.paths.size).to eq(source_records.size)
      expect(ctx.telemetry.count(:records_pruned)).to eq(0)
      expect(ctx.telemetry.count(:prune_refused)).to eq(0)
      expect(log_io.string).not_to include("prune refused")
    end
  end
end

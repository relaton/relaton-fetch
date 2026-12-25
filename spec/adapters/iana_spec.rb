# frozen_string_literal: true

# The flavor's fetcher, which the adapter requires inside `#fetch` (relaton
# lazy-loads it). Naming the constant in a spec loads it the same way.
require "relaton/iana/data_fetcher"

RSpec.describe Relaton::Fetch::Adapters::Iana do
  include_context "a passthrough source"

  # The fixture corpus is the published corpus's own serialization, copied from
  # relaton-data-iana: a registry with a sub-registry, a registry whose id is the
  # sub-registry of another, and the document a record-less registry is aliased
  # onto (`rpki/signed-objects`, which the fetcher also files under
  # `rpki-signed-objects`). Every published designation parses, so the corpus holds
  # no "reported, never dropped" case.
  let(:adapter_class) { described_class }
  let(:flavor_fetcher) { Relaton::Iana::DataFetcher }

  let(:written_ids) do
    [
      "IANA _6lowpan-parameters/_6lowpan-parameters-1",
      "IANA _6lowpan-parameters/critical-6lowpan-routing-header-type",
      "IANA authentication-cryptographic-protocol-id/cryptographic-protocol-id",
      "IANA dns-parameters/dns-parameters-12",
      "IANA rpki/signed-objects",
    ]
  end
  let(:unparseable_id) { nil }
  let(:crawl_options) { {} }

  # The rows the repository published for these records, pinned verbatim: the
  # legacy index (one row per registry, plus the alias) and the structured index
  # the fetcher writes (which carries that alias too).
  let(:published_legacy_rows) do
    YAML.safe_load_file(File.join(fixture_dir, "legacy-index.yml"),
                        permitted_classes: [Symbol, Date, Time])
  end
  let(:fetched_index) { File.join(fixture_dir, "fetched-index.yml") }

  # The fixture corpus as the crawl left it: one record per file under data/.
  def seed_records(ctx, paths = source_records)
    FileUtils.mkdir_p(ctx.store.dir)
    paths.each do |path|
      File.write(File.join(ctx.store.dir, File.basename(path)),
                 File.read(path, encoding: "UTF-8"), encoding: "UTF-8")
    end
  end

  # The index the fetcher wrote at `ctx.index_path`. `absolute:` files the
  # output root into every row, which is what the fetcher is handed
  # (`Context#fetch_opts` names `<root>/data`) and what it writes down.
  def write_fetched_index(ctx, absolute: false)
    rows = YAML.safe_load_file(fetched_index, permitted_classes: [Symbol, Date, Time])
    rows.each { |row| row[:file] = File.join(ctx.output_dir, row[:file]) } if absolute
    File.write(ctx.index_path, rows.to_yaml)
  end

  it_behaves_like "a relaton-fetch adapter"
  it_behaves_like "a relaton-fetch crawl pipeline" do
    # The registry mirror is already checked out, as a local rerun has it: the
    # clone is `#prepare`'s and is spec'd on its own below, against a local
    # repository — the suite forbids the network.
    before { FileUtils.mkdir_p(File.join(output_root, described_class::CHECKOUT)) }
  end

  describe "its declarations" do
    it "is a passthrough over the registry mirror" do
      expect(adapter_class.settings[:mode]).to eq(:passthrough)
      expect(adapter_class.settings[:sources]).to eq(%w[iana])
    end

    it "wraps the IANA flavor's model and pubid grammar" do
      expect(adapter_class.resolved_item_class).to eq(Relaton::Iana::Item)
      expect(adapter_class.pubid_class).to eq(::Pubid::Iana::Identifier)
      expect(adapter_class.settings[:default_prefix]).to eq("IANA")
    end

    it "never prunes, exactly as the repository's crawler never does" do
      expect(adapter_class.settings[:prune]).to eq(:none)
      expect(adapter_class.prune?).to be(false)
    end

    it "declares no positional argument for the token the workflow passes" do
      # `secrets: RELATON_CI_PAT` is dead: crawler.rb comments the read out.
      expect(adapter_class.settings[:positionals]).to be_empty
    end
  end

  describe "#prepare" do
    let(:adapter) { adapter_class.new }
    let(:ctx) { build_context(adapter) }

    # An empty local git repository stands in for the registry mirror: the clone is
    # a real child process against a real repository, and no network is touched.
    let(:source_repo) do
      path = File.join(output_root, "upstream")
      FileUtils.mkdir_p(path)
      system("git", "init", "-q", "-b", "main", path, out: File::NULL, err: File::NULL)
      path
    end

    before { stub_const("Relaton::Fetch::Adapters::Iana::SOURCE_URL", source_repo) }

    it "clones the mirror into the output root and empties data/" do
      FileUtils.mkdir_p(ctx.store.dir)
      File.write(File.join(ctx.store.dir, "stale.yaml"), "id: stale\n")

      adapter.prepare(ctx)

      expect(Dir.exist?(File.join(ctx.output_dir, described_class::CHECKOUT))).to be(true)
      expect(ctx.store.paths).to be_empty
    end

    it "clones nothing when a checkout is already there, and still empties data/" do
      FileUtils.mkdir_p(File.join(ctx.output_dir, described_class::CHECKOUT))
      FileUtils.mkdir_p(ctx.store.dir)
      File.write(File.join(ctx.store.dir, "stale.yaml"), "id: stale\n")

      adapter.prepare(ctx)

      expect(log_io.string).not_to include("git clone")
      expect(ctx.store.paths).to be_empty
    end

    it "clones nothing and deletes nothing on a dry run" do
      FileUtils.mkdir_p(ctx.store.dir)
      File.write(File.join(ctx.store.dir, "record.yaml"), "id: record\n")
      ctx.options.dry_run = true

      adapter.prepare(ctx)

      expect(ctx.store.paths).not_to be_empty
      expect(log_io.string).not_to include("git clone")
    end

    it "fails the crawl when the clone fails" do
      stub_const("Relaton::Fetch::Adapters::Iana::SOURCE_URL", File.join(output_root, "nowhere"))

      expect { adapter.prepare(ctx) }.to raise_error(Relaton::Fetch::Errors::Error)
    end
  end

  describe "#derive_v1_rows" do
    let(:adapter) { adapter_class.new }

    it "keys each row on the record's own docnumber, the registry slug" do
      ctx = build_context(adapter)
      seed_records(ctx)
      Relaton::Fetch::IndexBuilder.new(adapter_class.new, ctx).build

      rows = adapter.derive_v1_rows(ctx)

      expect(rows.first(5)).to eq(published_legacy_rows.first(5).map do |row|
        [row[:id], row[:file]]
      end)
    end

    it "carries the alias the fetcher filed onto another document's file" do
      ctx = build_context(adapter)
      seed_records(ctx)
      # What the fetcher wrote: one row per registry, and a record-less registry
      # aliased onto the record-bearing document's file. The pipeline's rebuild
      # would drop that row (it is not a record), so `after_crawl` snapshots it
      # and `index_aliases` files it again -- which is what puts it back in the
      # index this derivation reads.
      FileUtils.cp(fetched_index, ctx.index_path)
      adapter.after_crawl(ctx)
      Relaton::Fetch::IndexBuilder.new(adapter, ctx).build

      rows = adapter.derive_v1_rows(ctx)

      expect(rows.last).to eq(["rpki-signed-objects", "data/rpki-signed-objects.yaml"])
      expect(rows).to eq(published_legacy_rows.map { |row| [row[:id], row[:file]] })
    end

    it "reads an index whose file paths are ABSOLUTE, as the fetcher writes them" do
      # `Context#fetch_opts` hands the fetcher an absolute `output:`, and the
      # fetcher files it into every row verbatim: on a real crawl the index it
      # writes names `…/data/x.yaml` from the root down
      # (`…/relaton-data-iana/home/runner/…/data/rpki-signed-objects.yaml`).
      # Joining that to the output root again doubled it and failed the crawl
      # (run 51791141060). The rows are made relative, as `data_rows` does.
      ctx = build_context(adapter)
      seed_records(ctx)
      write_fetched_index(ctx, absolute: true)

      rows = adapter.derive_v1_rows(ctx)

      expect(rows).to eq(published_legacy_rows.map { |row| [row[:id], row[:file]] })
      expect(rows.map(&:last)).to all(start_with("data/"))
    end

    it "declines when data/ holds no record" do
      expect(adapter.derive_v1_rows(build_context(adapter))).to be_nil
    end

    it "refuses a reference id that names a file the crawl did not produce" do
      ctx = build_context(adapter)
      # Three of the five records landed: the other two reference ids are lost to
      # the crawl, which must not publish a legacy index without them.
      seed_records(ctx, source_records.first(3))
      FileUtils.cp(fetched_index, ctx.index_path)

      expect { adapter.derive_v1_rows(ctx) }
        .to raise_error(Relaton::Fetch::Errors::IndexBuildError, /lost, not aliases/)
    end
  end

  describe "#index_aliases" do
    let(:adapter) { adapter_class.new }

    it "puts the fetcher's alias rows back into the rebuilt structured index" do
      FileUtils.cp(fetched_index, File.join(output_root, "index-v2.yaml"))
      FileUtils.mkdir_p(File.join(output_root, described_class::CHECKOUT))

      adapter.run(build_context(adapter))
      rows = YAML.safe_load_file(File.join(output_root, "index-v2.yaml"),
                                 permitted_classes: [Date, Symbol])
      aliased = rows.select { |row| row[:file] == "data/rpki-signed-objects.yaml" }
      expect(aliased.map { |row| [row[:id]["number"], row[:id]["sub_registry"]] })
        .to contain_exactly(["rpki", "signed-objects"], ["rpki-signed-objects", nil])
      expect(JSON.parse(File.read(File.join(output_root, "index-v2.release.json")))["count"])
        .to eq(6)
    end

    it "reads an alias off an index whose file paths are ABSOLUTE" do
      # The snapshot `after_crawl` takes, from the index as the fetcher wrote
      # it: absolute paths. Looking the record up by joining the output root to
      # one raised ENOENT and failed the crawl before any index was built.
      ctx = build_context(adapter)
      seed_records(ctx)
      write_fetched_index(ctx, absolute: true)

      adapter.after_crawl(ctx)

      item = Relaton::Iana::Item.from_yaml(
        File.read(File.join(ctx.store.dir, "rpki-signed-objects.yaml"), encoding: "UTF-8")
      )
      expect(adapter.index_aliases(item).map(&:to_s)).to eq(["IANA rpki-signed-objects"])
    end

    it "answers nothing when the fetcher wrote no index" do
      item = Relaton::Iana::Item.from_yaml(File.read(source_records.first, encoding: "UTF-8"))

      expect(adapter.index_aliases(item)).to be_empty
    end
  end

  describe "#legacy_row_id_for" do
    let(:adapter) { adapter_class.new }

    it "is the registry slug: pubid's number, and its sub-registry after a slash" do
      expect(adapter.legacy_row_id_for("IANA _6lowpan-parameters/_6lowpan-parameters-1"))
        .to eq("_6lowpan-parameters/_6lowpan-parameters-1")
      expect(adapter.legacy_row_id_for("IANA rpki-signed-objects")).to eq("rpki-signed-objects")
    end
  end
end

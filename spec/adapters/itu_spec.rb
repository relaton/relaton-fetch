# frozen_string_literal: true

# The flavor's fetcher, which the adapter requires inside `#prepare` and `#fetch`
# (relaton lazy-loads it). Naming the constant in a spec loads it the same way.
require "relaton/itu/data_fetcher"

RSpec.describe Relaton::Fetch::Adapters::Itu do
  include_context "an instance-API source"

  # The fixture corpus is the published corpus's own serialization, copied from
  # relaton-data-itu: two editions of an ITU-R Recommendation (`itu-r-*`), a
  # Report (`report-itu-r-*`), a Resolution (`resolution-itu-r-*`) — the three
  # ITU-R filename prefixes — and two ITU-T Recommendations (`itu-t-*`). Both
  # ITU-T records carry their publisher `contributor:`, which is the marker the
  # enrichment guard reads. Every published designation parses and round-trips,
  # so the corpus holds no "reported, never dropped" case.
  let(:adapter_class) { described_class }
  let(:flavor_fetcher) { Relaton::Itu::DataFetcher }
  let(:r_records) do
    Dir[File.join(fixture_dir, "records", "*.yaml")].sort.select do |path|
      File.basename(path).match?(/\A(?:itu-r|report-itu-r|resolution-itu-r)-/)
    end
  end
  let(:t_records) do
    Dir[File.join(fixture_dir, "records", "*.yaml")].sort.select do |path|
      File.basename(path).start_with?("itu-t-")
    end
  end
  let(:source_records) { (r_records + t_records).sort }

  # The two harvests the one fetcher instance runs, in the repository's order;
  # `report_errors` is stood in so no GitHub issue machinery is touched.
  let(:instance_sources) do
    { "fetch_publications" => r_records, "fetch_recommendations" => t_records, "report_errors" => [] }
  end
  let(:harvest_sequence) { %w[fetch_publications fetch_recommendations report_errors] }

  let(:written_ids) do
    [
      "ITU-R BT.1117-0",
      "ITU-R BT.1117-1",
      "Report ITU-R BT.2246-0",
      "Resolution ITU-R 1-9",
      "ITU-T A.1 (10/1984)",
      "ITU-T G.711.0 (09/2009)",
    ]
  end
  let(:unparseable_id) { nil }
  # The shared examples crawl explicitly full: the mode is a positional, and the
  # environment could carry a mode from outside the example.
  let(:crawl_options) { { positionals: { "MODE" => "full" } } }

  def mode_env
    ENV[described_class::MODE_ENV]
  end

  def with_restored_env
    previous = mode_env
    yield
  ensure
    ENV[described_class::MODE_ENV] = previous
  end

  # A real git work tree in the output root, with the given paths committed —
  # what the collapse guards read their baseline from.
  def commit_fixture_paths(*paths)
    system("git", "init", "-q", "-b", "main", output_root, out: File::NULL, err: File::NULL)
    paths.each do |rel|
      path = File.join(output_root, rel)
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, "id: committed\n")
    end
    system("git", "-C", output_root, "add", "-f", "--", *paths, out: File::NULL, err: File::NULL)
    system("git", "-C", output_root, "-c", "user.name=fixture", "-c", "user.email=fixture@example.invalid",
           "commit", "-q", "-m", "committed", out: File::NULL, err: File::NULL)
  end

  def seed_records(ctx)
    FileUtils.mkdir_p(ctx.store.dir)
    source_records.each do |path|
      File.write(File.join(ctx.store.dir, File.basename(path)),
                 File.read(path, encoding: "UTF-8"), encoding: "UTF-8")
    end
  end

  # A run that raises between `prepare` and `after_crawl` — the empty-corpus
  # refusal — leaves the mode in the environment, as it leaves it in a CLI
  # process that is about to exit. A spec process is not, so it is cleared here.
  after { ENV.delete(described_class::MODE_ENV) }

  it_behaves_like "a relaton-fetch adapter"
  it_behaves_like "a relaton-fetch crawl pipeline"

  describe "its declarations" do
    it "is a passthrough that declares no sources: the harvest is one bulk unit" do
      expect(adapter_class.settings[:mode]).to eq(:passthrough)
      expect(adapter_class.settings[:sources]).to be_empty
    end

    it "wraps the ITU flavor's model and pubid grammar" do
      expect(adapter_class.resolved_item_class).to eq(Relaton::Itu::Item)
      expect(adapter_class.pubid_class).to eq(::Pubid::Itu::Identifier)
      expect(adapter_class.settings[:default_prefix]).to eq("ITU")
    end

    it "never prunes and publishes no legacy index, exactly as the repository does" do
      expect(adapter_class.settings[:prune]).to eq(:none)
      expect(adapter_class.settings[:derives_v1]).to be(false)
    end

    it "declares the mode positional" do
      expect(adapter_class.settings[:positionals].map { |entry| entry[:name] }).to eq(["MODE"])
      expect(adapter_class.settings[:positionals].first).to include(secret: false, required: false)
    end
  end

  describe "#prepare" do
    let(:adapter) { adapter_class.new }

    it "turns the MODE positional into RELATON_ITU_MODE, as crawler.rb sets it, and puts it back" do
      previous = mode_env
      with_restored_env do
        adapter.prepare(build_context(adapter, crawl_options))
        expect(mode_env).to eq("full")

        adapter.after_crawl(build_context(adapter, crawl_options))
        expect(mode_env).to eq(previous)
      end
    end

    it "leaves the environment untouched with no argument, so an inherited mode keeps working" do
      with_restored_env do
        ENV[described_class::MODE_ENV] = "top_up"
        adapter.prepare(build_context(adapter, {}))

        expect(mode_env).to eq("top_up")
      end
    end

    it "an explicit argument wins over an inherited environment value" do
      with_restored_env do
        ENV[described_class::MODE_ENV] = "top_up"
        adapter.prepare(build_context(adapter, crawl_options))

        expect(mode_env).to eq("full")
      end
    end

    it "refuses a mode it does not know, before anything is touched" do
      ctx = build_context(adapter, positionals: { "MODE" => "topup" })
      seed_records(ctx)

      expect { adapter.prepare(ctx) }
        .to raise_error(Relaton::Fetch::Errors::ValidationError, /unknown ITU crawl mode/)
      expect(ctx.store.paths).not_to be_empty
    end

    it "wipes both sectors and the index on a full run, and nothing else" do
      ctx = build_context(adapter, crawl_options)
      seed_records(ctx)
      File.write(File.join(output_root, "index-v2.yaml"), "---\n- :id: STALE\n  :file: data/stale.yaml\n")
      File.write(File.join(output_root, "README.adoc"), "kept\n")

      with_restored_env { adapter.prepare(ctx) }

      expect(ctx.store.paths).to be_empty
      expect(File.exist?(File.join(output_root, "index-v2.yaml"))).to be(false)
      expect(File.exist?(File.join(output_root, "README.adoc"))).to be(true)
    end

    it "keeps both sectors on a top-up, and still starts the index from none" do
      ctx = build_context(adapter, positionals: { "MODE" => "top_up" })
      seed_records(ctx)
      File.write(File.join(output_root, "index-v2.yaml"), "---\n- :id: STALE\n  :file: data/stale.yaml\n")

      with_restored_env { adapter.prepare(ctx) }

      expect(ctx.store.paths.size).to eq(source_records.size)
      expect(File.exist?(File.join(output_root, "index-v2.yaml"))).to be(false)
    end

    it "touches nothing on a dry run" do
      ctx = build_context(adapter, crawl_options.merge(dry_run: true))
      seed_records(ctx)

      with_restored_env { adapter.prepare(ctx) }

      expect(ctx.store.paths.size).to eq(source_records.size)
    end

    it "refuses a top-up onto a pre-relaton#110 dataset, before anything is touched" do
      ctx = build_context(adapter, positionals: { "MODE" => "top_up" })
      FileUtils.mkdir_p(ctx.store.dir)
      File.write(File.join(ctx.store.dir, "itu-r-bt-2246-0.yaml"), "id: legacy\n")
      before = File.read(File.join(ctx.store.dir, "itu-r-bt-2246-0.yaml"))

      expect { with_restored_env { adapter.prepare(ctx) } }
        .to raise_error(Relaton::Fetch::Errors::ValidationError, /pre-relaton#110 dataset/)
      expect(File.read(File.join(ctx.store.dir, "itu-r-bt-2246-0.yaml"))).to eq(before)
    end

    it "refuses a top-up onto a pre-relaton#402 dataset" do
      ctx = build_context(adapter, positionals: { "MODE" => "top_up" })
      FileUtils.mkdir_p(ctx.store.dir)
      # Reports were already renamed by #110, Resolutions not yet by #402.
      File.write(File.join(ctx.store.dir, "report-itu-r-bt-2246-0.yaml"), "id: report\n")
      File.write(File.join(ctx.store.dir, "itu-r-r-1-9.yaml"), "id: legacy\n")

      expect { with_restored_env { adapter.prepare(ctx) } }
        .to raise_error(Relaton::Fetch::Errors::ValidationError, /pre-relaton#402 dataset/)
    end

    it "lets a top-up onto a seeded dataset through, and a full run onto the old names" do
      ctx = build_context(adapter, positionals: { "MODE" => "top_up" })
      FileUtils.mkdir_p(ctx.store.dir)
      File.write(File.join(ctx.store.dir, "itu-r-bt-2246-0.yaml"), "id: legacy\n")
      File.write(File.join(ctx.store.dir, "report-itu-r-bt-2246-0.yaml"), "id: report\n")
      File.write(File.join(ctx.store.dir, "itu-r-r-1-9.yaml"), "id: legacy\n")
      File.write(File.join(ctx.store.dir, "resolution-itu-r-1-9.yaml"), "id: resolution\n")

      expect { with_restored_env { adapter.prepare(ctx) } }.not_to raise_error

      full = build_context(adapter, crawl_options)
      FileUtils.mkdir_p(full.store.dir)
      File.write(File.join(full.store.dir, "itu-r-bt-2246-0.yaml"), "id: legacy\n")
      expect { with_restored_env { adapter.prepare(full) } }.not_to raise_error
    end
  end

  describe "#fetch — the harvest sequence" do
    let(:adapter) { adapter_class.new }

    # The fetcher's own `Relaton::Index` pool entry is process-wide; the
    # pipeline closes it after its rebuild, a bare `#fetch` example does not.
    after { Relaton::Index.close(described_class.dataset) }

    it "runs fetch_publications then fetch_recommendations then report_errors on one instance" do
      ctx = build_context(adapter, crawl_options)
      adapter.prepare(ctx)
      record = adapter.enumerate(ctx).first

      with_restored_env { adapter.fetch(record, ctx) }

      expect(instance_fetchers.size).to eq(1)
      expect(instance_calls.map(&:method)).to eq(harvest_sequence)
    end

    it "re-derives the index rows of what a top-up skips from the files on disk" do
      # A quiet top-up day: both harvests bring nothing new, and the ~21k files
      # already on disk must still be in the index.
      ctx = build_context(adapter, positionals: { "MODE" => "top_up" })
      seed_records(ctx)
      state = stand_in_instance_for(flavor_fetcher,
                                    { "fetch_publications" => [], "fetch_recommendations" => [],
                                      "report_errors" => [] },
                                    wrap: %w[index_files])
      adapter.prepare(ctx)
      record = adapter.enumerate(ctx).first

      with_restored_env { adapter.fetch(record, ctx) }

      expect(state.calls.map(&:method))
        .to eq(%w[index_files index_files fetch_publications fetch_recommendations report_errors])
      expect(state.calls.first(2).map(&:args))
        .to eq([[described_class::DATA_R_GLOB], [described_class::DATA_T_GLOB]])
      rows = YAML.safe_load_file(File.join(output_root, "index-v2.yaml"), permitted_classes: [Date, Symbol])
      expect(rows.size).to eq(source_records.size)
      expect(rows.map { |row| row[:file] }).to include("data/itu-t-a-1-10-1984.yaml")
    end

    it "does not re-derive rows on a full run: both sectors were wiped and re-fetched" do
      ctx = build_context(adapter, crawl_options)
      adapter.prepare(ctx)
      record = adapter.enumerate(ctx).first

      with_restored_env { adapter.fetch(record, ctx) }

      expect(instance_calls.map(&:method)).to eq(harvest_sequence)
    end
  end

  describe "#validate_corpus — the verdict guards" do
    let(:adapter) { adapter_class.new }

    def ctx_for(mode: "full")
      build_context(adapter, positionals: { "MODE" => mode })
    end

    def write_itut(name, contributor: true)
      path = File.join(output_root, "data", name)
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, "---\n#{contributor ? "contributor:\n- role:\n  - type: publisher\n" : ''}id: #{name}\n")
    end

    it "refuses an ITU-T harvest that collapsed" do
      commit_fixture_paths("data/itu-t-a-1-10-1984.yaml", "data/itu-t-g-711-0-09-2009.yaml",
                           "data/itu-t-x-1-2020.yaml", "data/itu-t-x-2-2020.yaml")
      # The harvest that collapsed: three of the four committed files never landed.
      %w[data/itu-t-g-711-0-09-2009.yaml data/itu-t-x-1-2020.yaml data/itu-t-x-2-2020.yaml].each do |rel|
        File.delete(File.join(output_root, rel))
      end
      write_itut("itu-t-a-1-10-1984.yaml")

      expect { adapter.validate_corpus(ctx_for) }
        .to raise_error(Relaton::Fetch::Errors::ValidationError,
                        /ITU-T harvest collapsed: 1 data\/itu-t-\* files vs 4 committed/)
    end

    it "lets an ITU-T harvest through when at least half of what is committed is there" do
      commit_fixture_paths("data/itu-t-a-1-10-1984.yaml", "data/itu-t-g-711-0-09-2009.yaml",
                           "data/itu-t-x-1-2020.yaml")
      File.delete(File.join(output_root, "data/itu-t-x-1-2020.yaml")) # the one that was lost
      write_itut("itu-t-a-1-10-1984.yaml")
      write_itut("itu-t-g-711-0-09-2009.yaml")

      expect { adapter.validate_corpus(ctx_for) }.not_to raise_error
    end

    it "refuses an ITU-R family that collapsed, counting each family on its own" do
      commit_fixture_paths("data/itu-r-bt-1117-0.yaml", "data/itu-r-bt-1117-1.yaml",
                           "data/report-itu-r-bt-2246-0.yaml", "data/report-itu-r-bt-2246-1.yaml",
                           "data/resolution-itu-r-1-9.yaml")
      # The Reports family was lost whole: a WAF block on /pub, which a healthy
      # Recommendation count would mask if the families were counted together.
      %w[report-itu-r-bt-2246-0.yaml report-itu-r-bt-2246-1.yaml].each do |name|
        File.delete(File.join(output_root, "data", name))
      end

      expect { adapter.validate_corpus(ctx_for) }
        .to raise_error(Relaton::Fetch::Errors::ValidationError,
                        /ITU-R harvest collapsed: 0 report files vs 2 committed/)
    end

    it "refuses an empty harvest whatever the baseline, as a first crawl must not publish one" do
      FileUtils.mkdir_p(File.join(output_root, "data"))

      expect { adapter.validate_corpus(ctx_for) }
        .to raise_error(Relaton::Fetch::Errors::ValidationError, /refusing to publish an empty corpus/)
    end

    it "lets a first crawl through: nothing is committed to protect yet" do
      write_itut("itu-t-a-1-10-1984.yaml")
      FileUtils.mkdir_p(File.join(output_root, "data"))
      File.write(File.join(output_root, "data", "itu-r-bt-1117-0.yaml"), "id: x\n")

      expect { adapter.validate_corpus(ctx_for) }.not_to raise_error
    end

    it "refuses a metadata-thin ITU-T corpus" do
      write_itut("itu-t-a-1-10-1984.yaml", contributor: true)
      3.times { |i| write_itut("itu-t-x-#{i}-2020.yaml", contributor: false) }

      expect { adapter.validate_corpus(ctx_for) }
        .to raise_error(Relaton::Fetch::Errors::ValidationError, /ITU-T enrichment collapsed: only 1\/4 records/)
    end

    it "lets an enriched ITU-T corpus through" do
      10.times { |i| write_itut("itu-t-x-#{i}-2020.yaml", contributor: true) }

      expect { adapter.validate_corpus(ctx_for) }.not_to raise_error
    end
  end

  describe "#parse_pubid" do
    let(:adapter) { adapter_class.new }

    it "keys every published designation of the fixture corpus, as the fetcher's guard does" do
      written_ids.each do |printed|
        expect(adapter.parse_pubid(printed).to_s).to eq(printed)
      end
    end
  end
end

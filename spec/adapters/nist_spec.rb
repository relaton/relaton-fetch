# frozen_string_literal: true

# The flavor's fetcher, which the adapter requires inside `#fetch` (relaton
# lazy-loads it). Naming the constant in a spec loads it the same way.
require "relaton/nist/data_fetcher"

RSpec.describe Relaton::Fetch::Adapters::Nist do
  include_context "a passthrough source"

  # The fixture corpus is the published corpus's own serialization, copied from
  # relaton-data-nist: a FIPS PUB, a NIST IR, a NIST SP, a handbook and a NBS
  # bulletin — the designation families the MODS export carries. The two curated
  # records the repository keeps under `static/` are indexed by the run's own
  # examples below (`#index_paths`), not by the shared ones: the shared examples
  # assert what a crawl *wrote*, and the fetcher writes no curated record.
  let(:adapter_class) { described_class }
  let(:flavor_fetcher) { Relaton::Nist::DataFetcher }

  let(:written_ids) do
    [
      "FIPS PUB 10-4",
      "NBS BMS 144",
      "NIST HB 150",
      "NIST SP 800-113",
      "NIST IR 88-4008",
    ]
  end
  let(:unparseable_id) { nil }
  let(:crawl_options) { {} }

  let(:static_dir) { File.expand_path("../fixtures/nist/static", __dir__) }

  it_behaves_like "a relaton-fetch adapter"
  it_behaves_like "a relaton-fetch crawl pipeline"

  describe "its declarations" do
    it "is a passthrough over the latest NIST-Tech-Pubs release" do
      expect(adapter_class.settings[:mode]).to eq(:passthrough)
      # The source is the release the crawl reads: "latest" is what the
      # repository's argument-less `fetch(prune: true)` resolves to.
      expect(adapter_class.settings[:sources]).to eq(%w[latest])
    end

    it "wraps the NIST flavor's model and pubid grammar" do
      expect(adapter_class.resolved_item_class).to eq(Relaton::Nist::Item)
      expect(adapter_class.pubid_class).to eq(::Pubid::Nist::Identifier)
      expect(adapter_class.settings[:default_prefix]).to eq("NIST")
    end

    it "derives no legacy index, because the committed one is frozen" do
      expect(adapter_class.settings[:derives_v1]).to be(false)
    end

    it "hands the fetcher prune: true, exactly as crawler.rb does" do
      expect(adapter_class.settings[:prune]).to eq(:guard)
      expect(adapter_class.prune?).to be(true)
    end
  end

  describe "#index_paths" do
    let(:adapter) { adapter_class.new }

    it "is every crawled record when the repository keeps no static tree" do
      ctx = build_context(adapter)
      FileUtils.mkdir_p(ctx.store.dir)
      File.write(File.join(ctx.store.dir, "fips.yaml"), "id: fips\n")

      expect(adapter.index_paths(ctx)).to eq([File.join(ctx.store.dir, "fips.yaml")])
    end

    it "adds the curated records, after the crawled ones" do
      ctx = build_context(adapter)
      FileUtils.mkdir_p(ctx.store.dir)
      File.write(File.join(ctx.store.dir, "fips.yaml"), "id: fips\n")
      FileUtils.mkdir_p(File.join(output_root, "static"))
      Dir[File.join(static_dir, "*.yaml")].each { |path| FileUtils.cp(path, File.join(output_root, "static")) }

      paths = adapter.index_paths(ctx)

      expect(paths.first).to eq(File.join(ctx.store.dir, "fips.yaml"))
      expect(paths.last(2).map { |p| p.delete_prefix("#{output_root}/") })
        .to eq(%w[static/nist-research-library-2022.yaml static/nist-research-library-2023.yaml])
    end
  end

  describe "the static tree" do
    def seed_static
      FileUtils.mkdir_p(File.join(output_root, "static"))
      Dir[File.join(static_dir, "*.yaml")].sort.each do |path|
        FileUtils.cp(path, File.join(output_root, "static"))
      end
    end

    it "indexes the curated records beside the crawled ones, keyed by pubid" do
      seed_static

      adapter_class.new.run(build_context(adapter_class.new))

      rows = YAML.safe_load_file(File.join(output_root, "index-v2.yaml"),
                                 permitted_classes: [Date, Symbol])
      expect(rows.size).to eq(7)
      curated = rows.select { |row| row[:file].start_with?("static/") }
      expect(curated.map { |row| row[:file] }).to contain_exactly(
        "static/nist-research-library-2022.yaml",
        "static/nist-research-library-2023.yaml",
      )
      # Keyed by the parsed pubid, never a raw String: the index sorts by the id's
      # number, which is what crashed the repository's save before it parsed.
      expect(curated.map { |row| row[:id]["_type"] }).to all(start_with("pubid:nist:"))
      expect(JSON.parse(File.read(File.join(output_root, "index-v2.release.json")))["count"])
        .to eq(7)
    end

    it "leaves a committed index-v1 exactly as it is, frozen" do
      seed_static
      committed = File.join(output_root, "index-v1.yaml")
      File.write(committed, "---\n- :id: NIST IR 88-4008\n  :file: data/nistir-88-4008.yaml\n")

      adapter_class.new.run(build_context(adapter_class.new))

      expect(File.read(committed)).to eq("---\n- :id: NIST IR 88-4008\n  :file: data/nistir-88-4008.yaml\n")
      expect(File.exist?(File.join(output_root, "index-v1.zip"))).to be(false)
    end

    it "stages nothing of the curated records" do
      seed_static

      adapter_class.new.run(build_context(adapter_class.new))

      staged = File.readlines(File.join(output_root, ".relaton-fetch-stage.txt")).map(&:strip)
      expect(staged.grep(%r{\Astatic/})).to be_empty
    end
  end
end

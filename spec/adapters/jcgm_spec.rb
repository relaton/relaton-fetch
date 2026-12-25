# frozen_string_literal: true

# The flavor's fetcher, which the adapter requires inside `#fetch` (relaton
# lazy-loads it). Naming the constant in a spec loads it the same way.
require "relaton/jcgm/data_fetcher"

RSpec.describe Relaton::Fetch::Adapters::Jcgm do
  include_context "a passthrough source"

  # The crawled corpus is the published meeting records, copied from
  # relaton-data-jcgm's `data/jcgm/meeting/`: three consecutive meetings. The
  # curated guides the repository keeps beside them are under
  # `spec/fixtures/jcgm/static/` and are indexed by the run's own examples below
  # (`#index_paths`), not by the shared ones — the shared examples assert what a
  # crawl *wrote*, and the fetcher writes no guide.
  let(:adapter_class) { described_class }
  let(:flavor_fetcher) { Relaton::Jcgm::DataFetcher }

  let(:written_ids) do
    [
      "JCGM 11st Meeting (2006)",
      "JCGM 12nd Meeting (2007)",
      "JCGM 13rd Meeting (2008)",
    ]
  end
  let(:unparseable_id) { nil }
  let(:crawl_options) { {} }

  let(:static_dir) { File.expand_path("../fixtures/jcgm/static", __dir__) }

  it_behaves_like "a relaton-fetch adapter"
  it_behaves_like "a relaton-fetch crawl pipeline" do
    # The meeting source is already checked out, exactly as a local rerun has it
    # (the repository's own `.gitignore` documents a symlinked checkout): the
    # clone is `#prepare`'s and is spec'd on its own below, with a local
    # repository standing in for the upstream — the suite forbids the network.
    before { FileUtils.mkdir_p(File.join(output_root, described_class::CHECKOUT)) }
  end

  describe "its declarations" do
    it "is a passthrough over the meeting source" do
      expect(adapter_class.settings[:mode]).to eq(:passthrough)
      expect(adapter_class.settings[:sources]).to eq(%w[bipm-data-outcomes])
    end

    it "wraps the JCGM flavor's model and pubid grammar" do
      expect(adapter_class.resolved_item_class).to eq(Relaton::Jcgm::Item)
      expect(adapter_class.pubid_class).to eq(::Pubid::Jcgm::Identifier)
      expect(adapter_class.settings[:default_prefix]).to eq("JCGM")
    end

    it "publishes one index, named index-v1, and derives no legacy sibling" do
      expect(adapter_class.settings[:index_name]).to eq("index-v1")
      expect(adapter_class.settings[:derives_v1]).to be(false)
    end
  end

  describe "#prepare" do
    let(:adapter) { adapter_class.new }
    let(:ctx) { build_context(adapter) }

    # An empty local git repository stands in for the meeting source: the clone
    # is a real child process against a real repository, and no network is
    # touched. Cloning an empty repository succeeds (with a warning), so nothing
    # has to be committed into it.
    let(:source_repo) do
      path = File.join(output_root, "upstream")
      FileUtils.mkdir_p(path)
      system("git", "init", "-q", "-b", "main", path, out: File::NULL, err: File::NULL)
      path
    end

    before { stub_const("Relaton::Fetch::Adapters::Jcgm::SOURCE_URL", source_repo) }

    it "clones the meeting source into the output root" do
      adapter.prepare(ctx)

      expect(log_io.string).to include("git clone")
      expect(log_io.string).to include(source_repo)
      expect(Dir.exist?(File.join(ctx.output_dir, described_class::CHECKOUT))).to be(true)
    end

    it "clones nothing when a checkout is already there" do
      FileUtils.mkdir_p(File.join(ctx.output_dir, described_class::CHECKOUT))

      adapter.prepare(ctx)

      expect(log_io.string).not_to include("git clone")
    end

    it "clones nothing on a dry run" do
      ctx.options.dry_run = true

      adapter.prepare(ctx)

      expect(log_io.string).not_to include("git clone")
      expect(Dir.exist?(File.join(ctx.output_dir, described_class::CHECKOUT))).to be(false)
    end

    it "fails the crawl when the clone fails" do
      stub_const("Relaton::Fetch::Adapters::Jcgm::SOURCE_URL",
                 File.join(output_root, "nowhere"))

      expect { adapter.prepare(ctx) }.to raise_error(Relaton::Fetch::Errors::Error)
    end
  end

  describe "#index_paths" do
    let(:adapter) { adapter_class.new }

    it "is every crawled record when the repository keeps no static tree" do
      ctx = build_context(adapter)
      FileUtils.mkdir_p(ctx.store.dir)
      File.write(File.join(ctx.store.dir, "11.yaml"), "id: eleven\n")

      expect(adapter.index_paths(ctx)).to eq([File.join(ctx.store.dir, "11.yaml")])
    end

    it "adds the curated guides, after the crawled records" do
      ctx = build_context(adapter)
      FileUtils.mkdir_p(ctx.store.dir)
      File.write(File.join(ctx.store.dir, "11.yaml"), "id: eleven\n")
      FileUtils.mkdir_p(File.join(output_root, "static", "jcgm"))
      Dir[File.join(static_dir, "jcgm", "*.yaml")].sort.each do |path|
        FileUtils.cp(path, File.join(output_root, "static", "jcgm"))
      end

      paths = adapter.index_paths(ctx)

      expect(paths.first).to eq(File.join(ctx.store.dir, "11.yaml"))
      expect(paths.last(2).map { |p| p.delete_prefix("#{output_root}/") })
        .to eq(%w[static/jcgm/100-2008.yaml static/jcgm/200-2012.yaml])
    end
  end

  describe "the static tree" do
    it "indexes the curated guides beside the crawled meetings, in one index" do
      FileUtils.mkdir_p(File.join(output_root, "static", "jcgm"))
      Dir[File.join(static_dir, "jcgm", "*.yaml")].sort.each do |path|
        FileUtils.cp(path, File.join(output_root, "static", "jcgm"))
      end

      adapter_class.new.run(build_context(adapter_class.new))

      rows = YAML.safe_load_file(File.join(output_root, "index-v1.yaml"),
                                 permitted_classes: [Date, Symbol])
      expect(rows.map { |row| row[:id]["_type"] }).to all(start_with("pubid:jcgm:"))
      expect(rows.map { |row| row[:file] }).to contain_exactly(
        "data/11.yaml", "data/12.yaml", "data/13.yaml",
        "static/jcgm/100-2008.yaml", "static/jcgm/200-2012.yaml",
      )
      # The guides are committed by hand: the run indexes them and stages
      # nothing of theirs.
      staged = File.readlines(File.join(output_root, ".relaton-fetch-stage.txt")).map(&:strip)
      expect(staged.grep(%r{\Astatic/})).to be_empty
      expect(JSON.parse(File.read(File.join(output_root, "index-v1.release.json")))["count"])
        .to eq(5)
    end

    it "leaves the guides' own bytes alone" do
      FileUtils.mkdir_p(File.join(output_root, "static", "jcgm"))
      Dir[File.join(static_dir, "jcgm", "*.yaml")].sort.each do |path|
        FileUtils.cp(path, File.join(output_root, "static", "jcgm"))
      end
      guide_files = Dir[File.join(output_root, "static", "**/*")].select { |p| File.file?(p) }
      before = guide_files.to_h { |path| [path, File.read(path, encoding: "UTF-8")] }

      adapter_class.new.run(build_context(adapter_class.new))

      expect(guide_files.to_h { |path| [path, File.read(path, encoding: "UTF-8")] })
        .to eq(before)
    end
  end
end

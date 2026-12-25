# frozen_string_literal: true

#
# The output contract of a dataset that declares `skip_unchanged_index true`:
# a crawl that changed nothing leaves the committed index as it is, and only a
# proof makes it skip. Included by "a relaton-fetch crawl pipeline" for every
# adapter that makes that declaration, so iso_spec.rb carries no line for it:
#
#   it_behaves_like "a relaton-fetch crawl pipeline"   # dispatches this group
#
# The group is written against the same stand-in a passthrough spec uses
# (`include_context "a passthrough source"`): a source that serves the fixture
# corpus, then the same source answering nothing — the short-circuit a flavor
# fetcher performs on an unchanged feed.
#
RSpec.shared_examples "a relaton-fetch crawl that skips an unchanged index" do
  include_context "a passthrough source"

  let(:skip_adapter) { adapter_class.new }
  let(:index_yaml) { File.join(output_root, "#{skip_adapter.index_name}.yaml") }

  def run_crawl(**overrides)
    skip_adapter.class.new.run(build_context(skip_adapter.class.new, crawl_options.merge(overrides)))
  end

  # The three artifacts of the last build, their timestamps parked at the epoch
  # so that a rebuild is unmistakable: a rebuilt index over an unchanged corpus
  # comes out byte-identical, and only the timestamp tells the two apart.
  def park_index_timestamps
    paths = [index_yaml, index_yaml.sub(/\.yaml\z/, ".zip"),
             index_yaml.sub(/\.yaml\z/, ".release.json")]
    FileUtils.touch(paths, mtime: Time.at(0))
    paths
  end

  def index_timestamps_parked?(paths)
    paths.all? { |path| File.mtime(path).to_i.zero? }
  end

  describe "a crawl that changed nothing" do
    it "leaves the committed index, its zip and its manifest as they are" do
      run_crawl
      paths = park_index_timestamps
      stand_in_for(flavor_fetcher, [])

      run_crawl

      expect(index_timestamps_parked?(paths)).to be(true)
      expect(log_io.string).to include("index not rebuilt")
      expect(log_io.string).to include("committed #{skip_adapter.index_name}.yaml already covers the corpus")
    end

    it "still writes the run's own report and stage list" do
      run_crawl
      park_index_timestamps
      stand_in_for(flavor_fetcher, [])

      run_crawl

      expect(File.exist?(File.join(output_root, "crawl-report.json"))).to be(true)
      expect(File.exist?(File.join(output_root, "provenance.json"))).to be(true)
      staged = File.readlines(File.join(output_root, ".relaton-fetch-stage.txt")).map(&:strip)
      expect(staged).to include("#{skip_adapter.index_name}.yaml")
    end

    it "rebuilds it when the corpus no longer matches the committed index" do
      run_crawl
      paths = park_index_timestamps
      # A record the last build indexed is gone from the tree.
      File.delete(Dir[File.join(output_root, "data", "*.yaml")].first)
      stand_in_for(flavor_fetcher, [])

      run_crawl

      expect(index_timestamps_parked?(paths)).to be(false)
      expect(log_io.string).not_to include("index not rebuilt")
    end

    it "rebuilds it when the release manifest disagrees with the index" do
      run_crawl
      paths = park_index_timestamps
      manifest = index_yaml.sub(/\.yaml\z/, ".release.json")
      JSON.parse(File.read(manifest)).tap { |data| data["count"] = 0 }
                .then { |data| File.write(manifest, JSON.pretty_generate(data)) }
      stand_in_for(flavor_fetcher, [])

      run_crawl

      expect(index_timestamps_parked?(paths)).to be(false)
    end
  end

  describe "--force" do
    it "rebuilds the index whatever the crawl wrote" do
      run_crawl
      paths = park_index_timestamps
      stand_in_for(flavor_fetcher, [])

      run_crawl(force: true)

      expect(index_timestamps_parked?(paths)).to be(false)
      expect(log_io.string).not_to include("index not rebuilt")
    end
  end
end

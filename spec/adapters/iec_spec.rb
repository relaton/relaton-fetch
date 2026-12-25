# frozen_string_literal: true

# The flavor's fetchers, which the adapter requires inside `#fetch` (relaton
# lazy-loads them). Naming the constants in a spec loads them the same way.
require "relaton/iec/data_fetcher"
require "relaton/iec/project_fetcher"

RSpec.describe Relaton::Fetch::Adapters::Iec do
  include_context "a passthrough source"

  # The fixture corpus is the published corpus's own serialization, copied from
  # relaton-data-iec: four publications — a consolidated edition, a plain
  # standard, an older one and a corrigendum-free edition of a part — plus, under
  # `projects/`, two editions of an in-development project the projects fetcher
  # writes under `data/projects`, and a hand-kept database record under
  # `static/`. Every published designation parses, so the corpus holds no
  # "reported, never dropped" case.
  let(:adapter_class) { described_class }
  let(:flavor_fetcher) { Relaton::Iec::DataFetcher }
  let(:key) { "hapi_key_123" }
  let(:secret) { "hapi_secret_456" }

  let(:written_ids) do
    [
      "IEC 60034-1:2022",
      "IEC 60068-1:2013",
      "IEC 60529:1989",
      "IEC 60825-1:2007",
    ]
  end
  let(:unparseable_id) { nil }
  # The two secrets travel as one `secrets.args` string, which the CLI splits
  # into the two declared positionals; a spec hands them over by name. Not one
  # example may let either reach a log line or the report.
  let(:positionals) { { "MODE" => "latest", "HAPI_KEY" => key, "HAPI_SECRET" => secret } }
  let(:crawl_options) { { positionals: positionals } }
  # The same crawl under the other mode.
  let(:all_positionals) { { positionals: positionals.merge("MODE" => "all") } }

  let(:project_dir) { File.expand_path("../fixtures/iec/projects", __dir__) }
  let(:project_records) { Dir[File.join(project_dir, "*.yaml")].sort }
  let(:static_dir) { File.expand_path("../fixtures/iec/static", __dir__) }
  let(:static_record) { File.basename(Dir[File.join(static_dir, "*.yaml")].first) }

  # Consolidated CSV publications — the one kind of record whose `index-v2` row
  # the repository has always published twice — kept out of the shared corpus for
  # that reason (the shared examples count one row per record) and spec'd on
  # their own below, against the two rows the published index carried for each:
  # a VAP over a consolidated edition, and a corrigendum over that VAP.
  let(:alias_dir) { File.expand_path("../fixtures/iec/alias", __dir__) }
  let(:alias_records) { Dir[File.join(alias_dir, "*.yaml")].sort }
  let(:alias_record) { alias_records.first }
  let(:alias_file) { "data/#{File.basename(alias_record)}" }
  let(:alias_files) { alias_records.map { |path| "data/#{File.basename(path)}" } }
  let(:published_alias_rows) do
    YAML.safe_load_file(File.join(fixture_dir, "legacy-alias-rows.yml"),
                        permitted_classes: [Symbol, Date, Time])
  end

  # The legacy rows the repository published for these records, pinned verbatim:
  # they are **pubid-v1 hashes**, which this process cannot derive (pubid v1's
  # constants collide with the v2 ones the gem runs on), so the shared examples
  # read the expected ids from here instead of deriving them through
  # `#legacy_row_id_for`.
  let(:published_legacy_rows) do
    YAML.safe_load_file(File.join(fixture_dir, "legacy-index.yml"),
                        permitted_classes: [Symbol, Date, Time])
  end

  # The pubid-v1 child the adapter spawns, and the child Gemfile it runs under.
  # A spec cannot install pubid v1 beside pubid v2, so the child is a real
  # process under a real (empty) legacy bundle that reproduces what the
  # repository's `crawler_legacy.rb` publishes for this corpus: the pinned rows,
  # for the records the run actually produced.
  let(:legacy_script) do
    rows = File.join(fixture_dir, "legacy-index.yml")
    File.write(File.join(output_root, described_class::LEGACY_GEMFILE),
               "# frozen_string_literal: true\n\nsource \"https://rubygems.org\"\n")
    File.join(output_root, described_class::LEGACY_SCRIPT).tap do |path|
      File.write(path, <<~RUBY)
        require "yaml"
        rows = YAML.safe_load_file(#{rows.inspect}, permitted_classes: [Symbol, Date, Time])
        rows = rows.select { |row| File.exist?(row[:file]) }
        File.write(#{described_class::LEGACY_INDEX.inspect}, YAML.dump(rows))
      RUBY
    end
  end

  def seed_static
    FileUtils.mkdir_p(File.join(output_root, "static"))
    FileUtils.cp(Dir[File.join(static_dir, "*.yaml")], File.join(output_root, "static"))
  end

  def data_legacy_row_ids
    published_legacy_rows.select { |row| row[:file].start_with?("data/") }.map { |row| row[:id] }
  end

  it_behaves_like "a relaton-fetch adapter"
  it_behaves_like "a relaton-fetch crawl pipeline" do
    # The child has to exist before a run derives the legacy index. Both files
    # live in the output root, which is where the repository carries them — so
    # they are created for every example except the dry run, which writes
    # nothing at all and whose shared example asserts the tree is still empty.
    before do |example|
      legacy_script unless example.example_group.description == "--dry-run"
    end

    # The legacy rows are the child's, not this process's: see
    # `published_legacy_rows` above. The shared examples crawl without the
    # static tree, so the child publishes the publication rows only; the static
    # record's row is covered by the static-tree example below.
    def expected_legacy_row_ids
      published_legacy_rows.select { |row| row[:file].start_with?("data/") }.map { |row| row[:id] }
    end
  end

  describe "its declarations" do
    it "is a passthrough over the two Harmonized API endpoints, publications first" do
      expect(adapter_class.settings[:mode]).to eq(:passthrough)
      expect(adapter_class.settings[:sources])
        .to eq(["iec-harmonised-latest", { "iec-projects-latest" => "data/projects" }])
    end

    it "wraps the IEC flavor's model and pubid grammar" do
      expect(adapter_class.resolved_item_class).to eq(Relaton::Iec::Item)
      expect(adapter_class.pubid_class).to eq(::Pubid::Iec::Identifier)
      expect(adapter_class.settings[:default_prefix]).to eq("IEC")
    end

    it "never prunes, exactly as the repository's crawler never does" do
      expect(adapter_class.settings[:prune]).to eq(:none)
      expect(adapter_class.prune?).to be(false)
    end

    it "declares the mode and the two secrets, both required" do
      mode, first, second = adapter_class.settings[:positionals]
      expect(mode).to include(name: "MODE", secret: false, required: false)
      expect(first).to include(name: "HAPI_KEY", secret: true, required: true)
      expect(second).to include(name: "HAPI_SECRET", secret: true, required: true)
    end

    it "stages both change cursors" do
      expect(adapter_class.settings[:commit_paths])
        .to eq(%w[last_change.txt last_change_projects.txt])
    end
  end

  describe "#prepare" do
    let(:adapter) { adapter_class.new }

    def with_restored_env
      names = %w[IEC_HAPI_PROJ_PUBS_KEY IEC_HAPI_PROJ_PUBS_SECRET]
      previous = names.to_h { |name| [name, ENV[name]] }
      yield
    ensure
      previous.each { |name, value| ENV[name] = value }
    end

    it "hands the fetchers their credential through the environment, never the log" do
      with_restored_env do
        adapter.prepare(build_context(adapter, crawl_options))

        expect(ENV["IEC_HAPI_PROJ_PUBS_KEY"]).to eq(key)
        expect(ENV["IEC_HAPI_PROJ_PUBS_SECRET"]).to eq(secret)
        expect(log_io.string).not_to include(key)
        expect(log_io.string).not_to include(secret)
      end
    end

    it "keeps the index of a latest run, and starts an all run from none" do
      index = File.join(output_root, "index-v2.yaml")
      File.write(index, "---\n- :id: STALE\n  :file: data/stale.yaml\n")

      with_restored_env do
        adapter.prepare(build_context(adapter, crawl_options))
        expect(File.exist?(index)).to be(true)

        adapter.prepare(build_context(adapter, crawl_options.merge(all_positionals)))
        expect(File.exist?(index)).to be(false)
      end
    end

    it "deletes nothing on a dry run" do
      index = File.join(output_root, "index-v2.yaml")
      File.write(index, "---\n- :id: STALE\n  :file: data/stale.yaml\n")

      with_restored_env do
        adapter.prepare(build_context(adapter, crawl_options.merge(all_positionals).merge(dry_run: true)))
      end

      expect(File.exist?(index)).to be(true)
    end

    it "refuses a mode it does not know, before anything is touched" do
      index = File.join(output_root, "index-v2.yaml")
      File.write(index, "---\n- :id: STALE\n  :file: data/stale.yaml\n")

      with_restored_env do
        expect do
          adapter.prepare(build_context(adapter, crawl_options.merge(
            positionals: { "MODE" => "everything", "HAPI_KEY" => key, "HAPI_SECRET" => secret },
          )))
        end.to raise_error(Relaton::Fetch::Errors::ValidationError, /unknown IEC crawl mode/)
      end
      expect(File.exist?(index)).to be(true)
    end

    it "puts the credential back after the crawl" do
      with_restored_env do
        ctx = build_context(adapter, crawl_options)
        adapter.prepare(ctx)
        adapter.after_crawl(ctx)

        expect(ENV["IEC_HAPI_PROJ_PUBS_KEY"]).to be_nil
        expect(ENV["IEC_HAPI_PROJ_PUBS_SECRET"]).to be_nil
      end
    end
  end

  describe "#fetch" do
    let(:adapter) { adapter_class.new }
    let(:ctx) { build_context(adapter, crawl_options) }

    it "hands the publications fetcher the declared source, no prune and data/" do
      record = adapter.enumerate(ctx).first

      adapter.fetch(record, ctx)

      expect(source_calls.first.source).to eq("iec-harmonised-latest")
      expect(source_calls.first.opts).to include(prune: false, format: "yaml")
      expect(source_calls.first.output).to eq(File.join(output_root, "data"))
    end

    it "hands the projects fetcher its own source and the projects subdirectory" do
      calls = stand_in_for(Relaton::Iec::ProjectFetcher, project_records)
      record = adapter.enumerate(ctx).last

      adapter.fetch(record, ctx)

      expect(calls.first.source).to eq("iec-projects-latest")
      expect(calls.first.opts).to include(prune: false, format: "yaml")
      expect(calls.first.output).to eq(File.join(output_root, "data", "projects"))
      expect(Dir.children(File.join(output_root, "data", "projects")).sort)
        .to eq(project_records.map { |path| File.basename(path) }.sort)
      # Nothing under data/ but the projects subdirectory: the publications
      # source was not fetched.
      expect(Dir.children(ctx.store.dir)).to eq(["projects"])
    end

    it "names the all mode in both sources" do
      ctx = build_context(adapter, crawl_options.merge(all_positionals))
      adapter.enumerate(ctx).each { |record| adapter.fetch(record, ctx) }

      expect(source_calls.map(&:source)).to eq(%w[iec-harmonised-all iec-projects-all])
    end
  end

  describe "#index_paths" do
    let(:adapter) { adapter_class.new }

    it "names the publications and the static tree, and never the projects" do
      ctx = build_context(adapter, crawl_options)
      adapter.enumerate(ctx).each { |record| adapter.fetch(record, ctx) }
      seed_static

      files = adapter.index_paths(ctx).map { |path| path.delete_prefix("#{ctx.output_dir}/") }

      expect(files.grep(%r{\Adata/})).to all(match(%r{\Adata/[^/]+\z}))
      expect(files.grep(/\Astatic\//)).to eq(["static/#{static_record}"])
      expect(files.grep(%r{\Adata/projects/})).to be_empty
    end
  end

  describe "#index_aliases — the legacy row of a consolidated publication" do
    let(:adapter) { adapter_class.new }

    def load_item(path)
      Relaton::Iec::Item.from_yaml(File.read(path, encoding: "UTF-8"))
    end

    def load_alias_item
      load_item(alias_record)
    end

    # The index a crawl builds over the alias records beside the shared corpus.
    def crawl_with_alias
      legacy_script
      seed_static
      stand_in_for(flavor_fetcher, source_records + alias_records)
      adapter_class.new.run(build_context(adapter_class.new, crawl_options))
      YAML.safe_load_file(File.join(output_root, "index-v2.yaml"),
                          permitted_classes: [Date, Symbol])
    end

    it "answers the designation with its derived edge dropped, and nothing else" do
      item = load_alias_item

      aliases = adapter.index_aliases(item)

      expect(aliases.size).to eq(1)
      expect(aliases.first.to_s).to eq(item.docidentifier.find(&:primary).content.to_s)
      expect(aliases.first.to_hash).to eq(published_alias_rows.first[:id])
    end

    it "answers it for a corrigendum over a VAP too, where the edge sits deeper" do
      corrigendum = load_item(alias_records.last)
      expect(corrigendum.docidentifier.find(&:primary).content.to_s)
        .to eq("IEC 60335-1:2001+AMD1:2004 CSV/COR1:2005")

      aliases = adapter.index_aliases(corrigendum)

      expect(aliases.size).to eq(1)
      expect(aliases.first.to_hash)
        .to eq(published_alias_rows.find { |row| row[:file] == alias_files.last }[:id])
    end

    it "answers nothing for a record that never had a second row" do
      plain = load_item(source_records.first)
      # A VAP over one document: `IEC CA 01:2020 CSV` is one row in the
      # published index, and stays one.
      single = Relaton::Iec::Item.new(
        id: "IECCA012020CSV",
        docidentifier: [Relaton::Bib::Docidentifier.new(
          content: "IEC CA 01:2020 CSV", type: "IEC", primary: true,
        )],
      )

      expect(adapter.index_aliases(plain)).to be_empty
      expect(adapter.index_aliases(single)).to be_empty
    end

    it "publishes both rows of every aliased record, the legacy ones byte for byte" do
      rows = crawl_with_alias

      # The pair in the order the rebuild writes it (its own row, then the
      # alias); which of the two the pre-cutover index sorted first is the old
      # indexer's business, not the shape.
      alias_files.each do |file|
        expect(rows.select { |row| row[:file] == file }.map { |row| row[:id] })
          .to contain_exactly(*published_alias_rows.select { |row| row[:file] == file }.map { |row| row[:id] })
      end
      # The published file's own bytes: the alias row is written, not merged.
      expect(File.read(File.join(output_root, "index-v2.yaml"), encoding: "UTF-8"))
        .to include(":file: #{alias_file}")
      expect(JSON.parse(File.read(File.join(output_root, "index-v2.release.json")))["count"])
        .to eq(source_records.size + alias_files.size * 2 + 1)
    end

    it "keeps every other record at one row, and keys the corpus as before" do
      rows = crawl_with_alias

      expect(rows.size).to eq(source_records.size + alias_files.size * 2 + 1)
      expect(rows.map { |row| row[:file] }.tally.select { |_file, count| count > 1 }.keys.sort)
        .to eq(alias_files.sort)
      expect(rows.group_by { |row| row[:file] }.transform_values(&:size))
        .to include("static/#{static_record}" => 1)
    end

    it "writes each alias row straight after its record's own row" do
      rows = crawl_with_alias
      alias_files.each do |file|
        position = rows.index do |row|
          row[:file] == file && row[:id].to_s.include?("relations")
        end

        expect(rows[position + 1][:id]).to eq(published_alias_rows.find { |row| row[:file] == file }[:id])
        expect(rows[position + 1][:file]).to eq(file)
      end
    end

    it "is an id pubid reads back, so a query by the designation resolves both" do
      rows = crawl_with_alias
      alias_files.each do |file|
        item = load_item(File.join(alias_dir, File.basename(file)))
        designation = item.docidentifier.find(&:primary).content.to_s

        rows.select { |row| row[:file] == file }.each do |row|
          pubid = Pubid::Iec::Identifier.from_hash(row[:id])
          expect(pubid.to_s).to eq(designation)
          expect(pubid).to eq(Pubid::Iec::Identifier.parse(designation))
        end
      end
    end

    it "carries the alias through a second rebuild, in the order it wrote it" do
      crawl_with_alias
      first = File.read(File.join(output_root, "index-v2.yaml"), encoding: "UTF-8")

      adapter_class.new.run(build_context(adapter_class.new, crawl_options))

      expect(File.read(File.join(output_root, "index-v2.yaml"), encoding: "UTF-8")).to eq(first)
    end
  end

  describe "#derive_v1_rows" do
    let(:adapter) { adapter_class.new }

    it "installs the legacy bundle and runs the repository's builder under it, from the output root" do
      legacy_script
      ctx = build_context(adapter, crawl_options)
      adapter.enumerate(ctx).each { |record| adapter.fetch(record, ctx) }

      rows = adapter.derive_v1_rows(ctx)

      expect(rows.map(&:last)).to contain_exactly(*source_records.map do |path|
        "data/#{File.basename(path)}"
      end)
      expect(rows.map(&:first)).to eq(data_legacy_row_ids)
      expect(log_io.string).to include("bundle install --quiet (Gemfile.legacy)")
      expect(log_io.string).to include("crawler_legacy.rb (Gemfile.legacy)")
    end

    it "declines when the child wrote no row, so no legacy index is published" do
      legacy_script
      File.write(legacy_script, "")
      ctx = build_context(adapter, crawl_options)

      expect(adapter.derive_v1_rows(ctx)).to be_nil

      expect(File.exist?(File.join(output_root, "index-v1.yaml"))).to be(false)
    end

    it "fails the index build when the child fails" do
      legacy_script
      File.write(legacy_script, "abort 'pubid-iec is not installed'\n")
      ctx = build_context(adapter, crawl_options)

      expect { adapter.derive_v1_rows(ctx) }.to raise_error(Relaton::Fetch::Errors::Error)
    end
  end

  describe "the static tree" do
    it "indexes the hand-kept record beside the publications, and the legacy index too" do
      legacy_script
      seed_static

      adapter_class.new.run(build_context(adapter_class.new, crawl_options))

      rows = YAML.safe_load_file(File.join(output_root, "index-v2.yaml"),
                                 permitted_classes: [Date, Symbol])
      expect(rows.map { |row| row[:file] }).to include("static/#{static_record}")
      expect(JSON.parse(File.read(File.join(output_root, "index-v2.release.json")))["count"])
        .to eq(5)
      v1 = YAML.safe_load_file(File.join(output_root, "index-v1.yaml"),
                               permitted_classes: [Date, Symbol])
      expect(v1.map { |row| row[:file] }).to include("static/#{static_record}")
      # The rewrite is byte-identical to what the child wrote: one writer for
      # the index's shape, the pipeline's.
      expect(File.read(File.join(output_root, "index-v1.yaml"), encoding: "UTF-8"))
        .to eq(File.read(File.join(fixture_dir, "legacy-index.yml"), encoding: "UTF-8"))
    end
  end

  describe "the change cursors" do
    before { legacy_script }

    it "are listed in the stage file when the fetchers wrote them" do
      File.write(File.join(output_root, "last_change.txt"), "2026-12-23T00:22:14Z")
      File.write(File.join(output_root, "last_change_projects.txt"), "2026-12-22T18:49:31Z")

      adapter_class.new.run(build_context(adapter_class.new, crawl_options))

      staged = File.readlines(File.join(output_root, ".relaton-fetch-stage.txt")).map(&:strip)
      expect(staged).to include("last_change.txt", "last_change_projects.txt")
    end

    it "are left out of the stage file when the crawl wrote none" do
      adapter_class.new.run(build_context(adapter_class.new, crawl_options))

      staged = File.readlines(File.join(output_root, ".relaton-fetch-stage.txt")).map(&:strip)
      expect(staged).not_to include("last_change.txt", "last_change_projects.txt")
    end
  end

  describe "the credential" do
    it "never reaches a log line or the crawl report" do
      legacy_script
      adapter_class.new.run(build_context(adapter_class.new, crawl_options))

      expect(log_io.string).not_to include(key)
      expect(log_io.string).not_to include(secret)
      report = File.read(File.join(output_root, "crawl-report.json"))
      expect(report).not_to include(key)
      expect(report).not_to include(secret)
      expect(File.read(File.join(output_root, "provenance.json"))).not_to include(key)
    end
  end
end

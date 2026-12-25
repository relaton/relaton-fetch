# frozen_string_literal: true

# The flavor's fetcher, which the adapter requires inside `#fetch` (relaton
# lazy-loads it). Naming the constant in a spec loads it the same way.
require "relaton/ietf/data_fetcher"

RSpec.describe Relaton::Fetch::Adapters::Ietf do
  include_context "a passthrough source"

  # The fixture corpus is the published corpus's own serialization, copied from
  # relaton-data-ietf: an RFC, the three sub-series (BCP, FYI, STD) and an
  # Internet-Draft — one record per source shape. The hand-written record the
  # repository keeps for a document no source carries any more is under
  # `spec/fixtures/ietf/static/` and is indexed by the run's own examples below.
  let(:adapter_class) { described_class }
  let(:flavor_fetcher) { Relaton::Ietf::DataFetcher }

  let(:written_ids) do
    [
      "BCP 100",
      "FYI 10",
      "RFC 8713",
      "STD 10",
      "draft-3gpp-collaboration-01",
    ]
  end
  let(:unparseable_id) { nil }

  # The drafts mirror is already in place, exactly as a re-run while debugging has
  # it: `--skip-rsync` is the repository's own flag for that. The mirror is ~167k
  # files over rsync, so no example here may transfer it.
  let(:crawl_options) { { extra: { skip_rsync: true } } }

  let(:static_dir) { File.expand_path("../fixtures/ietf/static", __dir__) }
  let(:static_record) { File.join(static_dir, "draft-dusseault-caldav-04.yaml") }

  def ctx_for(adapter, extra: {}, **overrides)
    build_context(adapter, { extra: { skip_rsync: true }.merge(extra) }.merge(overrides))
  end

  it_behaves_like "a relaton-fetch adapter"
  it_behaves_like "a relaton-fetch crawl pipeline"

  describe "its declarations" do
    it "is a passthrough over the three sources, in the repository's order" do
      expect(adapter_class.settings[:mode]).to eq(:passthrough)
      expect(adapter_class.settings[:sources])
        .to eq(%w[ietf-rfc-entries ietf-rfcsubseries ietf-internet-drafts])
    end

    it "wraps the IETF flavor's model and pubid grammar" do
      expect(adapter_class.resolved_item_class).to eq(Relaton::Ietf::Item)
      expect(adapter_class.pubid_class).to eq(::Pubid::Ietf::Identifier)
      expect(adapter_class.settings[:default_prefix]).to eq("IETF")
    end

    it "declares the repository's two flags and no prune" do
      expect(adapter_class.settings[:extra_options].keys.sort).to eq(%w[allow_shrink skip_rsync])
      expect(adapter_class.settings[:prune]).to eq(:none)
    end
  end

  describe "#prepare" do
    let(:adapter) { adapter_class.new }

    def seed(ctx, count)
      FileUtils.mkdir_p(ctx.store.dir)
      source_records.first(count).each do |path|
        File.write(File.join(ctx.store.dir, File.basename(path)),
                   File.read(path, encoding: "UTF-8"), encoding: "UTF-8")
      end
    end

    it "empties data/, having read the baseline the yield guard compares against" do
      ctx = ctx_for(adapter)
      seed(ctx, 3)

      adapter.prepare(ctx)

      expect(ctx.store.paths).to be_empty
      # The tree is not a git repository, so the records on disk before the wipe stand
      # in for the committed count: a crawl that produced one of those three is
      # refused by the yield guard, which names the baseline it read.
      FileUtils.mkdir_p(ctx.store.dir)
      File.write(File.join(ctx.store.dir, "one.yaml"), "id: one\n")
      expect { adapter.validate_corpus(ctx) }
        .to raise_error(Relaton::Fetch::Errors::ValidationError,
                        /down from the 3 committed/)
      expect(log_io.string).not_to include("syncing")
    end

    it "syncs nothing on a dry run, and empties nothing" do
      ctx = ctx_for(adapter, dry_run: true)
      seed(ctx, 1)

      adapter.prepare(ctx)

      expect(ctx.store.paths).not_to be_empty
      expect(log_io.string).not_to include("syncing")
    end

    it "fails the crawl when the mirror sync fails" do
      # A source that does not exist: `rsync` exits non-zero where it is installed and
      # cannot be run at all where it is not, and both must fail the crawl rather than
      # let the drafts fetch read an empty directory.
      stub_const("Relaton::Fetch::Adapters::Ietf::BibxmlMirror::SOURCE",
                 File.join(output_root, "nowhere"))

      expect { adapter.prepare(ctx_for(adapter, extra: { skip_rsync: false })) }
        .to raise_error(Relaton::Fetch::Errors::Error)
    end
  end

  describe "#validate_corpus — the yield guard" do
    let(:adapter) { adapter_class.new }

    # The shape the guard sees: a baseline of `committed` records, then `produced`
    # records after the wipe. `prepare` reads the baseline off the tree it empties,
    # so the state is built by crawling the same path the guard reads.
    def guard_state(committed:, produced:, extra: {})
      ctx = ctx_for(adapter)
      FileUtils.mkdir_p(ctx.store.dir)
      committed.times do |index|
        File.write(File.join(ctx.store.dir, "seed-#{index}.yaml"), "id: seed\n")
      end
      adapter.prepare(ctx)
      FileUtils.mkdir_p(ctx.store.dir)
      produced.times do |index|
        File.write(File.join(ctx.store.dir, "crawled-#{index}.yaml"), "id: crawled\n")
      end
      [adapter, ctx_for(adapter, extra: extra)]
    end

    it "passes a crawl that kept at least 99% of the committed corpus" do
      adapter, ctx = guard_state(committed: 100, produced: 99)

      expect { adapter.validate_corpus(ctx) }.not_to raise_error
    end

    it "refuses a corpus that shrank beyond 1%" do
      adapter, ctx = guard_state(committed: 100, produced: 98)

      expect { adapter.validate_corpus(ctx) }
        .to raise_error(Relaton::Fetch::Errors::ValidationError, /down from the 100 committed/)
    end

    it "lets a real loss through under --allow-shrink" do
      adapter, ctx = guard_state(committed: 100, produced: 1,
                                 extra: { allow_shrink: true })

      expect { adapter.validate_corpus(ctx) }.not_to raise_error
    end

    it "refuses an empty corpus whatever the baseline" do
      adapter, ctx = guard_state(committed: 0, produced: 0)

      expect { adapter.validate_corpus(ctx) }
        .to raise_error(Relaton::Fetch::Errors::ValidationError,
                        /refusing to publish an empty corpus/)
    end

    it "compares against no baseline on a first crawl into an empty repository" do
      adapter, ctx = guard_state(committed: 0, produced: 3)

      expect { adapter.validate_corpus(ctx) }.not_to raise_error
    end
  end

  describe "the static tree" do
    def seed_static
      FileUtils.mkdir_p(File.join(output_root, "static"))
      FileUtils.cp(static_record, File.join(output_root, "static"))
    end

    def crawl
      ctx = ctx_for(adapter_class.new, extra: { skip_rsync: true })
      adapter_class.new.run(ctx)
      ctx
    end

    it "indexes the hand-written record beside the crawled ones" do
      seed_static

      crawl

      rows = YAML.safe_load_file(File.join(output_root, "index-v2.yaml"),
                                 permitted_classes: [Date, Symbol])
      expect(rows.map { |row| row[:file] }).to include("static/draft-dusseault-caldav-04.yaml")
      expect(JSON.parse(File.read(File.join(output_root, "index-v2.release.json")))["count"])
        .to eq(6)
      v1 = YAML.safe_load_file(File.join(output_root, "index-v1.yaml"),
                               permitted_classes: [Date, Symbol])
      expect(v1.map { |row| row[:file] }).to include("static/draft-dusseault-caldav-04.yaml")
    end

    it "lets the crawled record win over its hand-written copy" do
      seed_static
      # The document is crawled again: the static file is now a stale copy of it.
      stand_in_for(flavor_fetcher, source_records + [static_record])

      crawl

      rows = YAML.safe_load_file(File.join(output_root, "index-v2.yaml"),
                                 permitted_classes: [Date, Symbol])
      id_rows = rows.select { |row| row[:id]["number"] == "draft-dusseault-caldav" }
      expect(id_rows.map { |row| row[:file] }).to eq(["data/draft-dusseault-caldav-04.yaml"])
      v1 = YAML.safe_load_file(File.join(output_root, "index-v1.yaml"),
                               permitted_classes: [Date, Symbol])
      expect(v1.count { |row| row[:id] == "draft-dusseault-caldav-04" }).to eq(1)
    end

    it "refuses a static record that carries no docidentifier" do
      FileUtils.mkdir_p(File.join(output_root, "static"))
      File.write(File.join(output_root, "static", "broken.yaml"), "---\nid: broken\n")

      expect { crawl }
        .to raise_error(Relaton::Fetch::Errors::IndexBuildError,
                        /static record has no docidentifier/)
    end

    it "stages nothing of the hand-written records" do
      seed_static

      crawl

      staged = File.readlines(File.join(output_root, ".relaton-fetch-stage.txt")).map(&:strip)
      expect(staged.grep(%r{\Astatic/})).to be_empty
    end
  end

  describe "#validate_index — the index guard" do
    let(:adapter) { adapter_class.new }

    # A run that wrote `records` records and could not index `unindexed` of them: the
    # 2026-09-27 failure was an empty index-v2 beside a full corpus.
    def index_state(records:, unindexed:)
      ctx = ctx_for(adapter)
      FileUtils.mkdir_p(ctx.store.dir)
      records.times { |index| File.write(File.join(ctx.store.dir, "#{index}.yaml"), "id: x\n") }
      unindexed.times do |index|
        ctx.telemetry.record(:unindexed, { "file" => "data/#{index}.yaml", "id" => nil,
                                           "error" => "no docidentifier" })
      end
      ctx
    end

    it "passes an index that covers the corpus" do
      expect { adapter.validate_index(index_state(records: 200, unindexed: 1)) }
        .not_to raise_error
    end

    it "refuses an index that does not cover the corpus" do
      expect { adapter.validate_index(index_state(records: 5, unindexed: 1)) }
        .to raise_error(Relaton::Fetch::Errors::ValidationError,
                        /1 of 5 records were written but not indexed/)
    end

    it "refuses it whatever --allow-shrink says: an index that covers nothing never is" do
      ctx = index_state(records: 5, unindexed: 5)
      ctx.options.extra[:allow_shrink] = true

      expect { adapter.validate_index(ctx) }
        .to raise_error(Relaton::Fetch::Errors::ValidationError, /written but not indexed/)
    end
  end
end

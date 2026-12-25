# frozen_string_literal: true

# The flavor's fetcher, which the adapter requires inside `#fetch` (relaton
# lazy-loads it). Naming the constant in a spec loads it the same way.
require "relaton/ietf/data_fetcher"

RSpec.describe Relaton::Fetch::Adapters::Ids do
  include_context "a passthrough source"

  # The fixture corpus is the published corpus's own serialization, copied from
  # relaton-data-ids: two versions of one draft, its unversioned aggregator, and a
  # second series — the shapes the drafts fetch writes. Every published designation
  # parses, so the corpus holds no "reported, never dropped" case.
  let(:adapter_class) { described_class }
  let(:flavor_fetcher) { Relaton::Ietf::DataFetcher }

  let(:written_ids) do
    [
      "draft-3gpp-collaboration",
      "draft-3gpp-collaboration-01",
      "draft-pale-email",
      "draft--pale-email-00",
      "draft-pale-email-01",
    ]
  end
  let(:unparseable_id) { nil }

  # The drafts mirror is already in place, exactly as a re-run while debugging has
  # it: `--skip-rsync` (the repository's own flag on the `ietf` dataset, the same
  # mirror here) skips the transfer, which no example may make.
  let(:crawl_options) { { extra: { skip_rsync: true } } }

  it_behaves_like "a relaton-fetch adapter"
  it_behaves_like "a relaton-fetch crawl pipeline"

  describe "its declarations" do
    it "is a passthrough over the drafts source" do
      expect(adapter_class.settings[:mode]).to eq(:passthrough)
      expect(adapter_class.settings[:sources]).to eq(%w[ietf-internet-drafts])
    end

    it "wraps the IETF flavor's model and pubid grammar" do
      expect(adapter_class.resolved_item_class).to eq(Relaton::Ietf::Item)
      expect(adapter_class.pubid_class).to eq(::Pubid::Ietf::Identifier)
      expect(adapter_class.settings[:default_prefix]).to eq("IETF")
    end

    it "derives no legacy index, because the committed one is frozen" do
      expect(adapter_class.settings[:derives_v1]).to be(false)
      expect(adapter_class.settings[:index_name]).to eq("index-v2")
    end

    it "declares the mirror flag and no prune" do
      expect(adapter_class.settings[:extra_options].keys).to eq(%w[skip_rsync])
      expect(adapter_class.settings[:prune]).to eq(:none)
    end
  end

  describe "#prepare" do
    let(:adapter) { adapter_class.new }

    it "empties data/" do
      ctx = build_context(adapter, extra: { skip_rsync: true })
      FileUtils.mkdir_p(ctx.store.dir)
      File.write(File.join(ctx.store.dir, "draft-one.yaml"), "id: draft-one\n")

      adapter.prepare(ctx)

      expect(ctx.store.paths).to be_empty
      expect(log_io.string).not_to include("syncing")
    end

    it "syncs nothing and empties nothing on a dry run" do
      ctx = build_context(adapter, dry_run: true)
      FileUtils.mkdir_p(ctx.store.dir)
      File.write(File.join(ctx.store.dir, "draft-one.yaml"), "id: draft-one\n")

      adapter.prepare(ctx)

      expect(ctx.store.paths).not_to be_empty
      expect(log_io.string).not_to include("syncing")
    end

    it "fails the crawl when the mirror sync fails" do
      # The mirror is ~167k files over rsync and no example may transfer it: a source
      # that does not exist fails the command where rsync is installed and cannot be
      # run at all where it is not, and both must fail the crawl rather than let the
      # drafts fetch read an empty directory.
      stub_const("Relaton::Fetch::Adapters::Ietf::BibxmlMirror::SOURCE",
                 File.join(output_root, "nowhere"))

      expect { adapter.prepare(build_context(adapter)) }
        .to raise_error(Relaton::Fetch::Errors::Error)
    end
  end

  describe "the frozen legacy index" do
    it "leaves a committed index-v1 exactly as it is" do
      committed = File.join(output_root, "index-v1.yaml")
      frozen = "---\n- :id: draft--pale-email-00\n  :file: data/draft-pale-email-00.yaml\n"
      File.write(committed, frozen)

      adapter_class.new.run(build_context(adapter_class.new,
                                          extra: { skip_rsync: true }))

      expect(File.read(committed)).to eq(frozen)
      expect(File.exist?(File.join(output_root, "index-v1.zip"))).to be(false)
      expect(YAML.safe_load_file(File.join(output_root, "index-v2.yaml"),
                                 permitted_classes: [Date, Symbol]).size)
        .to eq(written_ids.size)
    end
  end
end

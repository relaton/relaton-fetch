# frozen_string_literal: true

# The flavor's fetcher, which the adapter requires inside `#fetch` (relaton
# lazy-loads it). Naming the constant in a spec loads it the same way.
require "relaton/3gpp/data_fetcher"

RSpec.describe Relaton::Fetch::Adapters::ThreeGpp do
  include_context "a passthrough source"

  # The fixture corpus is the published corpus's own serialization, copied from
  # relaton-data-3gpp: four technical reports across the release names the
  # catalogue uses (UMTS, Ph1, REL-96, REL-97) and a version of each. Every
  # published designation parses, so the corpus holds no "reported, never
  # dropped" case.
  let(:adapter_class) { described_class }
  let(:flavor_fetcher) { Relaton::ThreeGpp::DataFetcher }

  let(:written_ids) do
    [
      "3GPP TR 00.01U:UMTS/3.0.0",
      "3GPP TR 01.05U:UMTS/1.0.0",
      "3GPP TR 02.08:Ph1/0.1.0",
      "3GPP TR 03.30:REL-96/5.0.0",
      "3GPP TR 10.18:REL-97/0.4.0",
    ]
  end
  let(:unparseable_id) { nil }
  let(:crawl_options) { {} }

  it_behaves_like "a relaton-fetch adapter"
  it_behaves_like "a relaton-fetch crawl pipeline"

  describe "its declarations" do
    it "is a passthrough over the catalogue's status table" do
      expect(adapter_class.settings[:mode]).to eq(:passthrough)
      expect(adapter_class.settings[:sources]).to eq(%w[status-smg-3GPP])
    end

    it "wraps the 3GPP flavor's model and pubid grammar" do
      expect(adapter_class.resolved_item_class).to eq(Relaton::ThreeGpp::Item)
      expect(adapter_class.pubid_class).to eq(::Pubid::Tgpp::Identifier)
      expect(adapter_class.settings[:default_prefix]).to eq("3GPP")
    end

    it "never prunes, exactly as the repository's crawler never does" do
      expect(adapter_class.settings[:prune]).to eq(:none)
      expect(adapter_class.prune?).to be(false)
    end

    it "stages the cursor file the fetcher rewrites" do
      expect(adapter_class.settings[:commit_paths]).to eq(%w[current.yaml])
    end
  end

  describe "#fetch" do
    let(:adapter) { adapter_class.new }
    let(:ctx) { build_context(adapter) }

    it "hands the fetcher no prune, exactly as crawler.rb does" do
      record = adapter.enumerate(ctx).first

      adapter.fetch(record, ctx)

      expect(source_calls.first.opts).to include(prune: false, format: "yaml")
    end

    it "hands it the plain catalogue source" do
      record = adapter.enumerate(ctx).first

      adapter.fetch(record, ctx)

      expect(source_calls.first.source).to eq("status-smg-3GPP")
    end

    it "hands it the renewal source under --force" do
      ctx.options.force = true
      record = adapter.enumerate(ctx).first

      adapter.fetch(record, ctx)

      expect(source_calls.first.source).to eq("status-smg-3GPP-force")
    end
  end

  describe "#derive_v1_rows" do
    let(:adapter) { adapter_class.new }

    it "keys each row on the record's own docnumber, ordered by id" do
      ctx = build_context(adapter)
      adapter_class.new.run(ctx)

      rows = adapter.derive_v1_rows(ctx)

      expect(rows.map(&:first)).to eq(written_ids.map { |printed| printed.delete_prefix("3GPP ") })
      expect(rows.map(&:first)).to eq(rows.map(&:first).sort)
      expect(rows.map(&:last)).to all(start_with("data/"))
    end

    it "declines when data/ holds no record, leaving a committed index-v1 untouched" do
      ctx = build_context(adapter)
      committed = File.join(output_root, "index-v1.yaml")
      File.write(committed, "---\n- :id: PUBLISHED ROW\n  :file: data/published.yaml\n")

      expect(adapter.derive_v1_rows(ctx)).to be_nil

      expect(File.read(committed)).to eq("---\n- :id: PUBLISHED ROW\n  :file: data/published.yaml\n")
    end

    it "reports a record with no docnumber and keeps the rest" do
      ctx = build_context(adapter)
      FileUtils.mkdir_p(ctx.store.dir)
      source_records.first(2).each do |path|
        File.write(File.join(ctx.store.dir, File.basename(path)),
                   File.read(path, encoding: "UTF-8"), encoding: "UTF-8")
      end
      File.write(File.join(ctx.store.dir, "unnumbered.yaml"), "---\nid: UNNUMBERED\n")

      rows = adapter.derive_v1_rows(ctx)

      expect(rows.size).to eq(2)
      expect(ctx.telemetry.list(:unindexed)).to include(a_hash_including("file" => "data/unnumbered.yaml"))
      expect(log_io.string).to include("data/unnumbered.yaml")
    end
  end

  describe "#legacy_row_id_for" do
    let(:adapter) { adapter_class.new }

    it "drops the publisher token, which is what the record's docnumber holds" do
      expect(adapter.legacy_row_id_for("3GPP TR 21.905:REL-99/3.0.0"))
        .to eq("TR 21.905:REL-99/3.0.0")
    end
  end

  describe "the command line the repository's caller dispatches" do
    # `relaton-data-3gpp`'s workflow is hand-owned, not the shared crawler: it
    # passes its boolean `force` input as `args: force`, so the word arrives
    # bare — `bundle exec relaton-fetch 3gpp force` — exactly where `crawler.rb`
    # read it. After the cutover the word was nobody's: the adapter declared no
    # positional, and the renewal it names was unreachable.
    def crawl(*argv)
      Relaton::Fetch::CLI.start(["3gpp", "--output", output_root, "--delay", "0", *argv])
    end

    it "hands the fetcher no prune, whatever the CLI's --prune default was" do
      # `prune :none` is the adapter's declaration and its repository's own
      # behaviour: a fetcher asked to prune would delete a corpus that a no-op
      # crawl (an unchanged CSV) did not rewrite.
      crawl

      expect(source_calls.first.opts).to include(prune: false)
    end

    it "hands it prune: true when the operator passes --prune" do
      crawl("--prune")

      expect(source_calls.first.opts).to include(prune: true)
    end

    it "takes the bare `force` word as --force, and hands over the renewal" do
      crawl("force")

      expect(source_calls.first.source).to eq("status-smg-3GPP-force")
      report = JSON.parse(File.read(File.join(output_root, "crawl-report.json")))
      expect(report["options"]).to include("force" => true, "prune" => false)
      expect(report["options"]["positionals"]).to eq(["force"])
    end

    it "reads the same renewal off the uniform flag" do
      crawl("--force")

      expect(source_calls.first.source).to eq("status-smg-3GPP-force")
    end

    it "crawls the plain catalogue when the caller's input is empty" do
      # The workflow's `force` input is a boolean: on a scheduled run `args` is
      # empty, and no word reaches the command line at all.
      crawl

      expect(source_calls.first.source).to eq("status-smg-3GPP")
      expect(JSON.parse(File.read(File.join(output_root, "crawl-report.json")))["options"])
        .to include("force" => false, "positionals" => [])
    end

    it "is not fooled by a word that only looks like the argument" do
      # `match:` declares the shape: anything else is not the flag, so a stray
      # argument cannot trigger a renewal that wipes the tree.
      crawl("force-everything")

      expect(source_calls.first.source).to eq("status-smg-3GPP")
    end
  end

  describe "the cursor file" do
    it "is listed in the stage file when the fetch wrote it" do
      File.write(File.join(output_root, "current.yaml"), "---\ndate: 2026-12-20T00:00:00+00:00\n")

      adapter_class.new.run(build_context(adapter_class.new))

      staged = File.readlines(File.join(output_root, ".relaton-fetch-stage.txt")).map(&:strip)
      expect(staged).to include("current.yaml")
    end

    it "is left out of the stage file when the crawl was a no-op" do
      adapter_class.new.run(build_context(adapter_class.new))

      staged = File.readlines(File.join(output_root, ".relaton-fetch-stage.txt")).map(&:strip)
      expect(staged).not_to include("current.yaml")
    end
  end
end

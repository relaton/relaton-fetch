# frozen_string_literal: true

# The flavor's fetcher, which the adapter requires inside `#fetch` (relaton
# lazy-loads it). Naming the constant in a spec loads it the same way.
require "relaton/ieee/data_fetcher"

RSpec.describe Relaton::Fetch::Adapters::Ieee do
  include_context "a passthrough source"

  # The fixture corpus is the published corpus's own serialization, copied from
  # relaton-data-ieee: an active standard, its redline, an older standard, the
  # Ethernet standard, a draft and one of the 1950s IRE records. Every one of the
  # 12,831 published designations parses and round-trips at the 2026-12 census,
  # so the corpus holds no "reported, never dropped" case; the path is still
  # covered by the framework's own specs and by the wrapped datasets that have one.
  let(:adapter_class) { described_class }
  let(:flavor_fetcher) { Relaton::Ieee::DataFetcher }
  let(:token) { "ghp_#{'x' * 36}" }

  let(:written_ids) do
    [
      "52 IRE 7.S2",
      "IEEE P802.1Qcp/D2.2, Mar, 2018 (DRAFT amendment to IEEE Std 802.1Q-2018)",
      "IEEE Std 1012-2004",
      "IEEE Std 11073-10101-2019",
      "IEEE Std 11073-10101-2019 - Redline",
      "IEEE Std 802.3-2022",
    ]
  end
  let(:unparseable_id) { nil }
  let(:crawl_options) { { positionals: { "TOKEN" => token } } }

  let(:checkout_path) { File.join(output_root, described_class::CHECKOUT) }

  # An empty local git repository stands in for the private dataset: the clone
  # is a real child process against a real repository, and no network is touched.
  let(:source_repo) do
    path = File.join(output_root, "upstream")
    FileUtils.mkdir_p(path)
    system("git", "init", "-q", "-b", "main", path, out: File::NULL, err: File::NULL)
    FileUtils.cp(source_records.first, path)
    system("git", "-C", path, "add", ".", out: File::NULL, err: File::NULL)
    system("git", "-C", path, "-c", "user.name=fixture", "-c", "user.email=fixture@example.invalid",
           "commit", "-q", "-m", "fixture", out: File::NULL, err: File::NULL)
    path
  end

  def seed_checkout
    FileUtils.mkdir_p(checkout_path)
  end

  it_behaves_like "a relaton-fetch adapter"
  it_behaves_like "a relaton-fetch crawl pipeline" do
    # The checkout is already in place, as a local rerun has it: the clone is
    # `#prepare`'s and is spec'd on its own below, against a local repository —
    # the suite forbids the network.
    before { seed_checkout }
  end

  describe "its declarations" do
    it "is a passthrough over the private raw bibliography" do
      expect(adapter_class.settings[:mode]).to eq(:passthrough)
      expect(adapter_class.settings[:sources]).to eq(%w[ieee-rawbib])
    end

    it "wraps the IEEE flavor's model and pubid grammar" do
      expect(adapter_class.resolved_item_class).to eq(Relaton::Ieee::Item)
      expect(adapter_class.pubid_class).to eq(::Pubid::Ieee::Identifier)
      expect(adapter_class.settings[:default_prefix]).to eq("IEEE")
    end

    it "never prunes and publishes no legacy index, exactly as the repository does" do
      expect(adapter_class.settings[:prune]).to eq(:none)
      expect(adapter_class.settings[:derives_v1]).to be(false)
    end

    it "declares one secret positional, shaped as a GitHub PAT" do
      entry = adapter_class.settings[:positionals].first
      expect(entry).to include(name: "TOKEN", secret: true)
      expect("github_pat_abcdefghij").to match(entry[:match])
      expect("gho_abcdefghij").to match(entry[:match])
      expect("force").not_to match(entry[:match])
    end
  end

  describe "#prepare" do
    let(:adapter) { adapter_class.new }

    def seed_records(ctx)
      FileUtils.mkdir_p(ctx.store.dir)
      File.write(File.join(ctx.store.dir, "stale.yaml"), "id: stale\n")
    end

    it "clones the private dataset into the output root, and empties data/" do
      stub_const("Relaton::Fetch::Adapters::Ieee::SOURCE_URL", source_repo)
      ctx = build_context(adapter, crawl_options)
      seed_records(ctx)

      adapter.prepare(ctx)

      expect(File.exist?(File.join(checkout_path, File.basename(source_records.first)))).to be(true)
      expect(ctx.store.paths).to be_empty
    end

    it "never logs the token — not in the command, not in git's own output" do
      # A source git cannot reach: it fails on the URL the token is embedded in,
      # and prints what it tried. The command is logged with the public URL, and
      # git's output goes through ctx.mask before it reaches the log (git itself
      # also redacts the credential, which is not something to rely on).
      stub_const("Relaton::Fetch::Adapters::Ieee::SOURCE_URL", "https://127.0.0.1:1/ietf-tools/ieee-rawbib.git")

      expect { adapter.prepare(build_context(adapter, crawl_options)) }
        .to raise_error(Relaton::Fetch::Errors::Error, /cannot clone/)

      expect(log_io.string).to include("cloning https://127.0.0.1:1/ietf-tools/ieee-rawbib.git")
      expect(log_io.string).to include("unable to access")   # git's own output, masked
      expect(log_io.string).not_to include(token)
    end

    it "masks the token out of whatever git prints, verbatim" do
      ctx = build_context(adapter, crawl_options)

      expect(ctx.mask("fatal: unable to access 'https://oauth2:#{token}@github.com/x.git'"))
        .to eq("fatal: unable to access 'https://oauth2:***@github.com/x.git'")
    end

    it "uses a checkout that is already there, and still empties data/" do
      seed_checkout
      ctx = build_context(adapter, crawl_options)
      seed_records(ctx)

      adapter.prepare(ctx)

      expect(log_io.string).not_to include("cloning")
      expect(ctx.store.paths).to be_empty
    end

    it "clones nothing and deletes nothing on a dry run" do
      ctx = build_context(adapter, crawl_options.merge(dry_run: true))
      seed_records(ctx)

      adapter.prepare(ctx)

      expect(ctx.store.paths).not_to be_empty
      expect(log_io.string).not_to include("cloning")
    end

    it "refuses to start without a PAT, before anything is deleted" do
      ctx = build_context(adapter, positionals: { "TOKEN" => "not-a-token" })
      seed_records(ctx)

      expect { adapter.prepare(ctx) }
        .to raise_error(Relaton::Fetch::Errors::ValidationError, /no ieee-rawbib token/)
      expect(ctx.store.paths).not_to be_empty
      expect(Dir.exist?(checkout_path)).to be(false)
    end

    it "leaves no checkout behind when the clone fails" do
      stub_const("Relaton::Fetch::Adapters::Ieee::SOURCE_URL", "https://127.0.0.1:1/ietf-tools/ieee-rawbib.git")
      ctx = build_context(adapter, crawl_options)
      seed_records(ctx)

      expect { adapter.prepare(ctx) }.to raise_error(Relaton::Fetch::Errors::Error)

      expect(Dir.exist?(checkout_path)).to be(false)
      expect(ctx.store.paths).not_to be_empty
    end
  end

  describe "#fetch" do
    let(:adapter) { adapter_class.new }
    let(:ctx) { build_context(adapter, crawl_options) }

    it "hands the fetcher no source, no prune and data/, exactly as crawler.rb does" do
      seed_checkout
      record = adapter.enumerate(ctx).first

      adapter.fetch(record, ctx)

      expect(source_calls.first.opts).to include(prune: false, format: "yaml")
      expect(source_calls.first.output).to eq(File.join(output_root, "data"))
    end

    it "removes the checkout the crawl made once the fetch has read it" do
      stub_const("Relaton::Fetch::Adapters::Ieee::SOURCE_URL", source_repo)
      adapter.prepare(ctx)
      record = adapter.enumerate(ctx).first

      adapter.fetch(record, ctx)

      expect(Dir.exist?(checkout_path)).to be(false)
      expect(source_calls.size).to eq(1)
    end

    it "keeps a checkout it did not make, and removes it even when the fetch fails" do
      seed_checkout
      record = adapter.enumerate(ctx).first
      adapter.fetch(record, ctx)
      expect(Dir.exist?(checkout_path)).to be(true)

      stub_const("Relaton::Fetch::Adapters::Ieee::SOURCE_URL", source_repo)
      FileUtils.rm_rf(checkout_path)
      failing = adapter_class.new
      ctx2 = build_context(failing, crawl_options)
      failing.prepare(ctx2)
      allow(flavor_fetcher).to receive(:fetch).and_raise(Relaton::Fetch::Errors::UpstreamChanged, "rawbib changed")

      expect { failing.fetch(record, ctx2) }
        .to raise_error(Relaton::Fetch::Errors::UpstreamChanged)
      expect(Dir.exist?(checkout_path)).to be(false)
    end
  end

  describe "#validate_corpus" do
    let(:adapter) { adapter_class.new }

    it "refuses an empty data/, so the workflow commits no deletion" do
      ctx = build_context(adapter, crawl_options)

      expect { adapter.validate_corpus(ctx) }
        .to raise_error(Relaton::Fetch::Errors::ValidationError, /gave no documents/)
    end

    it "passes a corpus the fetch produced" do
      ctx = build_context(adapter, crawl_options)
      FileUtils.mkdir_p(ctx.store.dir)
      File.write(File.join(ctx.store.dir, "record.yaml"), "id: record\n")

      expect { adapter.validate_corpus(ctx) }.not_to raise_error
    end
  end

  describe "#parse_pubid" do
    let(:adapter) { adapter_class.new }

    it "keys a record on a designation whose structured id round-trips" do
      expect(adapter.parse_pubid("IEEE Std 802.3-2022").to_s).to eq("IEEE Std 802.3-2022")
    end

    it "keys every designation of the fixture corpus the way the flavor's builder does" do
      written_ids.each do |printed|
        expect(adapter.parse_pubid(printed).to_s).to eq(printed)
      end
    end
  end

  describe "the token" do
    it "never reaches a log line or the crawl report" do
      seed_checkout
      adapter_class.new.run(build_context(adapter_class.new, crawl_options))

      expect(log_io.string).not_to include(token)
      expect(File.read(File.join(output_root, "crawl-report.json"))).not_to include(token)
      expect(File.read(File.join(output_root, "provenance.json"))).not_to include(token)
    end
  end
end

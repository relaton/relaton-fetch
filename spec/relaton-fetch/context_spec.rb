# frozen_string_literal: true

RSpec.describe Relaton::Fetch::Context do
  let(:adapter) { Relaton::Fetch::Adapters::Reference.new }

  describe ".normalize_options" do
    it "applies the pipeline's defaults" do
      options = described_class.normalize_options(adapter, {})

      expect(options.output).to eq(".")
      expect(options.workers).to eq(4)
      expect(options.delay).to eq(0.5)
      expect(options.prune).to be(true)
      expect(options.no_index).to be(false)
      expect(options.extra).to eq({})
    end

    it "accepts string keys and symbol keys alike" do
      options = described_class.normalize_options(adapter, "limit" => 5, workers: 2)

      expect(options.limit).to eq(5)
      expect(options.workers).to eq(2)
    end

    it "takes the adapter's prune policy as the default" do
      expect(described_class.normalize_options(adapter, {}).prune).to be(true)
      expect(described_class.normalize_options(adapter, prune: false).prune).to be(false)
    end

    it "answers the ADAPTER's policy when --prune was not passed, per policy" do
      # The CLI's unset flag arrives as a present `nil`, which is not a decision.
      # Reading the flag's old `true` default as one overrode every `prune :none`
      # dataset: 3gpp, iana, ietf and ids were handed `prune: true`, and a
      # fetcher that is documented to keep every file it ever wrote was asked to
      # delete the corpus a no-op crawl did not rewrite.
      {
        Relaton::Fetch::Adapters::Reference => true,   # prune :guard
        SpecAdapters::PruneAlways => true,             # prune :always
        Relaton::Fetch::Adapters::Iana => false,       # prune :none
      }.each do |klass, expected|
        instance = klass.new
        expect(described_class.normalize_options(instance, {}).prune).to be(expected),
               "#{klass} with no flag"
        expect(described_class.normalize_options(instance, prune: nil).prune).to be(expected),
               "#{klass} with the flag unset"
      end
    end

    it "lets an explicit --prune or --no-prune win over the adapter's policy" do
      iana = Relaton::Fetch::Adapters::Iana.new
      expect(described_class.normalize_options(iana, prune: true).prune).to be(true)

      expect(described_class.normalize_options(adapter, prune: false).prune).to be(false)
    end

    it "takes the adapter's own delay as the default, and lets --delay win" do
      omg = Relaton::Fetch::Adapters::Omg.new

      expect(described_class.normalize_options(omg, {}).delay).to eq(1.2)
      expect(described_class.normalize_options(omg, delay: nil).delay).to eq(1.2)
      expect(described_class.normalize_options(omg, delay: 0.0).delay).to eq(0.0)
      expect(described_class.normalize_options(adapter, delay: nil).delay).to eq(0.5)
    end

    it "clamps the worker count to at least one and the delay to at least zero" do
      options = described_class.normalize_options(adapter, workers: 0, delay: -1)

      expect(options.workers_count).to eq(1)
      expect(options.delay_seconds).to eq(0.0)
    end

    it "parses --since into a date" do
      options = described_class.normalize_options(adapter, since: "2024-05-06")

      expect(options.since_date).to eq(Date.new(2024, 5, 6))
    end

    it "snapshots the options for the run report, positionals names only" do
      options = described_class.normalize_options(
        adapter, extra: { fixture: "rows.yml" }, positionals: { "TOKEN" => "s3cret" },
      )

      snapshot = options.snapshot
      expect(snapshot["extra"]).to eq({ fixture: "rows.yml" })
      expect(snapshot["positionals"]).to eq(["TOKEN"])
      expect(snapshot.to_s).not_to include("s3cret")
    end
  end

  describe ".build" do
    it "builds a context whose parts are all real, per-crawl objects" do
      ctx = described_class.build(adapter, output: output_root, delay: 0)

      expect(ctx.store).to be_a(Relaton::Fetch::Store)
      expect(ctx.http).to be_a(Relaton::Fetch::HTTP)
      expect(ctx.pacer).to be_a(Relaton::Fetch::Pacing::Pacer)
      expect(ctx.governor).to be_a(Relaton::Fetch::Pacing::Governor)
      expect(ctx.telemetry).to be_a(Relaton::Fetch::Telemetry)
      expect(ctx.output_dir).to eq(File.expand_path(output_root))
    end

    it "is its own state: two crawls share nothing" do
      first = described_class.build(adapter, output: output_root)
      second = described_class.build(adapter, output: output_root)

      first.telemetry.increment(:records_seen)

      expect(second.telemetry.count(:records_seen)).to eq(0)
      expect(second.pacer).not_to be(first.pacer)
      expect(second.governor).not_to be(first.governor)
      expect(second.store).not_to be(first.store)
    end

    it "names the repository after the dataset outside GitHub Actions" do
      EnvHelper.with("GITHUB_REPOSITORY" => nil) do
        expect(described_class.build(adapter, output: output_root).repository)
          .to eq("relaton/relaton-data-reference")
      end
    end
  end

  describe "positionals and secrets" do
    let(:secret_adapter) { SpecAdapters::Secretive.new }
    let(:ctx) do
      described_class.build(secret_adapter, { output: output_root,
                                              positionals: { "MODE" => "full", "TOKEN" => "ghp_secret123" } },
                            logger: spec_logger)
    end

    it "answers a declared positional by name" do
      expect(ctx.positional("MODE")).to eq("full")
      expect(ctx.positional("TOKEN")).to eq("ghp_secret123")
    end

    it "refuses an undeclared positional" do
      expect { ctx.positional("NOPE") }
        .to raise_error(Relaton::Fetch::Errors::Error, /declares no positional/)
    end

    it "masks a declared secret out of any text" do
      expect(ctx.mask("clone https://x-oauth-basic:ghp_secret123@github.com/a/b"))
        .to eq("clone https://x-oauth-basic:***@github.com/a/b")
    end

    it "masks a secret out of what the telemetry writes" do
      ctx.telemetry.warn("failed with token ghp_secret123")

      expect(log_io.string).to include("failed with token ***")
      expect(log_io.string).not_to include("ghp_secret123")
    end

    it "reports a required positional that is missing" do
      missing = described_class.build(secret_adapter, output: output_root, positionals: {})

      expect(missing.missing_positionals).to eq(["TOKEN"])
    end
  end

  describe "staging" do
    let(:ctx) { described_class.build(adapter, output: output_root) }

    it "collects the paths a run produced, once each" do
      ctx.stage("/tmp/a")
      ctx.stage("/tmp/a")
      ctx.stage("/tmp/b")

      expect(ctx.staged_paths).to eq(["/tmp/a", "/tmp/b"])
    end

    it "resolves an artifact path inside the output root" do
      expect(ctx.stage_path("last_modified.txt"))
        .to eq(File.join(File.expand_path(output_root), "last_modified.txt"))
    end

    it "names the stage file in the output root" do
      expect(ctx.stage_file).to eq(File.join(File.expand_path(output_root), ".relaton-fetch-stage.txt"))
    end
  end

  describe "#fetch_opts" do
    it "carries what a flavor fetcher takes, and the extra options" do
      ctx = described_class.build(adapter, output: output_root, extra: { "types" => "EN" })

      expect(ctx.fetch_opts).to eq(
        prune: true, format: "yaml", output: File.join(File.expand_path(output_root), "data"),
        types: "EN",
      )
    end

    it "names data/ as the output, never the repository root" do
      ctx = described_class.build(adapter, output: output_root)

      expect(ctx.fetch_opts[:output]).to eq(File.join(File.expand_path(output_root), "data"))
    end

    it "follows a source's own subdirectory" do
      ctx = described_class.build(adapter, output: output_root)

      expect(ctx.fetch_opts("data/projects")[:output])
        .to eq(File.join(File.expand_path(output_root), "data", "projects"))
    end

    it "carries no uniform flag a flavor fetcher does not take" do
      # `Relaton::Core::DataFetcher.fetch` raises on an unknown keyword, so
      # `--force` and `--limit` must stop at the pipeline: in this mode `--limit`
      # bounds the sources, and neither reaches the flavor's crawl.
      ctx = described_class.build(adapter, output: output_root, limit: 5, force: true)

      expect(ctx.fetch_opts).not_to include(:force)
      expect(ctx.fetch_opts).not_to include(:limit)
    end

    it "follows --no-prune" do
      ctx = described_class.build(adapter, output: output_root, prune: false)

      expect(ctx.fetch_opts[:prune]).to be(false)
    end

    it "hands a flavor fetcher the ADAPTER's prune policy, per policy" do
      # What the W4 cutover found: the flag's `true` default reached every
      # `prune :none` dataset as `prune: true`, and the flavor fetcher pruned
      # behind the pipeline's back, contrary to what the adapter declares and
      # what its repository's own crawler did.
      {
        Relaton::Fetch::Adapters::Reference => true,   # prune :guard
        SpecAdapters::PruneAlways => true,             # prune :always
        Relaton::Fetch::Adapters::Iana => false,       # prune :none
      }.each do |klass, expected|
        ctx = described_class.build(klass.new, output: output_root)

        expect(ctx.fetch_opts[:prune]).to be(expected), "#{klass} with no flag"
      end
    end

    it "hands a flavor fetcher the prune the operator asked for, over the policy" do
      ctx = described_class.build(Relaton::Fetch::Adapters::Iana.new,
                                  output: output_root, prune: true)

      expect(ctx.fetch_opts[:prune]).to be(true)
    end
  end

  describe "#run_subprocess" do
    it "runs a command in the output root and returns its status" do
      ctx = described_class.build(adapter, output: output_root)

      status = ctx.run_subprocess([RbConfig.ruby, "-e", "exit 0"])
      expect(status).to be_a(Process::Status)
      expect(status.success?).to be(true)
    end

    it "raises when the command fails" do
      ctx = described_class.build(adapter, output: output_root)

      expect { ctx.run_subprocess([RbConfig.ruby, "-e", "exit 3"]) }
        .to raise_error(Relaton::Fetch::Errors::Error, /failed/)
    end

    it "passes a child Gemfile as BUNDLE_GEMFILE, for a pubid-v1 derivation" do
      ctx = described_class.build(adapter, output: output_root, logger: spec_logger)
      File.write(File.join(output_root, "Gemfile.legacy"), "source 'https://rubygems.org'\n")

      ctx.run_subprocess([RbConfig.ruby, "-e", "puts ENV['BUNDLE_GEMFILE']"],
                         gemfile: "Gemfile.legacy")
      expect(log_io.string).to include("Gemfile.legacy")
    end

    it "masks a secret out of the command it logs" do
      secretive = SpecAdapters::Secretive.new
      ctx = described_class.build(secretive, { output: output_root,
                                                positionals: { "TOKEN" => "ghp_secret123" } },
                                  logger: spec_logger)

      ctx.run_subprocess([RbConfig.ruby, "-e", "exit 0", "ghp_secret123"])

      expect(log_io.string).not_to include("ghp_secret123")
      expect(log_io.string).to include("***")
    end
  end
end

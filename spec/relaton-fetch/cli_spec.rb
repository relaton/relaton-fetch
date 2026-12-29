# frozen_string_literal: true

RSpec.describe Relaton::Fetch::CLI do
  def run(*argv)
    described_class.start(argv)
  end

  describe "list" do
    it "prints the datasets it can crawl" do
      expect { run("list") }.to output(/DATASET\s+DISPLAY/).to_stdout
    end

    it "hides a spec-only adapter" do
      expect { run("list") }.not_to output(/reference/).to_stdout
    end

    it "shows a spec-only adapter under --all" do
      expect { run("list", "--all") }.to output(/reference/).to_stdout
    end

    it "shows the repository slug an adapter also answers to" do
      expect { run("list") }.to output(/bipm-metrologia \(rawdata-bipm-metrologia\)/).to_stdout
    end

    it "skips an adapter whose flavor the installed relaton does not carry" do
      path = File.expand_path("../fixtures/adapters/missing_flavor.rb", __dir__)
      Relaton::Fetch::Adapters.autoload(:MissingFlavorFixture, path)

      expect { run("list") }
        .to output(/adapter MissingFlavorFixture unavailable/).to_stderr
        .and output(/DATASET\s+DISPLAY/).to_stdout
    ensure
      Relaton::Fetch::Adapters.module_eval { remove_const(:MissingFlavorFixture) }
    end
  end

  describe "version" do
    it "prints the gem version" do
      expect { run("version") }.to output(/#{Regexp.escape(Relaton::Fetch::VERSION)}/).to_stdout
    end
  end

  describe "an unknown dataset" do
    it "exits non-zero" do
      status = nil
      begin
        run("nope")
      rescue SystemExit => e
        status = e.status
      end

      expect(status).to eq(1)
    end

    it "prints the datasets that do exist" do
      expect do
        begin
          run("nope")
        rescue SystemExit
          nil
        end
      end.to output(/unknown dataset `nope`.*Available datasets/m).to_stderr
    end

    it "lists the repository slugs beside their datasets" do
      expect do
        begin
          run("nope")
        rescue SystemExit
          nil
        end
      end.to output(/bipm-metrologia \(rawdata-bipm-metrologia\)/).to_stderr
    end
  end

  describe "help" do
    it "lists the uniform flags and the dataset's own options" do
      expect { run("crawl", "reference", "--help") }
        .to output(/\[--output=OUTPUT\].*\[--limit=N\].*\[--resume\].*\[--skip-existing\].*\[--force\]/m).to_stdout
      expect { run("crawl", "reference", "--help") }
        .to output(/\[--index-name=INDEX_NAME\].*\[--no-index\].*\[--dry-run\].*\[--fixture=FIXTURE\]/m).to_stdout
    end

    it "leaves an unset --delay to the adapter" do
      cli = described_class.new([], {}, {})

      expect(described_class.commands["crawl"].options[:delay].default).to be_nil
      expect(cli.context_options(Relaton::Fetch::Adapters::Omg)[:delay]).to be_nil
    end

    it "names the dataset's declared positional arguments" do
      expect { run("crawl", "reference", "--help") }
        .to output(/Crawl the Reference/).to_stdout
    end
  end

  describe "crawl" do
    it "crawls the reference adapter into --output" do
      expect do
        run("reference", "--output", output_root, "--fixture", reference_fixture, "--delay", "0")
      end.to output(/crawled reference: 11 written/).to_stdout
      expect(output_files).to include("crawl-report.json", "index-v2.yaml", "provenance.json")
    end

    it "crawls a dataset whose flavor is available while another's is not" do
      path = File.expand_path("../fixtures/adapters/missing_flavor.rb", __dir__)
      Relaton::Fetch::Adapters.autoload(:MissingFlavorFixture, path)

      expect do
        expect do
          run("reference", "--output", output_root, "--fixture", reference_fixture, "--delay", "0")
        end.to output(/crawled reference: 11 written/).to_stdout
      end.not_to output(/unavailable/).to_stderr
    ensure
      Relaton::Fetch::Adapters.module_eval { remove_const(:MissingFlavorFixture) }
    end

    it "takes the dataset in the first position (the fleet's fetch command)" do
      expect do
        run("reference", "--output", output_root, "--fixture", reference_fixture,
            "--delay", "0", "--limit", "2")
      end.to output(/2 written/).to_stdout
      expect(Dir[File.join(output_root, "data", "*.yaml")].size).to eq(2)
    end

    it "honours --no-index" do
      expect do
        run("crawl", "reference", "--output", output_root, "--fixture", reference_fixture,
            "--delay", "0", "--no-index")
      end.to output(/crawled reference/).to_stdout
      expect(Dir[File.join(output_root, "index-v*")]).to be_empty
    end

    describe "when records fail" do
      let(:available) { { "id" => "ISO 9001:2015", "file" => "iso-9001-2015.yaml" } }

      def failing(number)
        { "id" => "ISO #{number}:2026", "fail" => "the page changed" }
      end

      def crawl(*rows)
        fixture = File.join(output_root, "catalogue", "rows.yml")
        FileUtils.mkdir_p(File.dirname(fixture))
        FileUtils.cp_r(File.join(File.dirname(reference_fixture), "records"), File.dirname(fixture))
        File.write(fixture, { "rows" => rows }.to_yaml)
        run("reference", "--output", output_root, "--fixture", fixture, "--delay", "0")
      end

      it "exits non-zero when more than half of them failed, after it wrote the report" do
        expect do
          expect { crawl(available, failing(1), failing(2)) }
            .to raise_error(SystemExit) { |exit| expect(exit.status).to eq(1) }
        end.to output(/crawled reference: 1 written, 0 skipped, 2 failed/).to_stdout
           .and output(/2 of 3 records failed/).to_stderr
        expect(output_files).to include("crawl-report.json", "index-v2.yaml")
      end

      it "succeeds when half of them failed" do
        expect { crawl(available, failing(1)) }
          .to output(/1 written, 0 skipped, 1 failed/).to_stdout
      end
    end

    it "names the failed sources of a passthrough crawl" do
      ctx = build_context(SpecAdapters::Bulk.new)
      ctx.telemetry.increment(:records_seen)
      ctx.telemetry.record(:failed, { "id" => "bulk" })

      expect(described_class.new([], {}, {}).failure_line(ctx, ctx.telemetry))
        .to eq("1 of 1 source(s) failed")
    end

    it "reports a passthrough crawl in the units that mode counts" do
      # A passthrough source writes its own tree, so "records written" is not
      # what it did: the workflow log has to read files and sources.
      ctx = build_context(SpecAdapters::Bulk.new)
      SpecAdapters::Bulk.new.run(ctx)

      line = described_class.new([], {}, {}).report_line(ctx, ctx.telemetry)

      expect(line).to eq("crawled bulk: 2 files written by 2 of 2 source(s), " \
                         "0 failed, 0 unindexed")
    end

    it "marks a dry run" do
      ctx = build_context(SpecAdapters::Bulk.new, dry_run: true)
      SpecAdapters::Bulk.new.run(ctx)

      expect(described_class.new([], {}, {}).report_line(ctx, ctx.telemetry))
        .to end_with("(dry run)")
    end
  end

  describe "positionals" do
    # The Registry reads the Adapters namespace, so the adapter under test is
    # registered there for the length of the example.
    around do |example|
      Relaton::Fetch::Adapters.const_set(:SecretiveFixture, SpecAdapters::Secretive)
      example.run
    ensure
      Relaton::Fetch::Adapters.module_eval { remove_const(:SecretiveFixture) }
    end

    it "refuses a crawl whose required positional is missing" do
      expect do
        begin
          run("secretive", "--output", output_root)
        rescue SystemExit
          nil
        end
      end.to output(/missing required argument\(s\): TOKEN/).to_stderr
    end

    it "passes the declared positionals to the adapter, in declaration order" do
      adapter = SpecAdapters::Secretive.new
      ctx = Relaton::Fetch::Context.build(
        adapter,
        { output: output_root, positionals: { "MODE" => "full", "TOKEN" => "ghp_x" } },
        logger: spec_logger,
      )

      expect(ctx.positional("MODE")).to eq("full")
      expect(ctx.positional("TOKEN")).to eq("ghp_x")
    end

    it "splits a secrets.args string carrying several positionals" do
      # iec receives `mode KEY SECRET` as ONE space-separated string from the
      # shared workflow; each word maps to the next declared positional.
      values = described_class.new.positionals_for(SpecAdapters::Secretive, ["full ghp_x"])
      expect(values.keys).to eq(%w[MODE TOKEN])
      expect(values.values).to eq(["full", "ghp_x"])
    end

    it "passes a shaped optional positional over to the next argument when a word does not match" do
      # iso's scheduled run: its `args` is empty, so the token is the only word
      # and must not be read as the optional source name.
      cli = described_class.new
      values = cli.positionals_for(SpecAdapters::Shaped, ["ghp_x"])
      expect(values).to eq("GITHUB_TOKEN" => "ghp_x")

      values = cli.positionals_for(SpecAdapters::Shaped, ["iso-open-data-all", "ghp_x"])
      expect(values).to eq("SOURCE" => "iso-open-data-all", "GITHUB_TOKEN" => "ghp_x")
    end

    it "never maps a word that matches nobody, so a shaped required argument stays missing" do
      cli = described_class.new
      expect(cli.positionals_for(SpecAdapters::TokenOnly, ["not-a-token"])).to be_empty
      expect(cli.positionals_for(SpecAdapters::TokenOnly, ["ghp_abc123"]))
        .to eq("TOKEN" => "ghp_abc123")
    end
  end

  describe "index" do
    it "rebuilds the index over data/ without crawling" do
      FileUtils.mkdir_p(File.join(output_root, "data"))
      File.write(File.join(output_root, "data", "iso-9001-2015.yaml"),
                 SpecAdapters.iso_item("ISO 9001:2015").to_yaml)

      expect { run("index", "reference", "--output", output_root) }
        .to output(/built .*index-v2.yaml \(1 rows\)/).to_stdout
      expect(File.exist?(File.join(output_root, "index-v2.yaml"))).to be(true)
    end

    it "rebuilds an index a crawl would have left alone" do
      # The state a crawl of a `skip_unchanged_index` dataset skips in: the
      # committed index already covers the corpus, and its manifest agrees. The
      # decision to skip belongs to a *crawl* (`Adapter#build_index`); `index`
      # builds straight through the IndexBuilder, so it never consults it.
      FileUtils.mkdir_p(File.join(output_root, "data"))
      File.write(File.join(output_root, "data", "iso-9001-2015.yaml"),
                 SpecAdapters.iso_item("ISO 9001:2015").to_yaml)
      run("index", "reference", "--output", output_root)
      index = File.join(output_root, "index-v2.yaml")
      FileUtils.touch([index, index.sub(/\.yaml\z/, ".zip")], mtime: Time.at(0))

      expect { run("index", "reference", "--output", output_root) }
        .to output(/built .*index-v2.yaml \(1 rows\)/).to_stdout
      expect(File.mtime(index).to_i).not_to be_zero
    end
  end

  describe "check" do
    it "passes on a clean corpus" do
      FileUtils.mkdir_p(File.join(output_root, "data"))
      File.write(File.join(output_root, "data", "iso-9001-2015.yaml"),
                 SpecAdapters.iso_item("ISO 9001:2015").to_yaml)

      expect { run("check", "reference", "--output", output_root) }
        .to output(/1 records checked, 0 failed/).to_stdout
    end

    it "fails on a mutated record, reporting the file and the field" do
      FileUtils.mkdir_p(File.join(output_root, "data"))
      path = File.join(output_root, "data", "iso-9001-2015.yaml")
      File.write(path, SpecAdapters.iso_item("ISO 9001:2015").to_yaml.sub(/^docnumber: .*/, "docnumber: 9001"))

      expect { run("check", "reference", "--output", output_root) }.to raise_error(SystemExit)
      expect do
        begin
          run("check", "reference", "--output", output_root)
        rescue SystemExit
          nil
        end
      end.to output(/data\/iso-9001-2015\.yaml: docnumber/).to_stderr
    end
  end
end

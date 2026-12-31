# frozen_string_literal: true

RSpec.describe Relaton::Fetch::Adapter do
  describe "the declaration DSL" do
    it "stores declarations in a frozen hash" do
      expect(Relaton::Fetch::Adapters::Reference.settings).to be_frozen
    end

    # A worker reads the memo a class instance variable holds, and Ruby lets it
    # only when the value is shareable: a plain `freeze` leaves the String a
    # `dataset "cen"` declaration puts in the hash mutable, and the first worker
    # to ask an adapter what it declares raises Ractor::IsolationError.
    if defined?(Ractor)
      it "keeps every adapter's declarations shareable" do
        unshareable = Relaton::Fetch::Adapters.constants.filter_map do |name|
          adapter = Relaton::Fetch::Adapters.const_get(name)
          next unless adapter.is_a?(Class) && adapter < Relaton::Fetch::Adapter

          name unless Ractor.shareable?(adapter.settings)
        end

        expect(unshareable).to be_empty
      end

      it "answers its declarations from a non-main Ractor" do
        ractor = Ractor.new(Relaton::Fetch::Adapters::Reference) do |adapter|
          [adapter.settings[:dataset], adapter.settings[:mode]]
        end

        # Ractor#take is Ractor#value from Ruby 4.0 (the port refactor).
        declared = Ractor.method_defined?(:value) ? ractor.value : ractor.take

        expect(declared).to eq(["reference", :enumerable])
      end
    end

    it "replaces the settings hash rather than mutating it" do
      before = SpecAdapters::Bulk.settings
      expect(before[:tombstones]).to be(true)

      SpecAdapters::Bulk.tombstones false
      expect(before[:tombstones]).to be(true)
      expect(SpecAdapters::Bulk.settings).not_to be(before)
      expect(SpecAdapters::Bulk.settings[:tombstones]).to be(false)
    ensure
      SpecAdapters::Bulk.tombstones true
    end

    it "inherits a parent's declarations and lets a child override one" do
      child = Class.new(SpecAdapters::Bulk) { dataset "bulk-child" }

      expect(child.settings[:mode]).to eq(:passthrough)
      expect(child.settings[:sources]).to eq(SpecAdapters::Bulk.settings[:sources])
      expect(child.settings[:dataset]).to eq("bulk-child")
      expect(SpecAdapters::Bulk.settings[:dataset]).to eq("bulk")
    end

    it "slugs a printed designation the CEN way" do
      expect(described_class.slug_for("EN 285:2015+A1:2021")).to eq("en-285-2015-plus-a1-2021")
      expect(described_class.slug_for("ISO/IEC 27001:2022")).to eq("iso-iec-27001-2022")
    end

    it "keeps pubid_flavor and index_name optional" do
      expect(SpecAdapters::Raw.settings[:pubid_flavor]).to be_nil
      expect(SpecAdapters::Raw.settings[:index_name]).to be_nil
      expect(SpecAdapters::Raw.pubid_class).to be_nil
      expect { Relaton::Fetch::Registry.validate! }.not_to raise_error
    end
  end

  describe "the index key of a record" do
    it "is the parsed designation itself, unchanged, unless the adapter says otherwise" do
      # A dataset whose printed id says everything the record says needs no
      # override: the key is the parse, and the same object comes back.
      pubid = Pubid::Iso::Identifier.parse("ISO 9001:2015")

      expect(Relaton::Fetch::Adapters::Reference.new.index_pubid(pubid, nil))
        .to equal(pubid)
    end
  end

  describe "the pipeline never raises for one bad record" do
    it "counts and lists a record whose fetch fails" do
      ctx = crawl_reference_now

      expect(ctx.telemetry.count(:records_failed)).to eq(1)
      expect(ctx.telemetry.list(:failed).first).to include("id" => "ISO 99999:2026")
    end

    def crawl_reference_now
      adapter = Relaton::Fetch::Adapters::Reference.new
      ctx = build_context(adapter, extra: { fixture: reference_fixture })
      adapter.run(ctx)
      ctx
    end
  end

  describe "name collisions" do
    it "gives the second document a digest of its own id, and counts it" do
      adapter = SpecAdapters::Colliding.new
      ctx = build_context(adapter)
      adapter.run(ctx)

      expect(ctx.store.names.size).to eq(2)
      expect(ctx.telemetry.count(:collisions)).to eq(1)
      expect(ctx.store.names).to include(match(/\A[a-z0-9-]+-[0-9a-f]{8}\z/))
    end
  end

  describe "names longer than the file system allows" do
    it "cuts the name and suffixes a digest of the full name (relaton-fetch#45)" do
      adapter = SpecAdapters::LongName.new
      ctx = build_context(adapter)
      adapter.run(ctx)

      name = ctx.store.names.first
      expect(ctx.telemetry.count(:records_written)).to eq(1)
      expect(name.bytesize).to be <= Relaton::Fetch::Adapter::MAX_FILE_NAME_BYTES
      expect(name).to match(/-[0-9a-f]{8}\z/)
    end

    it "removes the file a bounded rename supersedes, when it holds the same designation (relaton-fetch#53)" do
      adapter = SpecAdapters::StoredLongName.new
      ctx = build_context(adapter)
      old_name = "a" * 220
      ctx.store.write(old_name, SpecAdapters.iso_item("ISO 1000:2015").to_yaml)
      expect(ctx.store.exist?(old_name)).to be(true)

      adapter.run(ctx)

      expect(ctx.store.exist?(old_name)).to be(false)
      expect(ctx.store.names.size).to eq(1)
      expect(ctx.store.names.first).to match(/-[0-9a-f]{8}\z/)
    end

    it "keeps an unbounded file that holds another designation (relaton-fetch#53)" do
      adapter = SpecAdapters::StoredLongName.new
      ctx = build_context(adapter)
      old_name = "a" * 220
      ctx.store.write(old_name, SpecAdapters.iso_item("ISO 9999:2015").to_yaml)

      adapter.run(ctx)

      expect(ctx.store.exist?(old_name)).to be(true)
    end
  end

  describe "the stage file" do
    it "lists every path the run produced, relative to the output root" do
      ctx = crawl_reference_now_for_stage

      lines = File.read(ctx.stage_file, encoding: "UTF-8").lines.map(&:chomp)
      expect(lines).to include("provenance.json", "crawl-report.json")
      expect(lines).to include("index-v2.yaml", "index-v2.zip", "index-v2.release.json")
      expect(lines).to include("index-v1.yaml")
      expect(lines.any? { |l| l.start_with?("data/") }).to be(true)
      expect(lines).not_to include(".relaton-fetch-stage.txt")
    end

    def crawl_reference_now_for_stage
      adapter = Relaton::Fetch::Adapters::Reference.new
      ctx = build_context(adapter, extra: { fixture: reference_fixture })
      adapter.run(ctx)
      ctx
    end
  end

  describe "mode :passthrough" do
    let(:adapter) { SpecAdapters::Bulk.new }
    let(:ctx) { build_context(adapter) }

    it "yields one synthetic record per declared source" do
      records = adapter.enumerate(ctx)

      expect(records.map(&:printed_id)).to eq(%w[alpha beta])
      expect(records.first.raw).to eq("source" => "alpha", "output_subdir" => nil)
      expect(records.last.raw).to eq("source" => "beta", "output_subdir" => "data/projects")
    end

    it "counts what landed in data/ from the filesystem, subdirectories included" do
      adapter.run(ctx)

      expect(ctx.telemetry.count(:sources_fetched)).to eq(2)
      expect(ctx.telemetry.count(:files_written)).to eq(2)
      expect(Dir[File.join(output_root, "data", "**", "*.yaml")].size).to eq(2)
    end

    it "builds the index over the files the sources wrote" do
      adapter.run(ctx)

      expect(File.exist?(File.join(output_root, "index-v2.yaml"))).to be(true)
      expect(ctx.telemetry.count(:records_unindexed)).to eq(0)
    end

    it "reports a source that raises, and fetches the next" do
      ctx = build_context(SpecAdapters::HalfBrokenBulk.new)
      SpecAdapters::HalfBrokenBulk.new.run(ctx)

      expect(ctx.telemetry.count(:records_failed)).to eq(1)
      expect(ctx.telemetry.count(:sources_fetched)).to eq(1)
      expect(log_io.string).to include("broken")
    end

    it "refuses the corpus when validate_corpus says so" do
      empty = build_context(SpecAdapters::EmptyBulk.new)

      expect { SpecAdapters::EmptyBulk.new.run(empty) }
        .to raise_error(Relaton::Fetch::Errors::ValidationError, /nothing was written/)
    end

    it "runs no source under --dry-run, and writes nothing at all" do
      # A passthrough source writes its whole tree itself — the flavor's fetcher
      # has no dry-run of its own — so not running it is the only way the run
      # can keep the "dry-run writes nothing" promise. It is also the pre-flight
      # a data repository's workflow is verified with, so it has to hold, and
      # `validate_corpus` has no corpus of this run's to look at.
      ctx = build_context(SpecAdapters::EmptyBulk.new, dry_run: true)

      expect { SpecAdapters::EmptyBulk.new.run(ctx) }.not_to raise_error
      expect(ctx.telemetry.count(:records_seen)).to eq(1)
      expect(ctx.telemetry.count(:sources_fetched)).to eq(0)
      expect(output_files).to be_empty
      expect(log_io.string).to include("source nothing: fetching in bulk")
    end

    it "names each source, its prune state and the directory it writes into" do
      SpecAdapters::Bulk.new.run(ctx)

      expect(log_io.string).to include("source alpha: fetching in bulk (prune: true, " \
                                       "output: #{File.join(output_root, 'data')})")
    end
  end

  describe "mode :index_only" do
    it "crawls nothing and builds the index over data/" do
      adapter = SpecAdapters::IndexOnly.new
      ctx = build_context(adapter)
      FileUtils.mkdir_p(ctx.store.dir)
      File.write(File.join(ctx.store.dir, "iso-9001-2015.yaml"),
                 SpecAdapters.iso_item("ISO 9001:2015").to_yaml)

      expect(adapter.enumerate(ctx)).to eq([])

      adapter.run(ctx)

      expect(ctx.telemetry.count(:records_seen)).to eq(0)
      expect(File.exist?(File.join(output_root, "index-v2.yaml"))).to be(true)
      expect(File.read(File.join(output_root, "index-v2.yaml"))).to include("pubid:iso")
    end

    it "never prunes, whatever the policy: it enumerated nothing by design" do
      # Every record on disk would read as an orphan; with `prune :always` the
      # run would delete the whole corpus.
      klass = Class.new(SpecAdapters::IndexOnly) { prune :always }
      adapter = klass.new
      ctx = build_context(adapter)
      FileUtils.mkdir_p(ctx.store.dir)
      record = File.join(ctx.store.dir, "iso-9001-2015.yaml")
      File.write(record, SpecAdapters.iso_item("ISO 9001:2015").to_yaml)

      adapter.run(ctx)

      expect(File.exist?(record)).to be(true)
      expect(ctx.telemetry.count(:records_pruned)).to be_zero
      expect(ctx.telemetry.count(:prune_refused)).to be_zero
      expect(File.exist?(File.join(output_root, "tombstones.yaml"))).to be(false)
      expect(File.read(File.join(output_root, "index-v2.yaml"))).to include("iso-9001-2015")
    end
  end

  describe "crawl false" do
    it "runs neither prepare nor enumerate nor after_crawl" do
      klass = Class.new(SpecAdapters::NoCrawl) do
        attr_reader :prepared, :enumerated, :after

        def prepare(ctx)
          @prepared = true
        end

        def enumerate(ctx)
          @enumerated = true
          []
        end

        def after_crawl(ctx)
          @after = true
        end
      end
      adapter = klass.new
      adapter.run(build_context(adapter))

      expect(adapter.prepared).to be_nil
      expect(adapter.enumerated).to be_nil
      expect(adapter.after).to be_nil
    end
  end

  describe "#complete?" do
    # An adapter whose own option bounds the crawl (cen's --committee) says so
    # here, and the prune step never runs — rather than the guard refusing it
    # with advice that would delete most of the corpus.
    it "keeps every record when the adapter declares the enumeration partial" do
      klass = Class.new(SpecAdapters::IndexOnly) do
        prune :always

        def complete?(ctx)
          false
        end
      end
      adapter = klass.new
      ctx = build_context(adapter)
      FileUtils.mkdir_p(ctx.store.dir)
      orphan = File.join(ctx.store.dir, "orphan.yaml")
      File.write(orphan, "id: orphan\n")

      adapter.run(ctx)

      expect(File.exist?(orphan)).to be(true)
      expect(ctx.telemetry.count(:records_pruned)).to be_zero
      expect(ctx.telemetry.count(:prune_refused)).to be_zero
    end

    it "is the pipeline's own answer by default: a bounded crawl is partial" do
      adapter = SpecAdapters::IndexOnly.new
      ctx = build_context(adapter, limit: 3)

      expect(adapter.complete?(ctx)).to be(false)
      ctx.options.limit = nil
      expect(adapter.complete?(ctx)).to be(true)
    end
  end

  describe "a committed index-v1 is never touched" do
    it "leaves index-v1.yaml alone when derives_v1 is false" do
      adapter = SpecAdapters::IndexOnly.new
      ctx = build_context(adapter)
      FileUtils.mkdir_p(ctx.store.dir)
      File.write(File.join(ctx.store.dir, "iso-9001-2015.yaml"),
                 SpecAdapters.iso_item("ISO 9001:2015").to_yaml)
      committed = File.join(output_root, "index-v1.yaml")
      File.write(committed, "---\n- :id: ISO 9001:2015\n  :file: data/iso-9001-2015.yaml\n")

      adapter.run(ctx)

      expect(File.read(committed)).to eq("---\n- :id: ISO 9001:2015\n  :file: data/iso-9001-2015.yaml\n")
    end
  end

  describe "prune_unwritten" do
    it "deletes the data files this run did not write, above the guard's threshold" do
      klass = Class.new(SpecAdapters::Bulk) { prune_unwritten true; prune :always }
      adapter = klass.new
      ctx = build_context(adapter)
      FileUtils.mkdir_p(ctx.store.dir)
      stale = File.join(ctx.store.dir, "stale.yaml")
      File.write(stale, "id: stale\n")
      File.utime(Time.now - 3600, Time.now - 3600, stale)

      adapter.run(ctx)

      expect(File.exist?(stale)).to be(false)
      expect(ctx.telemetry.count(:records_pruned)).to eq(1)
    end

    # A flavor fetcher that skips a byte-identical write keeps the old file, so
    # its mtime predates the run although the fetcher saw it. The adapter names
    # the paths it processed, and only what is outside that ledger is stale —
    # whatever either file's mtime says.
    it "deletes what is outside the ledger the adapter answers, not what is merely old" do
      klass = Class.new(SpecAdapters::Bulk) do
        prune_unwritten true
        prune :always
        attr_writer :written

        # The ledger a flavor fetcher keeps: what it processed before this run
        # and every path its sources wrote in it (`Bulk` writes `beta` at the
        # top of `data/` and `alpha` under `data/projects/`).
        def fetch(record, ctx)
          super
          source = record.raw["source"]
          target = source == "beta" ? ctx.store.dir : File.join(ctx.store.dir, "projects")
          @written << File.join(target, "#{source}.yaml")
        end

        def written_paths(_ctx)
          @written
        end
      end
      adapter = klass.new
      ctx = build_context(adapter)
      FileUtils.mkdir_p(ctx.store.dir)
      seen = File.join(ctx.store.dir, "seen.yaml")
      File.write(seen, "id: seen\n")
      File.utime(Time.now - 3600, Time.now - 3600, seen)
      fresh = File.join(ctx.store.dir, "fresh-but-unseen.yaml")
      File.write(fresh, "id: unseen\n")
      adapter.written = [seen]

      adapter.run(ctx)

      expect(File.exist?(seen)).to be(true)
      expect(File.exist?(fresh)).to be(false)
      expect(ctx.telemetry.count(:records_pruned)).to eq(1)
    end
  end
end

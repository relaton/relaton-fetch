# frozen_string_literal: true

RSpec.describe Relaton::Fetch::Registry do
  describe ".adapter_classes" do
    it "loads every autoload line under Relaton::Fetch::Adapters" do
      classes = described_class.adapter_classes

      expect(classes).to include(Relaton::Fetch::Adapters::Reference)
      classes.each do |klass|
        expect(klass.superclass).to eq(Relaton::Fetch::Adapter)
        expect(klass.settings[:dataset]).to be_a(String)
      end
    end

    it "autoloads every file under lib/relaton-fetch/adapters/ — no file is forgotten" do
      dir = File.expand_path("../../lib/relaton-fetch/adapters", __dir__)
      # Only the adapter files: a ported dataset keeps its fetcher's own modules
      # in a directory beside its adapter file (`adapters/adobe/docid.rb`), and
      # those load from the adapter's own autoload lines, not from here.
      files = Dir[File.join(dir, "*.rb")].map { |f| File.basename(f, ".rb") }
      declared = Relaton::Fetch::Adapters.constants(false).map { |c| underscore(c.to_s) }
      source = File.read(File.expand_path("../../lib/relaton-fetch/adapters.rb", __dir__), encoding: "UTF-8")
      autoload_lines = source.scan(/autoload\s+:(\w+)/).flatten.map { |c| underscore(c) }

      expect(declared.sort).to eq(files.sort)
      expect(autoload_lines.sort).to eq(files.sort)
    end

    def underscore(name)
      name.gsub(/([a-z\d])([A-Z])/, '\1_\2').downcase
    end
  end

  describe ".adapter_classes when a flavor is unavailable" do
    # The adapter under test raises LoadError when its file loads — what
    # `require "relaton/api"` does on a relaton release that predates the
    # flavor (relaton/relaton#958). The enumeration must skip it, not abort:
    # every dataset's crawl shares it.
    around do |example|
      path = File.expand_path("../fixtures/adapters/missing_flavor.rb", __dir__)
      Relaton::Fetch::Adapters.autoload(:MissingFlavorFixture, path)
      example.run
    ensure
      Relaton::Fetch::Adapters.module_eval { remove_const(:MissingFlavorFixture) }
    end

    it "skips it with a warning, and keeps the adapters that can be loaded" do
      classes = nil
      expect { classes = described_class.adapter_classes }
        .to output(/adapter MissingFlavorFixture unavailable: cannot load such file -- relaton\/no_such_flavor — skipped/)
        .to_stderr

      expect(classes).to include(Relaton::Fetch::Adapters::Reference)
      expect(classes.map { |klass| klass.settings[:dataset] }).not_to include("missing-flavor")
    end

    it "still validates the datasets that can be loaded" do
      expect { described_class.validate! }
        .to output(/MissingFlavorFixture unavailable/).to_stderr
    end
  end

  describe ".validate!" do
    it "accepts the declared adapters" do
      expect(described_class.validate!).to be(true)
    end

    # A spec registers a throwaway adapter as a constant of the namespace the
    # Registry reads (a Registry reads the namespace, so there is nothing to
    # stub: the only way to add one is to add one).
    def with_registered(name, klass)
      Relaton::Fetch::Adapters.const_set(name, klass)
      yield
    ensure
      Relaton::Fetch::Adapters.module_eval { remove_const(name) }
    end

    it "rejects a duplicated dataset slug" do
      duplicate = Class.new(Relaton::Fetch::Adapters::Reference) { dataset "reference" }

      with_registered(:DuplicateFixture, duplicate) do
        expect { described_class.validate! }.to raise_error(Relaton::Fetch::Errors::Error, /both declare dataset/)
      end
    end

    it "rejects a malformed dataset slug" do
      bad = Class.new(Relaton::Fetch::Adapters::Reference) do
        dataset "Not A Slug"
        pubid_flavor :Iso
      end

      with_registered(:BadSlugFixture, bad) do
        expect { described_class.validate! }
          .to raise_error(Relaton::Fetch::Errors::Error, /declares no dataset slug/)
      end
    end

    it "rejects a pubid flavor that does not exist" do
      # Its own slug, so the duplicate-dataset check cannot fire first.
      bad = Class.new(Relaton::Fetch::Adapters::Reference) do
        dataset "bad-flavor-fixture"
        pubid_flavor :NoSuchFlavor
      end

      with_registered(:BadFlavorFixture, bad) do
        expect { described_class.validate! }
          .to raise_error(Relaton::Fetch::Errors::Error, /pubid_flavor :NoSuchFlavor/)
      end
    end

    it "rejects a passthrough adapter that declares no sources and implements no fetch" do
      # The instance-API shape (itu) declares no sources AND drives the fetcher
      # itself; a passthrough with neither is a declaration that forgot them.
      forgetful = Class.new(Relaton::Fetch::Adapter) do
        dataset "forgetful-fixture"
        mode :passthrough
        pubid_flavor :Iso
      end

      with_registered(:ForgetfulFixture, forgetful) do
        expect { described_class.validate! }
          .to raise_error(Relaton::Fetch::Errors::Error, /no sources, and implements no fetch/)
      end
    end

    it "accepts a passthrough adapter that declares no sources because it drives the fetcher itself" do
      expect(Relaton::Fetch::Adapters::Itu.settings[:sources]).to be_empty
      expect(Relaton::Fetch::Adapters::Itu.instance_method(:fetch).owner)
        .to be(Relaton::Fetch::Adapters::Itu)
    end

    it "rejects a repo slug that is another adapter's dataset slug" do
      bad = Class.new(Relaton::Fetch::Adapter) do
        dataset "repo-clash-fixture"
        repo_slug "reference"
      end

      with_registered(:RepoClashFixture, bad) do
        expect { described_class.validate! }
          .to raise_error(Relaton::Fetch::Errors::Error, /another adapter's dataset slug/)
      end
    end

    it "rejects a repo slug another adapter already declares" do
      first = Class.new(Relaton::Fetch::Adapter) do
        dataset "repo-first-fixture"
        repo_slug "shared-repo-fixture"
      end
      second = Class.new(Relaton::Fetch::Adapter) do
        dataset "repo-second-fixture"
        repo_slug "shared-repo-fixture"
      end

      with_registered(:RepoFirstFixture, first) do
        with_registered(:RepoSecondFixture, second) do
          expect { described_class.validate! }
            .to raise_error(Relaton::Fetch::Errors::Error, /both declare repo_slug/)
        end
      end
    end
  end

  describe "lookups" do
    it "finds an adapter by slug" do
      expect(described_class["reference"]).to eq(Relaton::Fetch::Adapters::Reference)
    end

    it "finds it by a repository slug the adapter declares, as the shared workflow names it" do
      # relaton/rawdata-bipm-metrologia is not `relaton-data-*`, so the workflow
      # hands the CLI the whole repository name: the declared repo slug is what
      # makes the scheduled run reach the adapter with no `dataset` input.
      expect(described_class["rawdata-bipm-metrologia"])
        .to eq(Relaton::Fetch::Adapters::BipmMetrologia)
      expect(described_class.fetch!("rawdata-bipm-metrologia"))
        .to eq(described_class.fetch!("bipm-metrologia"))
      expect(described_class.repo_slugs)
        .to include("rawdata-bipm-metrologia" => Relaton::Fetch::Adapters::BipmMetrologia)
    end

    it "answers nil for an unknown slug" do
      expect(described_class["nope"]).to be_nil
    end

    it "raises UnknownDataset from fetch!" do
      expect { described_class.fetch!("nope") }
        .to raise_error(Relaton::Fetch::Errors::UnknownDataset) { |e| expect(e.dataset).to eq("nope") }
    end

    it "loads only the adapter of the requested dataset" do
      lib = File.expand_path("../../lib", __dir__)
      script = 'require "bundler/setup"; require "relaton-fetch"; ' \
               'Relaton::Fetch::Registry.fetch!("sae"); ' \
               'print Relaton::Fetch::Adapters.autoload?(:Sae).inspect, " ", ' \
               "Relaton::Fetch::Adapters.autoload?(:Api)"
      out = IO.popen([RbConfig.ruby, "-I", lib, "-e", script], &:read)

      expect(out).to eq("nil relaton-fetch/adapters/api")
    end

    it "checks the declarations of the adapter it returns, and of no other" do
      malformed = Class.new(Relaton::Fetch::Adapter) do
        dataset "malformed-fixture"
        index_name "no-such-base"
      end
      Relaton::Fetch::Adapters.const_set(:MalformedFixture, malformed)

      expect { described_class["malformed-fixture"] }
        .to raise_error(Relaton::Fetch::Errors::Error, /declares index_name/)
      expect(described_class["sae"]).to be(Relaton::Fetch::Adapters::Sae)
    ensure
      Relaton::Fetch::Adapters.module_eval { remove_const(:MalformedFixture) }
    end

    context "with an adapter whose flavor is unavailable" do
      around do |example|
        path = File.expand_path("../fixtures/adapters/missing_flavor.rb", __dir__)
        Relaton::Fetch::Adapters.autoload(:MissingFlavor, path)
        example.run
      ensure
        Relaton::Fetch::Adapters.module_eval { remove_const(:MissingFlavor) }
      end

      {
        "sae" => :Sae,
        "itu-r" => :ItuR,
        "3gpp" => :ThreeGpp,
        "rawdata-bipm-metrologia" => :BipmMetrologia,
      }.each do |slug, constant_name|
        it "finds `#{slug}` and prints no warning about the other adapter" do
          adapter_class = Relaton::Fetch::Adapters.const_get(constant_name)

          expect { expect(described_class.fetch!(slug)).to be(adapter_class) }
            .not_to output.to_stderr
        end
      end

      it "raises the load error when that adapter is the requested one" do
        expect { described_class.fetch!("missing-flavor") }
          .to raise_error(LoadError, %r{relaton/no_such_flavor})
      end

      it "answers nil for an unknown slug" do
        expect(described_class["nope"]).to be_nil
      end
    end

    it "hides a spec-only adapter from the default dataset list" do
      expect(described_class.datasets).not_to include("reference")
      expect(described_class.datasets(include_spec_only: true)).to include("reference")
    end
  end
end

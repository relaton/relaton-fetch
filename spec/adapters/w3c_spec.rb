# frozen_string_literal: true

# The flavor's fetcher, which the adapter requires inside `#fetch` (relaton
# lazy-loads it). Naming the constant in a spec loads it the same way.
require "relaton/w3c/data_fetcher"

RSpec.describe Relaton::Fetch::Adapters::W3c do
  include_context "a passthrough source"

  # The fixture corpus is the published corpus's own serialization, copied from
  # relaton-data-w3c: a bare note, a note with a type, a dated recommendation, a
  # recommendation with a `/`-suffix, and a snapshot keyed by year — the four
  # shapes a legacy `index-v1` row takes. Every published designation parses, so
  # the corpus holds no "reported, never dropped" case.
  let(:adapter_class) { described_class }
  let(:flavor_fetcher) { Relaton::W3c::DataFetcher }

  let(:written_ids) do
    [
      "W3C 01",
      "W3C NOTE-AS",
      "W3C REC-2dcontext-20151119",
      "W3C REC-CSS2-19980512/fonts",
      "W3C css-2010",
    ]
  end
  let(:unparseable_id) { nil }
  let(:crawl_options) { {} }

  it_behaves_like "a relaton-fetch adapter"
  it_behaves_like "a relaton-fetch crawl pipeline"

  describe "its declarations" do
    it "is a passthrough over one source: the fetcher takes no source name" do
      expect(adapter_class.settings[:mode]).to eq(:passthrough)
      expect(adapter_class.settings[:sources]).to eq(%w[w3c])
    end

    it "wraps the W3C flavor's model and pubid grammar" do
      expect(adapter_class.resolved_item_class).to eq(Relaton::W3c::Item)
      expect(adapter_class.pubid_class).to eq(::Pubid::W3c::Identifier)
      expect(adapter_class.settings[:default_prefix]).to eq("W3C")
    end

    it "derives the legacy index from the structured one" do
      expect(adapter_class.settings[:derives_v1]).to be(true)
    end
  end

  describe "#fetch" do
    let(:adapter) { adapter_class.new }
    let(:ctx) { build_context(adapter) }

    it "hands the fetcher `prune: true`, exactly as the repository's crawler.rb does" do
      record = adapter.enumerate(ctx).first

      adapter.fetch(record, ctx)

      expect(source_calls.first.source).to eq("w3c")
      expect(source_calls.first.opts).to include(prune: true, format: "yaml")
    end
  end

  describe "#prepare" do
    let(:adapter) { adapter_class.new }

    def with_clean_crawl_env
      EnvHelper.with(
        "W3C_API_USER_AGENT" => nil,
        "RELATON_W3C_FETCH_CONCURRENCY" => nil,
        "RELATON_W3C_GAP" => nil,
      ) { yield }
    end

    it "sets the three knobs the fetcher reads to the repository's crawl policy" do
      with_clean_crawl_env do
        ctx = build_context(adapter)
        adapter.prepare(ctx)

        expect(ENV["W3C_API_USER_AGENT"]).to eq(adapter_class.env_defaults["W3C_API_USER_AGENT"])
        expect(ENV["W3C_API_USER_AGENT"]).to include("relaton-data-w3c/crawler")
        expect(ENV["RELATON_W3C_FETCH_CONCURRENCY"]).to eq("3")
        expect(ENV["RELATON_W3C_GAP"]).to eq("0.15")

        adapter.after_crawl(ctx)
      end
    end

    it "leaves an operator's value alone" do
      with_clean_crawl_env do
        ENV["RELATON_W3C_FETCH_CONCURRENCY"] = "8"
        ctx = build_context(adapter)

        adapter.prepare(ctx)
        expect(ENV["RELATON_W3C_FETCH_CONCURRENCY"]).to eq("8")
        adapter.after_crawl(ctx)
      end
    end

    it "treats a blank value as unset, the way w3c_api reads a blank agent" do
      with_clean_crawl_env do
        ENV["RELATON_W3C_GAP"] = "   "
        ctx = build_context(adapter)

        adapter.prepare(ctx)
        expect(ENV["RELATON_W3C_GAP"]).to eq("0.15")
        adapter.after_crawl(ctx)
      end
    end

    it "restores the environment the crawl was given, so nothing leaks past the run" do
      with_clean_crawl_env do
        ENV["RELATON_W3C_FETCH_CONCURRENCY"] = "8"
        ctx = build_context(adapter)

        adapter.prepare(ctx)
        adapter.after_crawl(ctx)

        expect(ENV["W3C_API_USER_AGENT"]).to be_nil
        expect(ENV["RELATON_W3C_FETCH_CONCURRENCY"]).to eq("8")
        expect(ENV["RELATON_W3C_GAP"]).to be_nil
      end
    end
  end

  describe "#legacy_row_id" do
    let(:adapter) { adapter_class.new }

    it "splits a reference the way the published index-v1 does" do
      pubid = ::Pubid::W3c::Identifier.parse("W3C REC-CSS2-19980512/fonts")

      expect(adapter.legacy_row_id(pubid))
        .to eq(code: "CSS2", stage: "REC", date: "19980512", suff: "fonts")
    end

    it "keeps a year apart from a date, where pubid folds both into the slug" do
      pubid = ::Pubid::W3c::Identifier.parse("W3C css-2010")

      expect(adapter.legacy_row_id(pubid)).to eq(code: "css", year: "2010")
    end

    it "drops the publisher, which PubId.parse does not expect" do
      pubid = ::Pubid::W3c::Identifier.parse("W3C 01")

      expect(adapter.legacy_row_id(pubid)).to eq(code: "01")
    end
  end

  describe "#derive_v1_rows" do
    let(:adapter) { adapter_class.new }
    let(:ctx) { build_context(adapter) }

    it "derives one legacy row per structured row, from the index just written" do
      FileUtils.mkdir_p(ctx.store.dir)
      name = "rec-css2-19980512_fonts"
      File.write(File.join(ctx.store.dir, "#{name}.yaml"),
                 File.read(File.join(fixture_dir, "records", "#{name}.yaml"), encoding: "UTF-8"))
      Relaton::Fetch::IndexBuilder.new(adapter_class.new, ctx).build

      rows = adapter.derive_v1_rows(ctx)

      expect(rows).to eq([[{ code: "CSS2", stage: "REC", date: "19980512", suff: "fonts" },
                           "data/#{name}.yaml"]])
    end

    it "declines when there is no structured index to derive from" do
      expect(adapter.derive_v1_rows(ctx)).to be_nil
    end

    it "writes no index-v1 when it declines, leaving a committed copy untouched" do
      stand_in_for(flavor_fetcher, [])         # a source that answered nothing
      committed = File.join(output_root, "index-v1.yaml")
      File.write(committed, "---\n- :id:\n    :code: PUBLISHED\n  :file: data/published.yaml\n")

      adapter_class.new.run(build_context(adapter_class.new))

      expect(File.read(committed)).to eq("---\n- :id:\n    :code: PUBLISHED\n  :file: data/published.yaml\n")
      expect(File.exist?(File.join(output_root, "index-v1.zip"))).to be(false)
      expect(log_io.string).to include("declined")
    end
  end
end

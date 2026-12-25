# frozen_string_literal: true

# The flavor's fetcher, which the adapter requires inside `#fetch` (relaton
# lazy-loads it). Naming the constant in a spec loads it the same way.
require "relaton/ogc/data_fetcher"

RSpec.describe Relaton::Fetch::Adapters::Ogc do
  include_context "a passthrough source"

  # The fixture corpus is the published corpus's own serialization, copied from
  # relaton-data-ogc. Every one of the register's 1,295 designations parses as
  # a `Pubid::Ogc` id — the corpus holds no reported-never-dropped case, so
  # `unparseable_id` is nil here and the shared example that needs one skips.
  #
  # Note the file names: the register writes `08-069R2.yaml` while the printed
  # designation is `08-069r2`. The v1 index keys on the designation verbatim,
  # which is what the released client searches for.
  let(:adapter_class) { described_class }
  let(:flavor_fetcher) { Relaton::Ogc::DataFetcher }

  let(:written_ids) { %w[02-112 03-064r1 08-069r2 08-127] }
  let(:unparseable_id) { nil }
  let(:refuses_empty_corpus) { false }
  let(:crawl_options) { {} }

  it_behaves_like "a relaton-fetch adapter"
  it_behaves_like "a relaton-fetch crawl pipeline"

  describe "its declarations" do
    it "is a passthrough over the one source the fetcher crawls" do
      expect(adapter_class.settings[:mode]).to eq(:passthrough)
      expect(adapter_class.settings[:sources]).to eq(%w[ogc])
    end

    it "wraps the OGC flavor's model and pubid grammar" do
      expect(adapter_class.resolved_item_class).to eq(Relaton::Ogc::Item)
      expect(adapter_class.pubid_class).to eq(::Pubid::Ogc::Identifier)
      expect(adapter_class.settings[:default_prefix]).to eq("OGC")
    end

    it "derives the legacy index, because released relaton lines still read it" do
      expect(adapter_class.settings[:derives_v1]).to be(true)
    end
  end

  describe "#fetch" do
    let(:adapter) { adapter_class.new }
    let(:ctx) { build_context(adapter) }

    it "hands the fetcher `prune: true`, exactly as the repository's crawler.rb does" do
      record = adapter.enumerate(ctx).first

      adapter.fetch(record, ctx)

      expect(source_calls.first.source).to eq("ogc")
      expect(source_calls.first.opts).to include(prune: true, format: "yaml")
    end

    it "names the register document the fetcher reads" do
      record = adapter.enumerate(ctx).first

      expect(record.url).to eq(Relaton::Ogc::DataFetcher::ENDPOINT)
    end
  end

  describe "#derive_v1_rows" do
    let(:adapter) { adapter_class.new }
    let(:ctx) { build_context(adapter) }

    def seed(name, content)
      FileUtils.mkdir_p(ctx.store.dir)
      File.write(File.join(ctx.store.dir, name), content)
    end

    it "keys each row on the designation verbatim, not on pubid's rendering" do
      seed("08-069R2.yaml", File.read(File.join(fixture_dir, "records", "08-069R2.yaml"),
                                      encoding: "UTF-8"))

      rows = adapter.derive_v1_rows(ctx)

      expect(rows).to eq([["08-069r2", "data/08-069R2.yaml"]])
    end

    it "refuses a document whose primary docidentifier cannot be read" do
      seed("unreadable.yaml", "id: unreadable\ndocidentifier: []\n")

      expect { adapter.derive_v1_rows(ctx) }
        .to raise_error(Relaton::Fetch::Errors::IndexBuildError,
                        /short of the corpus.*data\/unreadable\.yaml/m)
    end

    it "refuses two documents that share a designation" do
      record = File.read(File.join(fixture_dir, "records", "02-112.yaml"), encoding: "UTF-8")
      seed("02-112.yaml", record)
      seed("02-112-copy.yaml", record)

      expect { adapter.derive_v1_rows(ctx) }
        .to raise_error(Relaton::Fetch::Errors::IndexBuildError,
                        /1 duplicated id.*02-112: data\/02-112-copy\.yaml, data\/02-112\.yaml/m)
    end
  end
end

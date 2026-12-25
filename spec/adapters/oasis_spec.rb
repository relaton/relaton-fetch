# frozen_string_literal: true

# The flavor's fetcher, which the adapter requires inside `#fetch` (relaton
# lazy-loads it). Naming the constant in a spec loads it the same way.
require "relaton/oasis/data_fetcher"

RSpec.describe Relaton::Fetch::Adapters::Oasis do
  include_context "a passthrough source"

  # The fixture corpus is the published corpus's own serialization, copied from
  # relaton-data-oasis. An OASIS designation is a free-form slug after the
  # publisher token, so every published id parses and the corpus holds no
  # "reported, never dropped" case.
  let(:adapter_class) { described_class }
  let(:flavor_fetcher) { Relaton::Oasis::DataFetcher }

  let(:written_ids) do
    [
      "OASIS csaf-v2.0",
      "OASIS OSLC-Core-3.0-Part1",
      "OASIS OSLC-Dialogs-3.0-Pt4",
      "OASIS XLIFF-2.2-part1",
      "OASIS XLIFF-2.2-part2",
    ]
  end
  let(:unparseable_id) { nil }
  let(:refuses_empty_corpus) { false }
  let(:crawl_options) { {} }

  it_behaves_like "a relaton-fetch adapter"
  it_behaves_like "a relaton-fetch crawl pipeline"

  describe "its declarations" do
    it "is a passthrough over the one source the fetcher crawls" do
      expect(adapter_class.settings[:mode]).to eq(:passthrough)
      expect(adapter_class.settings[:sources]).to eq(%w[oasis])
    end

    it "wraps the OASIS flavor's model and pubid grammar" do
      expect(adapter_class.resolved_item_class).to eq(Relaton::Oasis::Item)
      expect(adapter_class.pubid_class).to eq(::Pubid::Oasis::Identifier)
      expect(adapter_class.settings[:default_prefix]).to eq("OASIS")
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

      expect(source_calls.first.source).to eq("oasis")
      expect(source_calls.first.opts).to include(prune: true, format: "yaml")
    end
  end

  describe "#derive_v1_rows" do
    let(:adapter) { adapter_class.new }
    let(:ctx) { build_context(adapter) }

    def seed(name, content)
      FileUtils.mkdir_p(ctx.store.dir)
      File.write(File.join(ctx.store.dir, name), content)
    end

    it "keys each row on the printed designation, which is the whole OASIS slug" do
      seed("oasis-csaf-v2-0.yaml",
           File.read(File.join(fixture_dir, "records", "oasis-csaf-v2-0.yaml"), encoding: "UTF-8"))
      seed_index_row("OASIS csaf-v2.0", "data/oasis-csaf-v2-0.yaml")

      expect(adapter.derive_v1_rows(ctx)).to eq([["OASIS csaf-v2.0", "data/oasis-csaf-v2-0.yaml"]])
    end

    it "names an indexed designation that no data file carries" do
      # Two designations that sanitize to one file name: the fetcher overwrote
      # instead of disambiguating, so the first document is gone from data/ while
      # the index still promises it. Publishing a short v1 over a whole v2 is
      # what the cross-check exists to stop.
      seed("oasis-csaf-v2-0.yaml",
           File.read(File.join(fixture_dir, "records", "oasis-csaf-v2-0.yaml"), encoding: "UTF-8"))
      seed_index_row("OASIS csaf-v2.0", "data/oasis-csaf-v2-0.yaml")
      seed_index_row("OASIS vanished-spec", "data/oasis-csaf-v2-0.yaml")

      expect { adapter.derive_v1_rows(ctx) }
        .to raise_error(Relaton::Fetch::Errors::IndexBuildError,
                        /1 id\(s\) in index-v2 have no record of their own.*OASIS vanished-spec/m)
    end

    # One row of the index the run just wrote, as the IndexBuilder leaves it.
    def seed_index_row(printed, file)
      path = ctx.index_path
      rows = File.exist?(path) ? YAML.safe_load_file(path, permitted_classes: [Symbol]) : []
      rows << { id: ::Pubid::Oasis::Identifier.parse(printed).to_hash, file: file }
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, YAML.dump(rows))
    end
  end
end

# frozen_string_literal: true

# The flavor's fetcher, which the adapter requires inside `#fetch` (relaton
# lazy-loads it). Naming the constant in a spec loads it the same way.
require "relaton/niso/data_fetcher"

RSpec.describe Relaton::Fetch::Adapters::Niso do
  include_context "a passthrough source"

  # The fixture corpus is the published corpus's own serialization, copied from
  # relaton-data-niso: two of the RP series and two joint ANSI/NISO
  # designations, which are the two grammars one index has to hold.
  let(:adapter_class) { described_class }
  let(:flavor_fetcher) { Relaton::Niso::DataFetcher }

  let(:written_ids) do
    [
      "ANSI/NISO Z39.104-2022",
      "ANSI/NISO Z39.4-2021",
      "NISO RP-38-2021",
      "NISO RP-8-2026",
    ]
  end
  let(:unparseable_id) { nil }
  let(:crawl_options) { {} }

  it_behaves_like "a relaton-fetch adapter"
  it_behaves_like "a relaton-fetch crawl pipeline"

  describe "its declarations" do
    it "is a passthrough over the Crossref source the fetcher validates" do
      expect(adapter_class.settings[:mode]).to eq(:passthrough)
      expect(adapter_class.settings[:sources]).to eq(%w[niso-crossref])
    end

    it "builds its index with the base pubid class, because its rows mix flavors" do
      # Narrowing this to `pubid_flavor :Niso` would drop every joint
      # ANSI/NISO record from the published index.
      expect(adapter_class.pubid_class).to eq(::Pubid::Identifier)
      expect(adapter_class.settings[:pubid_flavor]).to be_nil
      expect(adapter_class.resolved_item_class).to eq(Relaton::Niso::Item)
    end

    it "publishes no legacy index, because the repository postdates the migration" do
      expect(adapter_class.settings[:derives_v1]).to be(false)
    end
  end

  describe "#fetch" do
    let(:adapter) { adapter_class.new }
    let(:ctx) { build_context(adapter) }

    it "hands the fetcher `niso-crossref` and `prune: true`, as the crawler.rb does" do
      record = adapter.enumerate(ctx).first

      adapter.fetch(record, ctx)

      expect(source_calls.first.source).to eq("niso-crossref")
      expect(source_calls.first.opts).to include(prune: true, format: "yaml")
    end
  end

  describe "#parse_pubid" do
    let(:adapter) { adapter_class.new }

    it "reads an RP designation with the NISO grammar" do
      expect(adapter.parse_pubid("NISO RP-8-2026"))
        .to be_a(::Pubid::Niso::Identifiers::Rp)
    end

    it "reads a joint ANSI/NISO designation with the ANSI grammar" do
      expect(adapter.parse_pubid("ANSI/NISO Z39.4-2021"))
        .to be_a(::Pubid::Ansi::Identifiers::Standard)
    end

    it "raises for a designation neither grammar reads" do
      expect { adapter.parse_pubid("NOT A DESIGNATION") }
        .to raise_error(StandardError)
    end
  end

  describe "the index it publishes" do
    it "holds both grammars' rows in one index, each under its own flavor" do
      adapter_class.new.run(build_context(adapter_class.new))

      rows = YAML.safe_load_file(File.join(output_root, "index-v2.yaml"),
                                 permitted_classes: [Date, Symbol])
      types = rows.map { |row| row[:id]["_type"] }.tally
      expect(types).to eq("pubid:niso:rp" => 2, "pubid:ansi:standard" => 2)
    end
  end
end

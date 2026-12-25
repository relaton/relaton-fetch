# frozen_string_literal: true

# The flavor's fetcher, which the adapter requires inside `#fetch` (relaton
# lazy-loads it). Naming the constant in a spec loads it the same way.
require "relaton/sae/data_fetcher"

RSpec.describe Relaton::Fetch::Adapters::Sae do
  include_context "a passthrough source"

  # The fixture corpus is the published corpus's own serialization, copied from
  # relaton-data-sae: an aerospace report, an air-information report and three
  # revisions of one AIR.
  #
  # `SAE AE4L-78` is the corpus's one **unindexed** designation, and it is
  # unindexed *because of the year*: the index key is the printed designation
  # plus the record's approval year (`DoiCode#reference`), and `AE4L-78` cannot
  # take that suffix — pubid reads the `-78` as the number and rejects what
  # follows. The flavor's own fetcher drops the row for the same reason, and the
  # published index omits it too.
  let(:adapter_class) { described_class }
  let(:flavor_fetcher) { Relaton::Sae::DataFetcher }

  let(:written_ids) do
    [
      "SAE AE4L-78",
      "SAE AIR1044",
      "SAE AIR1047",
      "SAE AIR1047A",
      "SAE AIR1047B",
    ]
  end
  let(:unparseable_id) { "SAE AE4L-78" }
  let(:crawl_options) { {} }

  it_behaves_like "a relaton-fetch adapter"
  it_behaves_like "a relaton-fetch crawl pipeline"

  describe "its declarations" do
    it "is a passthrough over the Crossref source the fetcher validates" do
      expect(adapter_class.settings[:mode]).to eq(:passthrough)
      expect(adapter_class.settings[:sources]).to eq(%w[sae-crossref])
    end

    it "wraps the SAE flavor's model and pubid grammar" do
      expect(adapter_class.resolved_item_class).to eq(Relaton::Sae::Item)
      expect(adapter_class.pubid_class).to eq(::Pubid::Sae::Identifier)
      expect(adapter_class.settings[:default_prefix]).to eq("SAE")
    end

    it "publishes no legacy index, because the repository postdates the migration" do
      expect(adapter_class.settings[:derives_v1]).to be(false)
    end

    it "prunes behind the guard, and leaves the deletions to the fetcher" do
      expect(adapter_class.settings[:prune]).to eq(:guard)
      expect(adapter_class.settings[:prune_unwritten]).to be(false)
    end
  end

  describe "#fetch" do
    let(:adapter) { adapter_class.new }
    let(:ctx) { build_context(adapter) }

    it "hands the fetcher `sae-crossref` and `prune: true`, as the crawler.rb does" do
      record = adapter.enumerate(ctx).first

      adapter.fetch(record, ctx)

      expect(source_calls.first.source).to eq("sae-crossref")
      expect(source_calls.first.opts).to include(prune: true, format: "yaml")
    end

    it "names the Crossref prefix the fetcher walks" do
      record = adapter.enumerate(ctx).first

      expect(record.url).to eq(Relaton::Sae::DataFetcher::URL)
    end
  end

  #
  # An SAE record, built through the flavor's own model the way the Crossref
  # crawl writes it: the designation SAE prints, with the approval date in the
  # record's own `date`.
  def sae_record(printed, approved: nil)
    attrs = {
      "id" => printed.delete(" /").gsub(/\W/, ""),
      "type" => "standard",
      "title" => [{ "content" => "A title", "type" => "main", "script" => "Latn" }],
      "docidentifier" => [{ "content" => printed, "type" => "SAE", "primary" => true }],
      "ext" => { "flavor" => "sae",
                 "doctype" => { "content" => "standard" } },
    }
    attrs["date"] = [{ "type" => "approved", "at" => approved }] if approved
    adapter_class.resolved_item_class.from_hash(attrs)
  end

  describe "#index_pubid" do
    let(:adapter) { adapter_class.new }
    let(:ctx) { build_context(adapter) }

    it "carries the approval year the printed designation leaves unsaid" do
      # 36,859 of the 46,878 published rows: the DOI spells no edition date, so
      # the year lives only in the record and the printed id says nothing of it.
      record = sae_record("SAE GEIA-OP-0001E", approved: "2016-06-16")
      pubid = ::Pubid::Sae::Identifier.parse("SAE GEIA-OP-0001E")

      expect(adapter.index_pubid(pubid, record).to_hash).to include("year" => "2016")
    end

    it "leaves a designation that already carries its own edition date alone" do
      record = sae_record("SAE J3016_202104", approved: "2021-04-01")
      pubid = ::Pubid::Sae::Identifier.parse("SAE J3016_202104")

      expect(adapter.index_pubid(pubid, record)).to equal(pubid)
    end

    it "answers the reference the flavor fetcher keys the row on" do
      # `DoiCode#reference` is the string the fetcher parses; the hook arrives at
      # the same identifier from the record instead of from the Crossref work.
      code = Relaton::Sae::DoiCode.parse("10.4271/geiaop0001e", approved_year: 2016)
      record = sae_record(code.printed, approved: "2016-06-16")
      pubid = ::Pubid::Sae::Identifier.parse(code.printed)

      expect(adapter.index_pubid(pubid, record).to_s)
        .to eq(::Pubid::Sae::Identifier.parse(code.reference).to_s)
    end

    it "keeps the printed key when the record carries no approval year" do
      record = sae_record("SAE AIR1047")
      pubid = ::Pubid::Sae::Identifier.parse("SAE AIR1047")

      expect(adapter.index_pubid(pubid, record)).to equal(pubid)
    end
  end

  describe "the index it rebuilds" do
    let(:adapter) { adapter_class.new }
    let(:ctx) { build_context(adapter) }

    def rows_of(*records)
      FileUtils.mkdir_p(ctx.store.dir)
      records.each do |item|
        name = "#{Relaton::Fetch::Adapter.slug_for(item.docidentifier.first.content)}-" \
               "#{item.date.first.at}".downcase
        ctx.store.write(name, item.to_yaml)
      end
      Relaton::Fetch::IndexBuilder.new(adapter_class.new, ctx).build
      YAML.safe_load_file(ctx.index_path, permitted_classes: [Date, Symbol])
    end

    it "keys each row on the designation and its year, so two years stay two rows" do
      rows = rows_of(sae_record("SAE GEIA-OP-0001E", approved: "2016-06-16"),
                     sae_record("SAE GEIA-OP-0001E", approved: "2024-02-01"))

      expect(rows.size).to eq(2)
      expect(rows.map { |row| adapter_class.pubid_class.from_hash(row[:id]).to_s })
        .to contain_exactly("SAE GEIA-OP-0001E:2016", "SAE GEIA-OP-0001E:2024")
    end
  end

  describe "its source string" do
    it "is the only one the released flavor's fetcher accepts" do
      # relaton-data-sae pins a *released* relaton, so this is the check that
      # keeps the adapter honest against it: the fetcher raises ArgumentError
      # for any other source, and the adapter declares exactly this one.
      expect(Relaton::Sae::DataFetcher::SOURCES).to eq(%w[sae-crossref])
      expect(adapter_class.settings[:sources]).to eq(Relaton::Sae::DataFetcher::SOURCES)
    end
  end
end

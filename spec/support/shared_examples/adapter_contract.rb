# frozen_string_literal: true

#
# The contract every adapter fulfils. Included with:
#
#   it_behaves_like "a relaton-fetch adapter" do
#     let(:adapter_class)     { Relaton::Fetch::Adapters::Reference }
#     let(:ctx)               { build_context(adapter, extra: { fixture: "…" }) }
#     let(:fetchable_records) { adapter.enumerate(ctx) }
#   end
#
# Everything here runs against real objects — a real adapter, real records and
# real documents from the adapter's own fixture corpus. There are no doubles: a
# contract spec that mocks the adapter proves nothing about the adapter.
#
RSpec.shared_examples "a relaton-fetch adapter" do
  let(:adapter) { adapter_class.new }

  # A document as the pipeline hands it to #validate: fetched, named, and
  # carrying the designation its catalogue row named.
  let(:document) do
    record = fetchable_records.first
    doc = adapter.fetch(record, ctx)
    doc.file_name ||= adapter.file_name_for(doc)
    doc.provenance = { "record_id" => record.printed_id, "run_id" => ctx.run_id }
                      .merge(doc.provenance || {})
    doc
  end

  it "declares a well-formed dataset slug" do
    expect(adapter_class.settings[:dataset]).to match(/\A[a-z0-9-]+\z/)
  end

  it "declares a resolvable pubid flavor" do
    expect(adapter_class.pubid_class).to be <= ::Pubid::Identifier
  end

  it "declares the flavor model its records round-trip through" do
    expect(adapter_class.resolved_item_class).to respond_to(:from_yaml)
    expect(adapter_class.resolved_item_class).to respond_to(:to_yaml)
  end

  it "declares an index name" do
    expect(adapter_class.settings[:index_name]).to match(/\Aindex-v\d+\z/)
  end

  it "declares a valid prune policy" do
    expect(Relaton::Fetch::Adapter::PRUNE_POLICIES)
      .to include(adapter_class.settings[:prune])
  end

  it "keeps its declarations frozen" do
    expect(adapter_class.settings).to be_frozen
  end

  it "is registered under its dataset slug" do
    expect(Relaton::Fetch::Registry[adapter_class.settings[:dataset]]).to be(adapter_class)
  end

  describe "#enumerate" do
    it "yields records, each with a printed id" do
      records = adapter.enumerate(ctx)

      expect(records).not_to be_empty
      records.each do |record|
        expect(record).to be_a(Relaton::Fetch::Record)
        expect(record.printed_id).to be_a(String)
        expect(record.printed_id).not_to be_empty
      end
    end
  end

  describe "#fetch" do
    it "returns a document whose item round-trips to_yaml → from_yaml" do
      expect(document).to be_a(Relaton::Fetch::Document)
      # A flavor's `Item.from_yaml` answers the flavor's ItemData — the object
      # every consumer of the record holds.
      expect(document.item).to be_a(Relaton::Bib::ItemData)
      round_tripped = adapter_class.resolved_item_class.from_yaml(document.item.to_yaml)
      expect(round_tripped.to_yaml).to eq(document.item.to_yaml)
    end

    it "carries the record's source url" do
      expect(document.source_url).to eq(fetchable_records.first.url)
    end
  end

  describe "#file_name_for" do
    let(:documents) { fetchable_records.map { |record| adapter.fetch(record, ctx) } }
    let(:names)     { documents.map { |doc| adapter.file_name_for(doc) } }

    it "is deterministic" do
      documents.each do |doc|
        expect(adapter.file_name_for(doc)).to eq(adapter.file_name_for(doc))
      end
    end

    it "is stable across instances" do
      other = adapter_class.new

      documents.each do |doc|
        expect(other.file_name_for(doc)).to eq(adapter.file_name_for(doc))
      end
    end

    it "is unique across the fixture corpus" do
      expect(names.uniq).to eq(names)
    end

    it "is a file name: lower-case, no path separator, no extension" do
      names.each { |name| expect(name).to match(/\A[a-z0-9][a-z0-9-]*\z/) }
    end
  end

  describe "#validate" do
    it "accepts a document its own fetch produced" do
      expect(adapter.validate(document, ctx)).to be(true)
    end

    it "rejects a document that is not the one its catalogue row named" do
      mismatched = document.dup
      mismatched.provenance = { "record_id" => "NOT THE ROW'S DESIGNATION" }

      expect { adapter.validate(mismatched, ctx) }
        .to raise_error(Relaton::Fetch::Errors::ValidationError) do |error|
               expect(error.field).to be(:docidentifier)
             end
    end

    it "rejects a document with no docidentifier" do
      bare = document.dup
      bare.item.docidentifier = []

      expect { adapter.validate(bare, ctx) }
        .to raise_error(Relaton::Fetch::Errors::ValidationError) do |error|
               expect(error.field).to be(:docidentifier)
             end
    end

    it "reports, rather than rejects, an id its pubid class cannot parse" do
      # Whichever record in the corpus its own pubid class cannot read — the
      # case every flavor has (a draft designation, a legacy code).
      unparseable = fetchable_records.find do |record|
        begin
          adapter_class.pubid_class.parse(record.printed_id.to_s)
          false
        rescue StandardError
          true
        end
      end
      skip "the fixture corpus has no unparseable id" unless unparseable

      doc = adapter.fetch(unparseable, ctx)
      doc.provenance = { "record_id" => unparseable.printed_id }

      expect(adapter.validate(doc, ctx)).to be(true)
      expect(log_io.string).to include(unparseable.printed_id)
    end
  end
end

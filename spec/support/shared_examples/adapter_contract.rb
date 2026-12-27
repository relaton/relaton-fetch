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
# The group is every adapter's entry point, and the *declarations* it asserts
# are the same in every mode. The step contract is not: which one applies is a
# property of the adapter's mode, so it is decided once here — from the class
# under spec — and an adapter spec includes exactly this one group.
#
RSpec.shared_examples "a relaton-fetch adapter" do
  let(:adapter) { adapter_class.new }

  it "declares a well-formed dataset slug" do
    expect(adapter_class.settings[:dataset]).to match(/\A[a-z0-9-]+\z/)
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

  # A **raw-data** adapter is not a Relaton dataset at all — no pubid flavor,
  # no model, no index (rawdata-bipm-metrologia): its declarations and step
  # contract are the raw-data ones. Everything else declares a flavor to parse
  # with, a model to round-trip through and an index to publish.
  if described_class.is_a?(Class) && described_class < Relaton::Fetch::Adapter &&
     !described_class.pubid? && described_class.settings[:index_name].nil?
    it_behaves_like "a relaton-fetch raw-data adapter"
  else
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

    # A passthrough adapter has no per-record `fetch` to round-trip and names no
    # file of its own (the flavor's fetcher does both), so its step contract is
    # the passthrough one: the source it hands over, the options it passes, and
    # what lands in the output repository. One that declares no `sources` drives
    # its flavor fetcher through its instance API instead, and its step contract
    # is the harvest sequence. An index-only adapter has no steps at all beyond
    # the enumeration it declines by design.
    if described_class.is_a?(Class) && described_class < Relaton::Fetch::Adapter &&
       described_class.passthrough?
      if described_class.settings[:sources].empty?
        it_behaves_like "a relaton-fetch instance-API adapter"
      else
        it_behaves_like "a relaton-fetch passthrough adapter"
      end
    elsif described_class.is_a?(Class) && described_class < Relaton::Fetch::Adapter &&
          described_class.mode == :index_only
      it_behaves_like "a relaton-fetch index-only adapter"
    else
      it_behaves_like "a relaton-fetch enumerable adapter"
    end
  end
end

#
# The step contract of an `:enumerable` adapter: one document per record, named
# by the adapter and validated before it is stored.
#
RSpec.shared_examples "a relaton-fetch enumerable adapter" do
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
      # A dot is legal inside a name (omg's `uml-2.5.1`, adobe's
      # `pdf-reference-1.7`): the two things a name may never carry are a path
      # separator and the extension the Store adds itself.
      names.each do |name|
        expect(name).to match(/\A[a-z0-9][a-z0-9.-]*\z/)
        expect(name).not_to end_with(".yaml")
      end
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
      # Whichever document in the corpus its own pubid class cannot read — the
      # case every flavor has (a draft designation, a legacy code). The
      # designation is the DOCUMENT's, not the row's: a dataset whose rows carry
      # no designation (evs's sitemap names a page by its slug) hands the
      # document its own in `fetch`, exactly as the pipeline does.
      unparseable = nil
      fetchable_records.each do |record|
        doc = adapter.fetch(record, ctx)
        doc.provenance = { "record_id" => record.printed_id, "run_id" => ctx.run_id }
                          .merge(doc.provenance || {})
        next if parses?(doc.printed_id.to_s)

        unparseable = doc
        break
      rescue StandardError
        next
      end
      skip "the fixture corpus has no unparseable id" unless unparseable

      expect(adapter.validate(unparseable, ctx)).to be(true)
      expect(log_io.string).to include(unparseable.printed_id)
    end

    def parses?(printed)
      # A dataset whose rows mix flavors declares the base `Pubid::Identifier`,
      # which has no `.parse` of its own: the adapter decides per designation
      # through its own `parse_pubid` hook.
      pubid_class = adapter_class.pubid_class
      if pubid_class == ::Pubid::Identifier
        adapter.parse_pubid(printed)
      else
        pubid_class.parse(printed)
      end
      true
    rescue StandardError
      false
    end
  end
end

#
# The step contract of a `:passthrough` adapter: it enumerates its declared
# sources, and its one job is the call it makes for each — the source string,
# the options, and the records the flavor's fetcher then writes into `data/`.
#
RSpec.shared_examples "a relaton-fetch passthrough adapter" do
  include_context "a passthrough source"

  let(:ctx) { build_context(adapter) }

  # What one source's fetcher is told about pruning: the adapter's own declared
  # policy, which is also where the context's `--prune` default comes from. A
  # dataset whose producer never deletes (3gpp: `crawler.rb` calls
  # `fetch(source)` with no `prune:`, and only a `--force` renewal wipes the
  # tree) declares `prune :none` and its fetcher is handed `prune: false` —
  # asking it to prune would delete the corpus on a no-op crawl.
  # ... and off entirely for a dataset that declares `prune_unwritten`: the
  # pipeline deletes what the run did not write once, after the last source, so a
  # fetcher told to prune per source would delete the records the sources after it
  # have not written yet (plateau's two sources share one tree).
  let(:source_prune) { adapter_class.prune? && !adapter_class.settings[:prune_unwritten] }

  # The declared sources by name: a Hash entry names its own output subdirectory
  # (`{ "projects" => "data/projects" }`), and the record carries the name.
  let(:source_names) do
    adapter_class.settings[:sources].map { |source| source.is_a?(Hash) ? source.first.first.to_s : source.to_s }
  end

  describe "#enumerate" do
    it "yields one synthetic record per declared source, carrying its name" do
      records = adapter.enumerate(ctx)

      expect(records.map(&:printed_id)).to eq(source_names)
      records.each do |record|
        expect(record).to be_a(Relaton::Fetch::Record)
        expect(record.raw).to include("source" => record.printed_id)
        expect(record.url).to eq(adapter_class.settings[:source_url])
      end
    end
  end

  describe "#fetch" do
    let(:record) { adapter.enumerate(ctx).first }

    it "hands the flavor's fetcher the record's source" do
      adapter.fetch(record, ctx)

      expect(source_calls.size).to eq(1)
      expect(source_calls.first.source).to eq(record.raw["source"])
    end

    it "hands it today's options: prune, the record format, and data/ as the output" do
      adapter.fetch(record, ctx)

      expect(source_calls.first.opts).to include(prune: source_prune, format: "yaml")
      expect(source_calls.first.output).to eq(File.join(output_root, "data"))
    end

    it "hands it no uniform flag a flavor fetcher does not take" do
      adapter.fetch(record, ctx)

      # `Relaton::Core::DataFetcher.fetch` takes `output:`, `format:`, `prune:`
      # and `digest_ledger:`; an unknown keyword raises. `--force` and `--limit`
      # are the pipeline's, and in this mode `--limit` bounds the sources.
      expect(source_calls.first.opts).not_to include(:force)
      expect(source_calls.first.opts).not_to include(:limit)
    end

    it "writes the source's records into data/, and nothing beside them" do
      adapter.fetch(record, ctx)

      expect(Dir.children(output_root)).to eq(["data"])
      expect(Dir.children(ctx.store.dir).sort)
        .to eq(source_records.map { |path| File.basename(path) }.sort)
    end

    it "follows --no-prune through to the fetcher" do
      ctx.options.prune = false

      adapter.fetch(record, ctx)

      expect(source_calls.first.opts).to include(prune: false)
    end
  end
end

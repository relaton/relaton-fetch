# frozen_string_literal: true

require "relaton/adobe"

RSpec.describe Relaton::Fetch::Adapters::Adobe do
  # The corpus is the `norm-refs` source: the Adobe technical notes and named
  # specifications ISO 32000-2 cites normatively, whose citation metadata of
  # record the source carries itself — so the crawl builds every record without
  # a network request, exactly as the repository's own `--pdfs`-less run does.
  let(:adapter_class) { described_class }
  let(:adapter) { adapter_class.new }
  let(:ctx) { build_context(adapter, crawl_options) }

  let(:records) { adapter.enumerate(ctx) }
  let(:fetchable_records) { records }

  let(:written_ids) do
    [
      "Adobe TN 5001",
      "Adobe TN 5044",
      "Adobe TN 5116",
      "Adobe TN 5411",
      "Adobe TN 5620",
      "Adobe TN 5660",
      "Adobe Publication postscript-language-reference-3.0",
      "Adobe Publication pdf-signature-build-dictionary-1.4",
      "Adobe Publication tiff-6.0",
      "Adobe Publication xfa-3.3",
      "Adobe Publication adobe-glyph-list",
      "Adobe Publication adobe-glyph-list-for-new-fonts",
      "Adobe Publication adobe-japan1-7",
      "Adobe Publication adobe-gb1-5",
      "Adobe Publication pdf-reference-1.1",
      "Adobe Publication adobe-supplement-iso32000-5",
    ]
  end
  # A curated entry is either a tech note or a slug-keyed publication, and both
  # identifiers parse — so the corpus holds neither a failing nor an unparseable
  # record.
  let(:failing_id) { nil }
  let(:unparseable_id) { nil }
  # The citation dates are publication dates, not modification dates, so
  # `--since` filters nothing.
  let(:since_date) { Date.new(2000, 1, 1) }
  let(:ids_since) { written_ids }
  let(:crawl_options) { { extra: { "source" => "norm-refs" } } }

  it_behaves_like "a relaton-fetch adapter"
  it_behaves_like "a relaton-fetch crawl pipeline"

  describe "its declarations" do
    it "enumerates its sources itself" do
      expect(adapter_class.settings[:mode]).to eq(:enumerable)
      expect(adapter_class.resolved_item_class).to eq(Relaton::Adobe::Item)
      expect(adapter_class.pubid_class).to eq(::Pubid::Adobe::Identifier)
      expect(adapter_class.settings[:default_prefix]).to eq("ADOBE")
    end

    it "derives the legacy index, which is the string docidentifier" do
      expect(adapter_class.settings[:derives_v1]).to be(true)
    end

    it "never deletes, because the repository's crawl never does" do
      expect(adapter_class.settings[:prune]).to eq(:none)
    end

    it "names its own flags" do
      expect(adapter_class.settings[:extra_options].keys).to eq(%w[source pdfs pdfs_dir clone_dir])
    end
  end

  describe "#enumerate" do
    it "yields one record per publication the source lists" do
      expect(records.map(&:printed_id)).to eq(written_ids)
    end

    it "carries the entry the record is built from" do
      entry = records.first.raw["entry"]

      expect(entry).to be_a(Relaton::Fetch::Adapters::Adobe::SourceEntry)
      expect(entry.number).to eq("5001")
      expect(entry.web_url).to eq("https://www.pdfa.org/norm-refs/5001.DSC_Spec.pdf")
    end

    it "refuses a source that does not exist" do
      ctx.options.extra[:source] = "no-such-source"

      expect { adapter.enumerate(ctx) }
        .to raise_error(Relaton::Fetch::Errors::Error, /unknown Adobe source/)
    end

    it "reads several sources from one comma-separated flag" do
      # An empty prepared clone stands in for the font-tech-notes tree, so the
      # second source contributes nothing and no clone is made.
      clone_dir = File.join(output_root, "font-tech-notes")
      FileUtils.mkdir_p(File.join(clone_dir, "pdfs"))
      ctx.options.extra[:source] = "norm-refs,tech-notes"
      ctx.options.extra[:clone_dir] = clone_dir

      expect(adapter.enumerate(ctx).size).to eq(16)
    end
  end

  describe "#fetch" do
    it "builds the record through the Adobe flavor model" do
      document = adapter.fetch(records.first, ctx)

      expect(document.item).to be_a(Relaton::Bib::ItemData)
      expect(document.printed_id).to eq("Adobe TN 5001")
      expect(document.item.title.first.content)
        .to eq("PostScript Language Document Structuring Conventions Specification, Version 3.0")
      expect(document.item.docnumber).to eq("5001")
      expect(document.item.ext.flavor).to eq("adobe")
      expect(document.item.status.stage.content).to eq("in-force")
    end

    it "builds a publication record keyed on its slug" do
      record = records.find { |r| r.printed_id == "Adobe Publication adobe-japan1-7" }

      document = adapter.fetch(record, ctx)

      expect(document.item.id).to eq("adobe-japan1-7")
      expect(document.item.docnumber).to eq("adobe-japan1")
      expect(document.item.ext.publication_slug).to eq("adobe-japan1")
    end

    it "downloads nothing unless --pdfs is given" do
      adapter.fetch(records.first, ctx)

      expect(WebMock).not_to have_requested(:get, %r{\.pdf\z})
      expect(Dir[File.join(output_root, "**/*.pdf")]).to be_empty
    end
  end

  describe "#file_name_for" do
    it "is the identifier's short code, with its version" do
      documents = records.map { |record| adapter.fetch(record, ctx) }
      names = documents.map { |doc| adapter.file_name_for(doc) }

      expect(names.first(6)).to eq(%w[atn5001 atn5044 atn5116 atn5411 atn5620 atn5660])
      expect(names).to include("pdf-reference-1.1", "adobe-japan1-7", "adobe-glyph-list")
      expect(names.uniq).to eq(names)
    end
  end

  describe "its sources" do
    it "reads the font-tech-notes tree out of a prepared clone, without cloning" do
      clone_dir = File.join(output_root, "font-tech-notes")
      FileUtils.mkdir_p(File.join(clone_dir, "pdfs"))
      File.write(File.join(clone_dir, "pdfs", "5014.CIDFont_Spec.pdf"), "%PDF-1.4\n")
      File.write(File.join(clone_dir, "pdfs", "README.md"), "not a note\n")

      entries = Relaton::Fetch::Adapters::Adobe::Sources::TechNotes.new(clone_dir: clone_dir).each_entry.to_a

      expect(entries.size).to eq(1)
      expect(entries.first.to_docid.to_s).to eq("Adobe TN 5014")
      expect(entries.first.absolute_path).to end_with("pdfs/5014.CIDFont_Spec.pdf")
    end

    it "reads a source listing through the crawl's own agent" do
      stub_request(:get, %r{https://api\.github\.com/repos/adobe/dc-acrobat-sdk-docs/git/trees/master})
        .to_return(body: JSON.generate("tree" => [
                                          { "path" => "docs/pdfstandards/pdfreference1.7.pdf" },
                                          { "path" => "docs/pdfstandards/PDF32000_2008.pdf" },
                                        ]))
      ctx.options.extra[:source] = "pdf-standards"

      records = adapter.enumerate(ctx)

      expect(records.map(&:printed_id)).to eq(["Adobe Publication pdf-reference-1.7"])
      expect(WebMock).to have_requested(:get, %r{api\.github\.com/repos/adobe/dc-acrobat-sdk-docs})
    end
  end
end

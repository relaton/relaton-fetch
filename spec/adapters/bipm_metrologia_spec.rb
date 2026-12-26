# frozen_string_literal: true

require "digest"
require "rubygems/package"
require "stringio"
require "zlib"
require "zip"

RSpec.describe Relaton::Fetch::Adapters::BipmMetrologia do
  let(:adapter_class) { described_class }
  let(:adapter) { adapter_class.new }
  let(:ctx) { build_context(adapter) }
  let(:crawl_options) { {} }

  # The files the archive carries: two content snapshots, each a zip of raw
  # JATS XML under the ISSN / volume / issue / article layout.
  let(:members) do
    {
      "2025-03-05T03_27_48_content.zip" => {
        "0026-1394/0026-1394_1/0026-1394_1_1/0026-1394_1_1_1/metv1i1p1.xml" => "<article id=\"a\"/>",
      },
      "2025-03-08T03_09_11_content.zip" => {
        "0026-1394/0026-1394_2/0026-1394_2_1/0026-1394_2_1_6/metv2i1p6.xml" => "<article id=\"b\"/>",
      },
    }
  end
  let(:written_files) do
    members.flat_map do |zip_name, files|
      files.keys.map { |name| "data/#{File.basename(zip_name, '.zip')}/#{name}" }
    end.sort
  end
  let(:written_count) { written_files.size }

  def build_zip(files)
    Zip::OutputStream.write_buffer(StringIO.new) do |zip|
      files.each do |name, content|
        zip.put_next_entry(name)
        zip.write(content)
      end
    end.string
  end

  def build_tgz(entries)
    io = StringIO.new
    Zlib::GzipWriter.wrap(io) do |gz|
      Gem::Package::TarWriter.new(gz) do |tar|
        entries.each do |name, bytes|
          tar.add_file_simple(name, 0o644, bytes.bytesize) { |file| file.write(bytes) }
        end
      end
    end
    io.string
  end

  let(:archive_bytes) { build_tgz(members.transform_values { |files| build_zip(files) }) }
  let(:md5) { Digest::MD5.hexdigest(archive_bytes) }

  def stub_upstream(body: archive_bytes, digest: md5)
    stub_request(:get, adapter_class::CHECKSUM_URL).to_return(body: "#{digest} iopp.tgz\n")
    stub_request(:get, adapter_class::ARCHIVE_URL).to_return(body: body)
  end

  it_behaves_like "a relaton-fetch adapter"
  it_behaves_like "a relaton-fetch crawl pipeline" do
    before { stub_upstream }
  end

  describe "its declarations" do
    it "is not a Relaton dataset: no pubid flavor, no model, no index" do
      expect(adapter_class.settings[:pubid_flavor]).to be_nil
      expect(adapter_class.pubid_class).to be_nil
      expect(adapter_class.resolved_item_class).to be_nil
      expect(adapter_class.settings[:index_name]).to be_nil
      expect(adapter_class.settings[:derives_v1]).to be(false)
    end

    it "declares the dataset the shared workflow may name, and the repository it derives" do
      expect(adapter_class.settings[:dataset]).to eq("bipm-metrologia")
      expect(adapter_class.settings[:mode]).to eq(:passthrough)
      expect(adapter_class.settings[:sources]).to be_empty
      expect(adapter_class.settings[:prune]).to eq(:none)
      # The repository is `relaton/rawdata-bipm-metrologia`, which the workflow's
      # `${GITHUB_REPOSITORY#*/relaton-data-}` hands back unchanged: the declared
      # repo slug is what makes that word reach this adapter.
      expect(adapter_class.settings[:repo_slugs]).to eq(%w[rawdata-bipm-metrologia])
      expect(Relaton::Fetch::Registry["rawdata-bipm-metrologia"]).to be(adapter_class)
    end
  end

  describe "#fetch — the archive" do
    before { stub_upstream }

    it "downloads the archive, checks its MD5, and unpacks the nested zips under data/" do
      record = adapter.enumerate(ctx).first

      adapter.fetch(record, ctx)

      expect(File.exist?(ctx.stage_path(described_class::ARCHIVE))).to be(true)
      expect(Dir[File.join(ctx.store.dir, "**/*.xml")].map { |p| p.delete_prefix("#{output_root}/") }.sort)
        .to eq(written_files)
      expect(File.read(File.join(output_root, written_files.first), encoding: "UTF-8")).to include("<article")
    end

    it "reuses a cached archive whose MD5 still matches, and downloads nothing" do
      File.binwrite(ctx.stage_path(described_class::ARCHIVE), archive_bytes)
      record = adapter.enumerate(ctx).first

      adapter.fetch(record, ctx)

      expect(a_request(:get, described_class::ARCHIVE_URL)).not_to have_been_made
      expect(log_io.string).to include("already")
    end

    it "discards a cached archive whose MD5 no longer matches and downloads again" do
      File.binwrite(ctx.stage_path(described_class::ARCHIVE), "stale archive")
      record = adapter.enumerate(ctx).first

      adapter.fetch(record, ctx)

      expect(a_request(:get, described_class::ARCHIVE_URL)).to have_been_made.once
      expect(Dir[File.join(ctx.store.dir, "**/*.xml")].size).to eq(written_files.size)
    end

    it "refuses a download whose MD5 does not match, and leaves no archive behind" do
      stub_upstream(digest: "0" * 32)
      record = adapter.enumerate(ctx).first

      expect { adapter.fetch(record, ctx) }
        .to raise_error(Relaton::Fetch::Errors::UpstreamChanged, /MD5 mismatch/)
      expect(File.exist?(ctx.stage_path(described_class::ARCHIVE))).to be(false)
    end

    it "replaces the snapshots the archive carries, one at a time" do
      FileUtils.mkdir_p(File.join(ctx.store.dir, "2025-03-05T03_27_48_content"))
      File.write(File.join(ctx.store.dir, "2025-03-05T03_27_48_content", "left-behind.xml"), "<old/>")
      record = adapter.enumerate(ctx).first

      adapter.fetch(record, ctx)

      # The snapshot is rewritten wholesale: an article the snapshot dropped is
      # not published beside the ones it still carries.
      expect(File.exist?(File.join(ctx.store.dir, "2025-03-05T03_27_48_content", "left-behind.xml")))
        .to be(false)
    end

    it "keeps a snapshot the archive no longer carries" do
      # The archive is a rolling window: BIPM dropped the journal's backfile
      # from iopp.tgz in April 2023, and wiping data/ then dropped it from the
      # repository too (relaton/rawdata-bipm-metrologia#5).
      backfile = File.join(ctx.store.dir, "2022-04-05T10_55_52_content", "0026-1394", "metv1i1p1.xml")
      FileUtils.mkdir_p(File.dirname(backfile))
      File.write(backfile, "<article id=\"backfile\"/>")
      record = adapter.enumerate(ctx).first

      adapter.fetch(record, ctx)

      expect(File.read(backfile, encoding: "UTF-8")).to eq("<article id=\"backfile\"/>")
      expect(Dir[File.join(ctx.store.dir, "**/*.xml")].size).to eq(written_files.size + 1)
    end

    it "skips a zip entry that would land outside data/" do
      hostile = build_tgz(
        "2025-03-05T03_27_48_content.zip" => build_zip(
          "../../../escaped.xml" => "<x/>", "0026-1394/ok.xml" => "<ok/>",
        ),
      )
      stub_upstream(body: hostile, digest: Digest::MD5.hexdigest(hostile))
      record = adapter.enumerate(ctx).first

      adapter.fetch(record, ctx)

      expect(File.exist?(File.join(output_root, "escaped.xml"))).to be(false)
      expect(Dir[File.join(ctx.store.dir, "**/*.xml")].size).to eq(1)
    end

    it "counts the extracted files in the run report, since there are no YAML records" do
      record = adapter.enumerate(ctx).first

      adapter.fetch(record, ctx)

      expect(ctx.telemetry.count(:files_written)).to eq(written_count)
    end
  end

  describe "#validate_corpus" do
    it "refuses an archive that extracted nothing" do
      empty = build_tgz("2025-03-05T03_27_48_content.zip" => build_zip({}))
      stub_upstream(body: empty, digest: Digest::MD5.hexdigest(empty))
      record = adapter.enumerate(ctx).first
      adapter.fetch(record, ctx)

      expect { adapter.validate_corpus(ctx) }
        .to raise_error(Relaton::Fetch::Errors::ValidationError, /yielded no file/)
    end
  end
end

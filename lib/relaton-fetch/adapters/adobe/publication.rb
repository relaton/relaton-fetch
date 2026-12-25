# frozen_string_literal: true

require "date"
require "fileutils"
require "open3"

module Relaton
  module Fetch
    module Adapters
      class Adobe < Adapter
        #
        # Builds one Adobe publication record from the entry its source yielded.
        #
        # This is the repository's `PublicationFetcher`, minus the store: a
        # source yields a {SourceEntry}, the publication's identifier comes off
        # the entry ({Docid}), and — unless `--no-pdfs` is given — the PDF's
        # first page is downloaded and read (`pdftotext`, then OCR as the
        # fallback for scans) to refine the title, the date and the edition the
        # curated metadata carries. The record is returned as the hash the Adobe
        # flavor model is built from; the pipeline owns where it is written.
        #
        # Each stage is independent; this class sequences them.
        #
        class Publication
          # @param ctx [Context]
          # @param pdfs [Boolean] download PDFs and OCR cover pages
          # @param pdfs_root [String, nil] where the PDF cache lives; defaults
          #   to `<output>/pdfs`, inside the output directory
          def initialize(ctx, pdfs: false, pdfs_root: nil)
            @http = Http.new(ctx.http)
            root = pdfs_root || File.join(ctx.output_dir, "pdfs")
            @pdf_downloader = pdfs ? PdfDownloader.new(cache_dir: root, http_backend: @http) : nil
            @cover_page_ocr = pdfs ? CoverPageOcr.new(cache_dir: File.join(root, "ocr-cache")) : nil
          end

          #
          # The record hash for one entry.
          #
          # @param entry [SourceEntry]
          # @return [Hash] the hash {Relaton::Adobe::Item.from_hash} takes
          #
          def build(entry)
            docid = entry.to_docid
            cover = cover_for(entry, name: docid.filename_stem)
            build_hash(entry, docid, cover)
          end

          private

          def cover_for(entry, name:)
            pdf_path = pdf_path_for(entry, name: name)
            return nil unless pdf_path

            text = extract_first_page_text(pdf_path)
            text = ocr_first_page(pdf_path, name: name) if (text.nil? || text.strip.empty?) && @cover_page_ocr
            return nil unless text && !text.strip.empty?

            CoverPageParser.parse(text)
          rescue StandardError => e
            warn "    cover page parse: #{e.message}"
            nil
          end

          # For local-filesystem sources (e.g. cloned git repo), the entry
          # already has the local path. For URL-based sources, download via
          # PdfDownloader. SourceEntry exposes #absolute_path and #bytes_url
          # with nil defaults so no type dispatch is needed here.
          def pdf_path_for(entry, name:)
            return entry.absolute_path if entry.absolute_path && File.exist?(entry.absolute_path)
            return nil unless @pdf_downloader && entry.bytes_url

            @pdf_downloader.fetch(entry.bytes_url, name: name)
          end

          def extract_first_page_text(pdf_path)
            out, status = Open3.capture2("pdftotext", "-layout", "-l", "1", pdf_path, "-")
            return nil unless status.success? && !out.empty?

            out
          rescue StandardError
            nil
          end

          def ocr_first_page(pdf_path, name:)
            return nil unless @cover_page_ocr

            @cover_page_ocr.ocr_first_page(pdf_path, name: name)
          end

          def build_hash(entry, docid, cover)
            title_text = cover&.title || entry.title || title_case_slug(entry.slug) || docid.to_s
            # A curated entry carries the citation date of record; a
            # cover-page parse refines it when a PDF was fetched and parsed.
            date = cover&.date || entry.date
            edition = cover&.edition

            hash = {
              "id" => docid.id,
              "type" => "standard",
              "title" => [{
                "language" => "eng",
                "content" => title_text,
                "type" => "main",
              }],
              "docidentifier" => [{
                "content" => docid.to_s,
                "type" => "ADOBE",
                "primary" => true,
              }],
              "docnumber" => docnumber_for(docid),
              "contributor" => [Adobe.adobe_publisher_contributor],
              "language" => ["eng"],
              "script" => ["Latn"],
              "status" => { "stage" => { "content" => "in-force" } },
              "ext" => ext_block(entry, docid, cover),
            }
            apply_source!(hash, entry)
            apply_dates!(hash, date, versioned: !cover&.date.nil?)
            apply_edition!(hash, edition)
            apply_copyright!(hash, date)
            hash
          end

          def docnumber_for(docid)
            return docid.tech_note_number if docid.tech_note_number

            docid.code
          end

          def title_case_slug(slug)
            return nil unless slug

            slug.to_s
                .tr("_", " ")
                .gsub(/\b([a-z])/) { Regexp.last_match(1).upcase }
          end

          def ext_block(entry, docid, cover)
            ext = {
              "doctype" => { "content" => docid.doctype },
              "flavor" => "adobe",
            }
            urn = cover&.urn || docid.urn
            ext["urn"] = urn if urn && !urn.empty?
            ext["webpage"] = entry.web_url if entry.web_url
            ext["tech_note_number"] = docid.tech_note_number if docid.tech_note_number
            repo_path = entry.source_repo_path ||
                        ("pdfs/#{entry.filename}" if entry.filename)
            ext["source_repo_path"] = repo_path if repo_path
            ext["publication_slug"] = docid.slug if docid.slug && !docid.typed
            ext
          end

          def apply_source!(hash, entry)
            return unless entry.bytes_url

            hash["source"] = [Source.url(entry.bytes_url)]
          end

          def apply_dates!(hash, date, versioned:)
            return unless date

            # Cover-page dates arrive as Date objects; curated citation dates
            # arrive as strings that may be partial ("1992-09") — a partial
            # citation date is correct as written and must not be day-filled.
            value = date.respond_to?(:iso8601) ? date.iso8601 : date.to_s
            hash["date"] = [{ "type" => "published", "from" => value }]
            # The version face carries the cover date only (the font-tech-notes
            # convention); a curated citation date is not a document version.
            hash["version"] = [{ "content" => value }] if versioned
          end

          def apply_edition!(hash, edition)
            return unless edition

            # Relaton::Bib::Edition is a singular model (number/content), not
            # a collection — an array here fails Item.from_yaml.
            hash["edition"] = { "content" => edition }
          end

          def apply_copyright!(hash, date)
            # Cover-page dates arrive as Date objects; curated citation dates
            # arrive as strings, possibly partial ("1992-09").
            year = date.respond_to?(:year) ? date.year : date.to_s[/\A(\d{4})/, 1]
            return unless year

            hash["copyright"] = [{
              "from" => year.to_s,
              "owner" => [{ "organization" => Adobe.adobe_org_hash }],
            }]
          end

        end
      end
    end
  end
end

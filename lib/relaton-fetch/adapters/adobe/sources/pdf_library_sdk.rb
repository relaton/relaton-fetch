# frozen_string_literal: true

module Relaton
  module Fetch
    module Adapters
      class Adobe < Adapter
        module Sources
          require "json"

          # The Adobe PDF Library SDK documents hosted in the
          # dc-acrobat-sdk-docs git repository under docs/pdflsdk/: the
          # overview, read me, datasheet, FAQ, and the per-release release
          # notes.
          #
          # Enumerated from the GitHub trees API so the dataset tracks the
          # directory: a new release-notes edition appears without a curated
          # edit. The citation metadata is the cover page of record; a
          # `--pdfs` crawl refines it from the PDF text.
          class PdfLibrarySdk < Base
            TREES_API =
              "https://api.github.com/repos/adobe/dc-acrobat-sdk-docs/git/trees/master" \
              "?recursive=1".freeze
            WEB_PREFIX =
              "https://github.com/adobe/dc-acrobat-sdk-docs/blob/master".freeze
            RAW_PREFIX =
              "https://raw.githubusercontent.com/adobe/dc-acrobat-sdk-docs/master".freeze
            DIR = "docs/pdflsdk".freeze

            # Citation metadata per document, keyed by file name. The release
            # notes are titled after the SDK release they describe (the file
            # names carry the release in roman numerals: XXI = 21, XXV = 25);
            # their dates are the release dates stated on their covers.
            DOCUMENTS = {
              "ReadMe-PDFL-SDK-XXI-21.0.0.7.pdf" => {
                slug: "pdf-library-release-notes", version: "21.0.0.7",
                title: "Adobe PDF Library SDK Release Notes",
                date: "2024-12-05",
              },
              "ReadMe-PDFL-SDK-XXI-21.0.0.pdf" => {
                slug: "pdf-library-release-notes", version: "21.0.0",
                title: "Adobe PDF Library SDK Release Notes",
                date: "2024-02-29",
              },
              "ReadMe-PDFL-SDK-XXV-25.0.pdf" => {
                slug: "pdf-library-release-notes", version: "25.0",
                title: "Adobe PDF Library SDK Release Notes",
                date: "2026-01-22",
              },
              "pdfloverview.pdf" => {
                slug: "pdf-library-overview", version: "18.0.4",
                title: "Adobe PDF Library Overview",
                date: "2020-08",
              },
              "pdflreadme.pdf" => {
                slug: "pdf-library-sdk-read-me", version: "18.0.4",
                title: "Adobe PDF Library SDK Read Me",
              },
              "pdfldatasheet.pdf" => {
                slug: "pdf-library-sdk-datasheet",
                title: "Adobe PDF Library SDK Datasheet",
              },
              "pdflfaq.pdf" => {
                slug: "pdf-library-sdk-faq",
                title: "Adobe PDF Library SDK FAQ",
              },
            }.freeze

            def initialize(http:)
              @http = http
            end

            # @yieldparam [SourceEntry]
            # @return [Enumerator] when called without a block
            def each_entry
              return enum_for(:each_entry) unless block_given?

              listing.each do |name|
                meta = DOCUMENTS[name]
                unless meta
                  warn "Skipping unrecognized PDFL SDK document: #{DIR}/#{name}"
                  next
                end

                yield SourceEntry.new(
                  slug: meta.fetch(:slug),
                  version: meta[:version],
                  title: meta[:title],
                  date: meta[:date],
                  source_repo_path: "#{DIR}/#{name}",
                  web_url: "#{WEB_PREFIX}/#{DIR}/#{name}",
                  bytes_url: "#{RAW_PREFIX}/#{DIR}/#{name}",
                )
              end
            end

            private

            def listing
              body = @http.get(TREES_API, headers: { "Accept" => "application/json" })
              tree = JSON.parse(body).fetch("tree", [])
              tree.select { |t| t["path"].start_with?("#{DIR}/") && t["path"].end_with?(".pdf") }
                  .map { |t| t["path"].delete_prefix("#{DIR}/") }
                  .sort
            rescue JSON::ParserError, KeyError => e
              warn "pdf-library-sdk listing failed: #{e.message}"
              []
            end
          end
        end
      end
    end
  end
end

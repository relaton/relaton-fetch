# frozen_string_literal: true

module Relaton
  module Fetch
    module Adapters
      class Adobe < Adapter
        module Sources
          require "json"

          # The XMP Specification, hosted by Adobe in the xmp-docs git
          # repository under XMPSpecifications/. Three parts, each a PDF
          # whose file name carries the part number:
          #   XMPSpecificationPart1.pdf, Part2, Part3.
          #
          # Parts 2 and 3 are cited normatively-adjacently by ISO 32000-2's
          # bibliography (pdf-association/spec-pdf-core, entries xmp2/xmp3,
          # which point at developer.adobe.com/xmp/docs/XMPSpecifications/);
          # the canonical downloadable copies live in this repository.
          #
          # The dates of record are the editions of the GitHub-hosted PDFs:
          # Part 1 April 2012 (cover), Part 2 © 2016 (revision history: this
          # release follows December 2014; Adobe's site now lists a newer
          # Feb 2022 Part 2 edition not hosted here), Part 3 January 2020.
          class XmpSpecifications < Base
            TREES_API =
              "https://api.github.com/repos/adobe/xmp-docs/git/trees/master" \
              "?recursive=1".freeze
            WEB_PREFIX = "https://github.com/adobe/xmp-docs/blob/master".freeze
            RAW_PREFIX = "https://raw.githubusercontent.com/adobe/xmp-docs/master".freeze
            DIR = "XMPSpecifications".freeze

            FILENAME_PATTERN = /\AXMPSpecificationPart(\d+)\.pdf\z/i.freeze

            PARTS = {
              "1" => {
                title: "XMP Specification Part 1: Data Model, Serialization, " \
                       "and Core Properties",
                date: "2012-04",
              },
              "2" => {
                title: "XMP Specification Part 2: Additional Properties",
                date: "2016",
              },
              "3" => {
                title: "XMP Specification Part 3: Storage in Files",
                date: "2020-01",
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
                m = FILENAME_PATTERN.match(name)
                unless m
                  warn "Skipping unrecognized xmp-docs file: #{DIR}/#{name}"
                  next
                end
                part = m[1]
                meta = PARTS.fetch(part)

                yield SourceEntry.new(
                  slug: "xmp-specification-part",
                  version: part,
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
              warn "xmp-specifications listing failed: #{e.message}"
              []
            end
          end
        end
      end
    end
  end
end

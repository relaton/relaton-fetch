# frozen_string_literal: true

module Relaton
  module Fetch
    module Adapters
      class Adobe < Adapter
        module Sources
          require "date"

          # The standalone font specifications Adobe Type Tools publishes as
          # living documents on GitHub — one Markdown file each, carrying
          # its own document version and "last updated" date in the text:
          #
          #   * Adobe Glyph List Specification (agl-specification/README.md)
          #   * OpenType Feature File Specification (afdko/docs/… .md)
          #
          # The version and date are read from the document itself at crawl
          # time, so a new revision of either is picked up without a curated
          # edit. A document that no longer states them is a broken source,
          # not a record without a version: the parse raises.
          class FontSpecifications < Base
            DOCUMENTS = [
              {
                slug: "adobe-glyph-list-specification",
                title: "Adobe Glyph List Specification",
                repo: "agl-specification",
                branch: "master",
                path: "README.md",
                version_pattern: /Document\s+Version\s+(\d+(?:\.\d+)*)/i,
                date_pattern: /Last\s+updated\s+([A-Za-z]+\s+\d{1,2},\s*\d{4})/i,
              },
              {
                slug: "opentype-feature-file-specification",
                title: "OpenType Feature File Specification",
                repo: "afdko",
                branch: "develop",
                path: "docs/OpenTypeFeatureFileSpecification.md",
                version_pattern: /Document\s+version\s+(\d+(?:\.\d+)*)/i,
                date_pattern: /Last\s+updated\s+(\d{1,2}\s+[A-Za-z]+\s+\d{4})/i,
              },
            ].freeze

            WEB_PREFIX = "https://github.com/adobe-type-tools/%s/blob/%s".freeze
            RAW_PREFIX = "https://raw.githubusercontent.com/adobe-type-tools/%s/%s".freeze

            def initialize(http:)
              @http = http
            end

            # @yieldparam [SourceEntry]
            # @return [Enumerator] when called without a block
            def each_entry
              return enum_for(:each_entry) unless block_given?

              DOCUMENTS.each do |doc|
                text = @http.get(url(RAW_PREFIX, doc))
                version = doc[:version_pattern].match(text)&.[](1)
                date = doc[:date_pattern].match(text)&.[](1)
                unless version && date
                  raise KeyError,
                        "#{doc[:slug]} no longer states its version/date: " \
                        "version=#{version.inspect} date=#{date.inspect}"
                end

                yield SourceEntry.new(
                  slug: doc[:slug],
                  version: version,
                  title: doc[:title],
                  date: Date.parse(date).iso8601,
                  source_repo_path: doc[:path],
                  web_url: url(WEB_PREFIX, doc),
                  bytes_url: url(RAW_PREFIX, doc),
                )
              end
            end

            private

            def url(pattern, doc)
              "#{format(pattern, doc[:repo], doc[:branch])}/#{doc[:path]}"
            end
          end
        end
      end
    end
  end
end

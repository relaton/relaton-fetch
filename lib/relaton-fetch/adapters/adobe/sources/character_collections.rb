# frozen_string_literal: true

module Relaton
  module Fetch
    module Adapters
      class Adobe < Adapter
        module Sources
          require "json"

          # The character-collection repositories of the Adobe Type Tools
          # organisation. Each repository holds the collection's specification
          # (Adobe-<Collection>-<n>.pdf) and the technical notes that describe
          # it (Adobe Technical Note #nnnn, numbered filename).
          #
          # Enumerated from the GitHub trees API so the dataset tracks the
          # repositories: a new collection release or technical note appears
          # without a curated edit.
          class CharacterCollections < Base
            REPOS = [
              { repo: "Adobe-Japan1", branch: "master" },
              { repo: "Adobe-KR", branch: "master" },
              { repo: "Adobe-GB1", branch: "master" },
              { repo: "Adobe-CNS1", branch: "master" },
              { repo: "Adobe-Manga1", branch: "main" },
            ].freeze

            TREES_API = "https://api.github.com/repos/adobe-type-tools/%s/git/trees/%s?recursive=1".freeze
            WEB_PREFIX = "https://github.com/adobe-type-tools/%s/blob/%s".freeze
            RAW_PREFIX = "https://raw.githubusercontent.com/adobe-type-tools/%s/%s".freeze

            TECH_NOTE_PATTERN = /\A(\d{4})\.[^.]+\.pdf\z/i.freeze
            PUBLICATION_PATTERN = /\AAdobe-([A-Za-z0-9]+)-(\d+)\.pdf\z/.freeze

            # Citation metadata for the documents whose PDF carries no readable
            # cover page (the collection PDFs open straight on the glyph
            # table): the document title and, where the citation of record
            # states it, the publication date.
            TITLES = {
              "5031.JapaneseOCF.pdf" => "Kanji Glyph Collections and Glyph Sets",
              "5093.Adobe-Korea1-2.pdf" => "The Adobe-Korea1-2 Character Collection",
              "5097.Adobe-Japan2-0.pdf" =>
                "Adobe-Japan2-0 Character Collection for CID-Keyed Fonts",
              "Adobe-Japan1-7.pdf" =>
                "Adobe-Japan1-7 Character Collection for CID-Keyed Fonts",
              "Adobe-KR-9.pdf" =>
                "Adobe-KR-9 Character Collection for CID-Keyed Fonts",
              "Adobe-GB1-6.pdf" =>
                "Adobe-GB1-6 Character Collection for CID-Keyed Fonts",
              "Adobe-CNS1-7.pdf" =>
                "Adobe-CNS1-7 Character Collection for CID-Keyed Fonts",
              "Adobe-Manga1-0.pdf" =>
                "Adobe-Manga1-0 Character Collection for CID-Keyed Fonts",
            }.freeze

            DATES = {
              "5093.Adobe-Korea1-2.pdf" => "2012-01-12",
              "5097.Adobe-Japan2-0.pdf" => "2003-05-27",
            }.freeze

            def initialize(http:)
              @http = http
            end

            # @yieldparam [SourceEntry]
            # @return [Enumerator] when called without a block
            def each_entry
              return enum_for(:each_entry) unless block_given?

              REPOS.each do |spec|
                listing(spec).each do |path|
                  entry = entry_for(spec, path)
                  if entry
                    yield entry
                  else
                    warn "Skipping unrecognized character-collection file: " \
                         "#{spec[:repo]}/#{path}"
                  end
                end
              end
            end

            private

            def entry_for(spec, path)
              name = File.basename(path)
              if (m = TECH_NOTE_PATTERN.match(name))
                SourceEntry.new(number: m[1], filename: name,
                                title: TITLES[name], date: DATES[name],
                                web_url: url(WEB_PREFIX, spec, path),
                                bytes_url: url(RAW_PREFIX, spec, path),
                                source_repo_path: path)
              elsif (m = PUBLICATION_PATTERN.match(name))
                SourceEntry.new(slug: "adobe-#{m[1].downcase}", version: m[2],
                                filename: name,
                                title: TITLES[name], date: DATES[name],
                                web_url: url(WEB_PREFIX, spec, path),
                                bytes_url: url(RAW_PREFIX, spec, path),
                                source_repo_path: path)
              end
            end

            def url(pattern, spec, path)
              format(pattern, spec[:repo], spec[:branch]) + "/#{path}"
            end

            def listing(spec)
              body = @http.get(format(TREES_API, spec[:repo], spec[:branch]),
                               headers: { "Accept" => "application/json" })
              tree = JSON.parse(body).fetch("tree", [])
              tree.map { |t| t["path"] }.select { |p| p.end_with?(".pdf") }.sort
            rescue JSON::ParserError, KeyError => e
              warn "character-collections listing failed for #{spec[:repo]}: " \
                   "#{e.message}"
              []
            end
          end
        end
      end
    end
  end
end

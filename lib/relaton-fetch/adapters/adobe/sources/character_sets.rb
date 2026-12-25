# frozen_string_literal: true

module Relaton
  module Fetch
    module Adapters
      class Adobe < Adapter
        module Sources
          require "json"

          # The Adobe script character sets of the Adobe Type Tools
          # organisation: Latin, Cyrillic, Greek, and Arabic. Each repository
          # publishes one data file per set (adobe-<script>-<n>.txt) and a
          # GitHub Pages document describing it; the sets are individually
          # cite-able ("supports Adobe Latin 3", "Adobe Arabic Core (AAR1)").
          #
          # Some sets (Adobe Latin 4, Adobe Latin 5, Adobe Cyrillic 3) have no
          # single .txt: their data is split into -combined and -precomposed
          # files beside the HTML page; the -combined file is the set's data
          # file for citation.
          #
          # Enumerated from the GitHub trees API so the dataset tracks the
          # repositories: a new set appears without a curated edit. Titles are
          # the set names of record from each repository's README/Pages.
          class CharacterSets < Base
            TREES_API =
              "https://api.github.com/repos/adobe-type-tools/%s/git/trees/%s" \
              "?recursive=1".freeze
            RAW_PREFIX = "https://raw.githubusercontent.com/adobe-type-tools/%s/%s".freeze
            # The GitHub Pages document per set — the human-readable form of
            # the data file.
            PAGES_PREFIX = "https://adobe-type-tools.github.io/%s".freeze

            # The set's root files: adobe-<script>-<n>.txt or .html.
            SET_PATH = %r{\A(adobe-[a-z]+-\d+)\.(?:txt|html)\z}.freeze
            # The data-file candidates in citation preference order; the
            # -combined file is the set's complete data where no single .txt
            # exists.
            DATA_SUFFIXES = [".txt", "-combined.txt", "-precomposed.txt", ".html"].freeze
            # Descriptive variants of an existing set, not sets of their own.
            VARIANT_PATH = /\Aadobe-[a-z]+-\d+-(?:combined|precomposed|roman)\.txt\z/.freeze

            REPOS = [
              { repo: "adobe-latin-charsets", branch: "master", page: "%s.html" },
              { repo: "adobe-cyrillic-charsets", branch: "master", page: "%s.html" },
              { repo: "adobe-greek-charsets", branch: "master", page: "%s.html" },
              { repo: "adobe-arabic-charsets", branch: "main", page: nil },
            ].freeze

            # The set names of record. The Arabic sets have no ordinal names —
            # the repositories designate them by module (AAR1..AAR5).
            TITLES = {
              "adobe-latin-1"    => "Adobe Latin 1",
              "adobe-latin-2"    => "Adobe Latin 2",
              "adobe-latin-3"    => "Adobe Latin 3",
              "adobe-latin-4"    => "Adobe Latin 4",
              "adobe-latin-5"    => "Adobe Latin 5",
              "adobe-cyrillic-1" => "Adobe Cyrillic 1",
              "adobe-cyrillic-2" => "Adobe Cyrillic 2",
              "adobe-cyrillic-3" => "Adobe Cyrillic 3",
              "adobe-greek-1"    => "Adobe Greek 1",
              "adobe-greek-2"    => "Adobe Greek 2",
              "adobe-arabic-1"   => "Adobe Arabic Core (AAR1)",
              "adobe-arabic-2"   => "Adobe Urdu + Farsi + Punjabi Module (AAR2)",
              "adobe-arabic-3"   => "Adobe Uyghur + Kazakh + Kyrgyz Module (AAR3)",
              "adobe-arabic-4"   => "Adobe Kashmiri + Saraiki + Balti Module (AAR4)",
              "adobe-arabic-5"   => "Adobe Arabic Extended Module (AAR5)",
            }.freeze

            def initialize(http:)
              @http = http
            end

            # @yieldparam [SourceEntry]
            # @return [Enumerator] when called without a block
            def each_entry
              return enum_for(:each_entry) unless block_given?

              REPOS.each do |spec|
                files = listing(spec)
                warn_unrecognized(spec, files)
                sets_in(files).each do |set|
                  m = /\A(adobe-[a-z]+)-(\d+)\z/.match(set)
                  data_file = bytes_file(files, set)

                  yield SourceEntry.new(
                    slug: m[1], version: m[2],
                    title: TITLES.fetch(set),
                    source_repo_path: data_file,
                    web_url: format(PAGES_PREFIX, spec[:repo]) + "/" + page_for(spec, set),
                    bytes_url: format(RAW_PREFIX, spec[:repo], spec[:branch]) +
                               "/#{data_file}",
                  )
                end
              end
            end

            private

            # The Arabic repository has a single document page for all sets.
            def page_for(spec, set)
              spec[:page] ? format(spec[:page], set) : "index.html"
            end

            def sets_in(files)
              files.filter_map { |name| SET_PATH.match(name)&.[](1) }.uniq.sort
            end

            def bytes_file(files, set)
              name = DATA_SUFFIXES.map { |suffix| "#{set}#{suffix}" }
                                  .find { |candidate| files.include?(candidate) }
              name || raise(KeyError, "character set #{set} has no data file")
            end

            def warn_unrecognized(spec, files)
              files.each do |name|
                next if name == "index.html"
                next if SET_PATH.match?(name) || VARIANT_PATH.match?(name)

                warn "Skipping unrecognized character-set file: #{spec[:repo]}/#{name}"
              end
            end

            def listing(spec)
              body = @http.get(format(TREES_API, spec[:repo], spec[:branch]),
                               headers: { "Accept" => "application/json" })
              tree = JSON.parse(body).fetch("tree", [])
              tree.map { |t| t["path"] }
                  .select { |p| %r{\A[^/]+\.(?:txt|html)\z}.match?(p) }
                  .sort
            rescue JSON::ParserError, KeyError => e
              warn "character-sets listing failed for #{spec[:repo]}: #{e.message}"
              []
            end
          end
        end
      end
    end
  end
end

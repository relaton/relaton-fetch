# frozen_string_literal: true

module Relaton
  module Fetch
    module Adapters
      class Adobe < Adapter
        module Sources
          require "date"
          require "json"

          # Adobe's proposal documents for the OpenType/Open Font Format
          # specifications (adobe-type-tools/opentype-spec-drafts). Each
          # proposal is a Markdown document with a YAML front matter block
          # carrying its title and date, rendered to a sibling PDF where one
          # exists; the PDF is the citable bytes. Markdown files with no front
          # matter are working notes, not proposal documents, and are skipped.
          #
          # PDF-only submissions (the ISO SC34/WG3 contributions) carry their
          # citation metadata in PDF_ONLY; byte-identical copies of a rendered
          # proposal live in DUPLICATES.
          class OpenTypeProposals < Base
            TREES_API =
              "https://api.github.com/repos/adobe-type-tools/opentype-spec-drafts" \
              "/git/trees/main?recursive=1".freeze
            WEB_PREFIX =
              "https://github.com/adobe-type-tools/opentype-spec-drafts/blob/main".freeze
            RAW_PREFIX =
              "https://raw.githubusercontent.com/adobe-type-tools/opentype-spec-drafts/main".freeze

            REPO_FILES = %r{\A([^/]+\.md)\z}.freeze
            SKIP = /\A(?:README|LICENSE)\./i.freeze

            # The ISO SC34/WG3 submission: no Markdown source; title and date
            # are the cover page's ("Opting Out of Header Checksums",
            # ISO/IEC JTC 1/SC 29/WG 3, January 2024).
            PDF_ONLY = {
              "WG03_checksum_opt_out.pdf" => {
                slug: "opting-out-of-header-checksums",
                title: "Opting Out of Header Checksums",
                date: "2024-01",
              },
            }.freeze

            # Byte-identical copies of a Markdown-rendered proposal.
            DUPLICATES = {
              "WG03_new_feat_var.pdf" => "newfeatvar.pdf",
            }.freeze

            def initialize(http:)
              @http = http
            end

            # @yieldparam [SourceEntry]
            # @return [Enumerator] when called without a block
            def each_entry
              return enum_for(:each_entry) unless block_given?

              paths = listing
              md_paths, pdf_names = paths.partition { |p| p.end_with?(".md") }
              md_paths.reject! { |p| p.match?(SKIP) }
              pdf_names -= DUPLICATES.keys
              md_stems = md_paths.map { |p| File.basename(p, ".md") }

              md_paths.each do |path|
                entry = md_entry(path, pdf_names)
                yield entry if entry
              end
              pdf_names.each do |path|
                next if md_stems.include?(File.basename(path, ".pdf"))

                yield pdf_only_entry(path)
              end
            end

            private

            def md_entry(path, pdf_names)
              text = @http.get("#{RAW_PREFIX}/#{path}")
              unless text.start_with?("---")
                warn "Skipping working note with no front matter: #{path}"
                return nil
              end

              front = front_matter(text)
              title = front["title"]
              unless title
                raise KeyError, "#{path} carries no front-matter title to cite"
              end

              pdf = "#{File.basename(path, '.md')}.pdf"
              bytes = pdf_names.include?(pdf) ? pdf : path
              SourceEntry.new(
                slug: slug_for(path),
                title: title,
                date: iso_date(front["date"]),
                source_repo_path: bytes,
                web_url: "#{WEB_PREFIX}/#{bytes}",
                bytes_url: "#{RAW_PREFIX}/#{bytes}",
              )
            end

            def pdf_only_entry(path)
              name = File.basename(path)
              meta = PDF_ONLY[name]
              unless meta
                warn "Skipping unrecognized PDF proposal: #{path}"
                return nil
              end

              SourceEntry.new(
                slug: meta.fetch(:slug),
                title: meta.fetch(:title),
                date: meta[:date],
                source_repo_path: path,
                web_url: "#{WEB_PREFIX}/#{path}",
                bytes_url: "#{RAW_PREFIX}/#{path}",
              )
            end

            # The YAML front matter block: a leading --- fence, then
            # `key: value` lines until the closing fence. Only title and date
            # are consumed; quoted values are unquoted.
            def front_matter(text)
              body = text.lines.drop(1).take_while { |line| !line.start_with?("---") }
              body.each_with_object({}) do |line, hash|
                key, value = line.split(":", 2)
                next unless value

                hash[key.strip] = value.strip
                                               .delete_prefix('"')
                                               .delete_suffix('"')
              end
            end

            # Front-matter dates are human-form: a full date ("February 9,
            # 2024") normalises to YYYY-MM-DD, a month-year ("April 2024") to
            # YYYY-MM.
            def iso_date(value)
              return nil if value.nil? || value.empty?

              if /\A[A-Za-z]+\s+\d{4}\z/.match?(value)
                Date.parse(value).strftime("%Y-%m")
              else
                Date.parse(value).iso8601
              end
            end

            def slug_for(path)
              File.basename(path, ".*").downcase.tr("_", "-")
            end

            def listing
              body = @http.get(TREES_API, headers: { "Accept" => "application/json" })
              JSON.parse(body).fetch("tree", [])
                  .map { |t| t["path"] }
                  .select { |p| p.match?(REPO_FILES) || p.end_with?(".pdf") }
                  .sort
            rescue JSON::ParserError, KeyError => e
              warn "opentype-proposals listing failed: #{e.message}"
              []
            end
          end
        end
      end
    end
  end
end

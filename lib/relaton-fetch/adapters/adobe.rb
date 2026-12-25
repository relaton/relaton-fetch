# frozen_string_literal: true

module Relaton
  module Fetch
    module Adapters
      #
      # Adobe — Adobe's technical notes, specifications and character
      # collections, as `relaton-data-adobe` publishes them.
      #
      # A **ported** dataset (`mode :enumerable`): the crawl the repository's own
      # `AdobeFetcher` ran is this adapter now. Nine sources enumerate the
      # upstream material — a cloned git repository, a downloaded catalogue, a
      # curated list — and yield one entry per publication; each entry is built
      # into a record through the Adobe flavor model.
      #
      # What `crawler.rb` does today, kept exactly:
      #
      #   AdobeFetcher::Indexer.build(data_dir:, index_file:, index_v2_file:)
      #   AdobeFetcher::Indexer.zip(INDEX_V1, INDEX_V2)
      #
      # …which is the index half only: the crawl itself was `exe/adobe-fetch`
      # (`AdobeFetcher::Scrape`). Both halves are this adapter now — the entries
      # are the enumeration, the record is `fetch`, and the two indexes are the
      # pipeline's.
      #
      # The repository's crawl **never deletes**: a source that goes quiet is not
      # a deletion, and the corpus is cumulative (the character collections and
      # the normative references are curated). `prune :none` says the same here.
      #
      # See docs/adapters/adobe.md.
      #
      class Adobe < Adapter
        dataset "adobe"
        pubid_flavor :Adobe
        item_class Relaton::Adobe::Item
        display "Adobe"
        source_url "https://github.com/adobe-type-tools/font-tech-notes"
        default_prefix "ADOBE"
        index_name "index-v2"
        # The repository publishes both flavours: `index-v1` is the string
        # docidentifier (`Adobe TN 5014`), `index-v2` the structured Pubid::Adobe
        # id (`{slug: adobe-arabic, version: "1"}`), and every released relaton
        # v2 consumer still reads the former.
        derives_v1 true
        prune :none
        extra_options({
          "source" => {
            type: :string,
            desc: "restrict to named sources, comma-separated (tech-notes, pdf-standards, " \
                  "norm-refs, character-collections, character-sets, xmp-specifications, " \
                  "font-specifications, opentype-proposals, pdf-library-sdk)",
          },
          "pdfs" => {
            type: :boolean,
            default: true,
            desc: "download PDFs and read cover pages for fields not in source metadata " \
                  "(default; --no-pdfs builds from the curated metadata alone)",
          },
          "pdfs_dir" => {
            type: :string,
            desc: "where to cache downloaded PDFs (default: <output>/pdfs)",
          },
          "clone_dir" => {
            type: :string,
            desc: "directory for the font-tech-notes git clone (default: a temporary directory)",
          },
        })

        # Landing-page URL for the font-tech-notes repository — also the
        # canonical webpage attached to each tech note's relaton record.
        BASE_URL = "https://github.com/adobe-type-tools/font-tech-notes".freeze

        TECH_NOTES_REPO_URL =
          "https://github.com/adobe-type-tools/font-tech-notes.git".freeze

        # Web-facing URL prefix for the per-file landing page on GitHub. The
        # fetcher appends `pdfs/<filename>` to this.
        TECH_NOTES_WEB_PREFIX =
          "https://github.com/adobe-type-tools/font-tech-notes/blob/main".freeze

        ADOBE_NAME = "Adobe Systems Incorporated".freeze
        ADOBE_ABBR = "Adobe".freeze

        # Mapping from doctype key to its descriptive title and identifier
        # short code. New doctypes are added here; nothing else in the code
        # base branches on doctype (OCP).
        DOCTYPES = {
          "tech-note" => { title: "Technical Note", short: "ATN" },
          "publication" => { title: "Publication", short: nil },
        }.freeze

        # The ported fetcher's modules, one file each and loaded on first use —
        # `relaton-fetch list` reads this adapter's declarations without loading
        # any of them.
        autoload :Docid, "relaton-fetch/adapters/adobe/docid"
        autoload :SourceEntry, "relaton-fetch/adapters/adobe/source_entry"
        autoload :Source, "relaton-fetch/adapters/adobe/source"
        autoload :Http, "relaton-fetch/adapters/adobe/http"
        autoload :PdfDownloader, "relaton-fetch/adapters/adobe/pdf_downloader"
        autoload :CoverPageOcr, "relaton-fetch/adapters/adobe/cover_page_ocr"
        autoload :CoverPageParser, "relaton-fetch/adapters/adobe/cover_page_parser"
        autoload :Publication, "relaton-fetch/adapters/adobe/publication"

        # Sources namespace — each source lives under Adobe::Sources.
        module Sources
          autoload :Base, "relaton-fetch/adapters/adobe/sources/base"
          autoload :TechNotes, "relaton-fetch/adapters/adobe/sources/tech_notes"
          autoload :PdfStandards, "relaton-fetch/adapters/adobe/sources/pdf_standards"
          autoload :NormRefs, "relaton-fetch/adapters/adobe/sources/norm_refs"
          autoload :CharacterCollections,
                   "relaton-fetch/adapters/adobe/sources/character_collections"
          autoload :CharacterSets, "relaton-fetch/adapters/adobe/sources/character_sets"
          autoload :XmpSpecifications, "relaton-fetch/adapters/adobe/sources/xmp_specifications"
          autoload :FontSpecifications,
                   "relaton-fetch/adapters/adobe/sources/font_specifications"
          autoload :OpenTypeProposals,
                   "relaton-fetch/adapters/adobe/sources/opentype_proposals"
          autoload :PdfLibrarySdk, "relaton-fetch/adapters/adobe/sources/pdf_library_sdk"
        end

        # @return [Hash] the Adobe organization, as a relaton contributor hash
        def self.adobe_org_hash
          {
            "name" => [{ "content" => ADOBE_NAME }],
            "abbreviation" => { "content" => ADOBE_ABBR },
          }
        end

        # @return [Hash] Adobe as the publisher contributor
        def self.adobe_publisher_contributor
          {
            "role" => [{ "type" => "publisher" }],
            "organization" => adobe_org_hash,
          }
        end

        #
        # Every publication the selected sources yield, one record each.
        #
        # @param ctx [Context]
        # @return [Array<Record>]
        # @raise [Errors::Error] `--source` named a source that does not exist
        #
        def enumerate(ctx)
          sources(ctx).flat_map { |source| source.each_entry.to_a }.map { |entry| record_for(entry) }
        end

        #
        # One publication, built through the Adobe flavor model.
        #
        # @param record [Record]
        # @param ctx [Context]
        # @return [Document]
        #
        def fetch(record, ctx)
          hash = publication(ctx).build(record.raw["entry"])
          Document.new(
            item: Relaton::Adobe::Item.from_hash(hash, {}),
            fetched_at: Date.today,
            source_url: record.url,
          )
        end

        #
        # The repository's own file name: the identifier's short code plus its
        # version — `atn5014`, `adobe-arabic-1`, `pdf-reference-1.7`.
        #
        # @param doc [Document]
        # @return [String]
        #
        def file_name_for(doc)
          Docid.from_string(doc.printed_id.to_s).filename_stem
        end

        private

        # The sources this crawl reads: every one, or the ones `--source` names.
        def sources(ctx)
          available = available_sources(ctx)
          requested = requested_sources(ctx)
          return available.values unless requested

          unknown = requested - available.keys
          unless unknown.empty?
            raise Errors::Error, "unknown Adobe source(s): #{unknown.join(', ')}; " \
                                 "available: #{available.keys.join(', ')}"
          end

          requested.map { |name| available[name] }
        end

        # The source registry. Adding a new source is adding one entry here and
        # one {Sources::<Name>} file.
        def available_sources(ctx)
          http = Http.new(ctx.http)
          {
            "tech-notes" => Sources::TechNotes.new(clone_dir: clone_dir(ctx)),
            "pdf-standards" => Sources::PdfStandards.new(http: http),
            "norm-refs" => Sources::NormRefs.new,
            "character-collections" => Sources::CharacterCollections.new(http: http),
            "character-sets" => Sources::CharacterSets.new(http: http),
            "xmp-specifications" => Sources::XmpSpecifications.new(http: http),
            "font-specifications" => Sources::FontSpecifications.new(http: http),
            "opentype-proposals" => Sources::OpenTypeProposals.new(http: http),
            "pdf-library-sdk" => Sources::PdfLibrarySdk.new(http: http),
          }
        end

        # `--source tech-notes,pdf-standards` — the repository's own repeatable
        # `--source`, spelled as one comma-separated list because a CLI flag is
        # one word.
        #
        # @return [Array<String>, nil]
        def requested_sources(ctx)
          raw = ctx.options.extra[:source] || ctx.options.extra["source"]
          return nil if raw.to_s.strip.empty?

          raw.to_s.split(",").map(&:strip).reject(&:empty?)
        end

        # `--clone-dir DIR`; the repository's default is a directory under the
        # system temporary directory, an input cache rather than output.
        def clone_dir(ctx)
          ctx.options.extra[:clone_dir] || ctx.options.extra["clone_dir"] ||
            Sources::TechNotes::DEFAULT_CLONE_DIR
        end

        # The cover-page read is the DEFAULT: the committed corpus carries the
        # date, version, edition and copyright the cover pages state, and a
        # crawl that rebuilt a record from the curated metadata alone would
        # thin it (relaton-data-adobe, 2026-12-25: a `--limit 20` run rewrote
        # 20 records and 16 of them lost their date). `--no-pdfs` opts out.
        # A dry run writes nothing at all, and the PDF cache is a write.
        def pdfs?(ctx)
          return false if ctx.options.dry_run

          raw = ctx.options.extra.key?(:pdfs) ? ctx.options.extra[:pdfs] : ctx.options.extra["pdfs"]
          raw.nil? ? true : [true, "true", "1"].include?(raw)
        end

        def pdfs_root(ctx)
          ctx.options.extra[:pdfs_dir] || ctx.options.extra["pdfs_dir"]
        end

        def publication(ctx)
          Publication.new(ctx, pdfs: pdfs?(ctx), pdfs_root: pdfs_root(ctx))
        end

        # @param entry [SourceEntry]
        # @return [Record]
        def record_for(entry)
          docid = entry.to_docid
          Record.new(
            id: docid.to_s,
            url: entry.web_url || entry.bytes_url,
            raw: { "entry" => entry },
          )
        end
      end
    end
  end
end

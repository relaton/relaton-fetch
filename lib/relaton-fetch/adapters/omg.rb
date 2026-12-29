# frozen_string_literal: true

require "date"

module Relaton
  module Fetch
    module Adapters
      #
      # OMG — the Object Management Group's Specifications Catalog, as
      # `relaton-data-omg` publishes it.
      #
      # A **ported** dataset (`mode :enumerable`): the crawl the repository's own
      # `OmgFetcher` ran is this adapter now. The catalog landing page embeds a
      # JSON-LD block whose `@imports` list every specification's About page —
      # the acronym list, with no listing markup to scrape — and each About page
      # links the specification's version pages, whose URL shape is
      # `/spec/<ACRONYM>/<VERSION>` with the version's spaces as slashes. One
      # record per specification version.
      #
      # What `crawler.rb` does today, kept exactly:
      #
      #   store = OmgFetcher::YamlStore.new("data")
      #   OmgFetcher::Build.run(store: store)
      #   OmgFetcher::Indexer.build(data_dir:, index_file:, index_v2_file:)
      #   OmgFetcher::Indexer.zip(INDEX_V1, INDEX_V2)
      #
      # The enumeration, the file names and the record content are the
      # repository's; what moves is where the work happens. The listing requests
      # go through `ctx.http`. The spec page itself is read by
      # `Relaton::Omg::Scraper`, which owns every per-page parse and its own
      # agent — the flavor's parser is not re-implemented here — so its request
      # goes through `ctx.http.paced`. The shared pacer, the per-host gate and
      # the governor apply to both.
      #
      # The repository's crawl **never deletes**: `Build` writes and updates,
      # `Indexer` rebuilds both indexes over whatever `data/` holds, and a
      # document that disappeared from the catalog is a source's silence rather
      # than a deletion. `prune :none` says the same here.
      #
      # See docs/adapters/omg.md.
      #
      class Omg < Adapter
        dataset "omg"
        pubid_flavor :Omg
        item_class Relaton::Omg::Item
        display "OMG"
        source_url "https://www.omg.org/spec"
        default_prefix "OMG"
        index_name "index-v2"
        derives_v1 true
        prune :none
        delay 1.2
        extra_options({
          "acronyms" => {
            type: :string,
            desc: "restrict to a comma-separated list of specification acronyms " \
                  "(a partial crawl; the index still covers everything on disk)",
          },
        })

        SPEC_URL = "https://www.omg.org/spec".freeze
        ABOUT_RE = %r{https://www\.omg\.org/spec/([A-Za-z0-9]+)/About-}.freeze
        # The per-version About link (/spec/<ACRO>/<VERSION>/About-<ACRO>,
        # absolute or root-relative) is the one-per-version signal; asset and
        # format links (PDF, XMI, issue-tracker paths) never carry the About tail.
        VERSION_RE = %r{href="(?:https://www\.omg\.org)?/spec/([A-Za-z0-9]+)/([0-9][^"]*)/About-\1"}.freeze
        # The same link as a stored record's source carries it — the catalog's
        # spelling of the version, which {#index_aliases} files the record under
        # beside the page's own designation.
        ABOUT_LINK = %r{\Ahttps://www\.omg\.org/spec/([A-Za-z0-9]+)/([0-9][^/]*(?:/[^/]+)*)/About-\1\z}.freeze

        #
        # Every specification version the catalog lists, one record each.
        #
        # @param ctx [Context]
        # @return [Array<Record>]
        #
        def enumerate(ctx)
          acronyms(ctx).flat_map { |acronym| versions(ctx, acronym).map { |version| record_for(acronym, version) } }
        end

        #
        # One specification version, parsed by the flavor's own Scraper.
        #
        # @param record [Record]
        # @param ctx [Context]
        # @return [Document]
        # @raise [Errors::UpstreamChanged] the version page is gone
        # @raise [Errors::Throttled] omg.org rate-limited the page's every attempt
        # @raise [Errors::UpstreamError] the page could not be read
        #
        def fetch(record, ctx)
          item = ctx.http.paced(record.url) { scrape(record) }
          unless item
            raise Errors::UpstreamChanged,
                  "#{record.printed_id}: the specification page at #{record.url} has no document"
          end

          Document.new(
            item: item,
            fetched_at: Date.today,
            source_url: record.url,
            # The row names a specification by its **catalog** version; the
            # designation of record is the page's own version, which the catalog
            # can spell differently (`1.5 beta1` against `1.5 beta` — six
            # published records). The document therefore carries its own
            # designation for the pipeline's row-identity check, and the file
            # name the catalog's spelling gives it, which is what the published
            # corpus is keyed on.
            provenance: {
              "record_id" => document_id(item),
              "file_name" => record.raw["slug"],
            },
          )
        end

        #
        # The repository's own file name: `<acronym>-<version>` with the
        # version's spaces and slashes as dashes. The catalog's spelling, not
        # the page's, is what the published corpus is keyed on.
        #
        # @param doc [Document]
        # @return [String]
        #
        def file_name_for(doc)
          doc.provenance && doc.provenance["file_name"] || self.class.slug_for(doc.printed_id.to_s)
        end

        #
        # The row a record answers to under its **catalog** spelling.
        #
        # The catalog spells a version as it appears in a URL
        # (`/spec/ALMAS/1.5/Beta1` → `OMG ALMAS 1.5 Beta1`) where the version
        # page prints its own (`OMG ALMAS 1.5 beta`). The legacy indexer
        # accumulated one row per spelling — a page's designation changed under a
        # URL that did not — and a rebuild from `data/` keys one row per record
        # on the designation of record, so the cutover dropped 21 of them (261
        # rows to 240, no record lost). The catalog spelling is what a client
        # reads off the specification's own `This Document:` link, so it is
        # answered here as an alias: the record's source URL, spelled the way
        # {#enumerate} spells a catalog version and parsed like any other
        # designation.
        #
        # A record whose catalog spelling parses to its own designation (223 of
        # the 240 published records) never had a second row, and gets none. A
        # record with no recognizable About link, or a spelling pubid cannot
        # read, answers nothing — never a failed build.
        #
        # @param item [Relaton::Omg::Item] the stored record
        # @return [Array<Pubid::Omg::Identifier>] the catalog spelling, or none
        #
        def index_aliases(item)
          spelling = catalog_spelling(item)
          return [] unless spelling

          alias_id = parse_pubid(spelling)
          primary = parse_pubid(document_id(item))
          return [] unless alias_id && primary
          return [] if alias_id.to_s == primary.to_s

          [alias_id]
        rescue Pubid::Errors::Error
          []
        end

        private

        def scrape(record)
          Relaton::Omg::Scraper.scrape_page(record.printed_id)
        rescue Relaton::RequestError => e
          raise upstream_error(record, e)
        end

        def upstream_error(record, request_error)
          message = "#{record.printed_id}: #{request_error.message}"
          refusal = request_error.cause
          return Errors::UpstreamError.new(message, url: record.url) unless refusal.is_a?(Relaton::Core::HttpError)

          status = refusal.response_code.to_i
          return Errors::UpstreamError.new(message, status: status, url: record.url) unless status == 429

          hint = Pacing::Governor.seconds_from(refusal.page.response["retry-after"])
          Errors::Throttled.new(message, retry_after: hint, url: record.url)
        end

        # @return [Array<String>] every specification acronym in the catalog,
        #   or the ones `--acronyms` restricts the crawl to (a partial crawl)
        def acronyms(ctx)
          requested = requested_acronyms(ctx)
          return requested if requested

          body = ctx.http.get(SPEC_URL).body
          body.scan(ABOUT_RE).map { |(acronym)| acronym }.uniq.sort
        end

        # `--acronyms UML,AMI4CCM` — the repository's own `acronyms:` argument.
        # A restricted crawl skips the landing page altogether.
        #
        # @return [Array<String>, nil]
        def requested_acronyms(ctx)
          raw = ctx.options.extra[:acronyms] || ctx.options.extra["acronyms"]
          return nil if raw.to_s.strip.empty?

          raw.to_s.split(",").map(&:strip).reject(&:empty?).sort
        end

        # @param acronym [String]
        # @return [Array<String>] version query strings ("2.5.1", "2.0 beta 2")
        def versions(ctx, acronym)
          body = ctx.http.get("#{SPEC_URL}/#{acronym}/About-#{acronym}").body
          body.scan(VERSION_RE).map { |(_, segment)| segment.split("/").join(" ") }.uniq.sort
        end

        # @param acronym [String]
        # @param version [String]
        # @return [Record]
        def record_for(acronym, version)
          printed = "OMG #{acronym} #{version}"
          Record.new(
            id: printed,
            url: "#{SPEC_URL}/#{acronym}/#{version.gsub(' ', '/')}",
            raw: { "acronym" => acronym, "version" => version, "slug" => slug_for(acronym, version) },
          )
        end

        # The repository's `Build.slug`.
        def slug_for(acronym, version)
          "#{acronym.downcase}-#{version.downcase.tr(' /', '-')}"
        end

        # The document's own designation — its primary docidentifier.
        def document_id(item)
          docid = item.docidentifier.find(&:primary) || item.docidentifier.first
          docid&.content&.to_s
        end

        # The catalog's spelling of a stored record, read back off the source
        # link the version page carries under `This Document:`
        # `https://www.omg.org/spec/<ACRONYM>/<VERSION>/About-<ACRONYM>`, with
        # the version's slashes as spaces — the same walk {#enumerate} takes
        # from a version link to a printed designation.
        #
        # @param item [Relaton::Omg::Item] the stored record
        # @return [String, nil]
        def catalog_spelling(item)
          Array(item.source).filter_map do |source|
            match = source.content.to_s.match(ABOUT_LINK)
            next unless match

            "OMG #{match[1]} #{match[2].split('/').join(' ')}"
          end.first
        end
      end
    end
  end
end

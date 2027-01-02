# frozen_string_literal: true

require "relaton/core"
require "fileutils"
require "net/http"
require "relaton/ogc"
require_relative "core"
module Relaton
  module Fetch
    module Fetchers
      class Ogc < Core
        autoload :Scraper, "relaton-fetch/fetchers/ogc/scraper"
        ENDPOINT = "https://raw.githubusercontent.com/opengeospatial/NamingAuthority/master/definitions/docs/docs.json"

        def initialize(output, format)
          super
          @etagfile = File.join output, "etag.txt"
          @docids = []
          @dupids = Set.new
        end

        def log_error(msg)
          Relaton::Ogc::Util.error msg
        end

        def index
          # `pubid_class:` on the producer too: FileIO#save only calls `to_hash`
          # when the value is an instance of it, so without it the crawl writes
          # v1-shaped rows under a v2 name, silently.
          @index ||= Relaton::Index.find_or_create(
            :ogc, file: "#{Relaton::Ogc::INDEXFILE}.yaml", pubid_class: ::Pubid::Ogc::Identifier
          )
        end

        def fetch(_source = nil) # rubocop:disable Metrics/AbcSize
          get_data do |etag, json|
            no_errors = true
            json.each_value { |hit| fetch_doc(hit) || no_errors = false }
            if @dupids.any?
              Relaton::Ogc::Util.warn "Duplicated documents: #{@dupids.to_a.join(', ')}"
            end
            self.etag = etag if no_errors
            index.save
            report_errors
          end
        end

        def fetch_doc(hit)
          return if hit["type"] == "CC"
          # The list entry carries the whole record payload, so an unchanged
          # entry skips the parse and the write (the digest ledger).
          return if unchanged?(hit["identifier"], hit)

          bib = Scraper.parse_page hit, @errors
          file = write_document bib
          note_digest(hit["identifier"], hit, file: file) if file
          true
        rescue StandardError => e
          Relaton::Ogc::Util.error "Fetching document: #{hit['identifier']}\n" \
                     "#{e.class} #{e.message}\n#{e.backtrace}"
          false
        end

        # @return [String, nil] the file written, or nil for a duplicate
        def write_document(bib) # rubocop:disable Metrics/AbcSize
          docid = bib.docidentifier[0].content
          if @docids.include?(docid)
            @dupids << docid
            return nil
          end

          @docids << docid
          file = file_name bib
          index.add_or_update index_id(docid), file
          force_write file, serialize(bib)
          file
        end

        #
        # The index key. Stored as a `Pubid::Ogc::Identifier` so the published
        # index-v2 rows are pubid hashes the consumer can narrow on. A docid
        # pubid rejects is logged and indexed as the plain string, so one bad
        # record never aborts a crawl.
        #
        # @param docid [String]
        # @return [Pubid::Ogc::Identifier, String]
        #
        def index_id(docid)
          ::Pubid::Ogc::Identifier.parse docid
        rescue StandardError => e
          Relaton::Ogc::Util.warn "Failed to parse pubid `#{docid}`: #{e.message}"
          docid
        end

        def file_name(bib)
          name = bib.docidentifier[0].content.upcase.gsub(/[\s:.]/, "_")
          "#{@output}/#{name}.#{@ext}"
        end

        def to_yaml(bib)
          Relaton::Ogc::Item.to_yaml bib
        end

        def to_xml(bib)
          Relaton::Ogc::Bibdata.to_xml bib
        end

        def to_bibxml(_bib)
          raise NotImplementedError, "OGC does not support bibxml format"
        end

        # @return [String, nil]
        def etag
          @etag ||= if File.exist? @etagfile
                      File.read @etagfile, encoding: "UTF-8"
                    end
        end

        # @param e_tag [String]
        def etag=(e_tag)
          File.write @etagfile, e_tag, encoding: "UTF-8"
        end

        def get_data # rubocop:disable Metrics/AbcSize
          uri = URI(ENDPOINT)
          headers = {}
          headers["If-None-Match"] = etag if etag
          http = Net::HTTP.new(uri.host, uri.port)
          http.use_ssl = uri.scheme == "https"
          resp = http.get(uri.request_uri, headers)
          case resp.code.to_i
          when 200
            json = Relaton::Json.parse_external(resp.body)
            block_given? ? yield(resp["etag"], json) : json
          when 304 then []
          else raise Relaton::RequestError, "Could not access #{ENDPOINT}"
          end
        end
      end
    end
  end
end

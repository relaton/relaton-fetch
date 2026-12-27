# frozen_string_literal: true

require "date"
require "open3"
require "tempfile"

# The flavor's designation and parser: the adapter maps a mailing row through
# them (relaton lazy-loads a flavor, and naming these constants is what loads
# them).
require "relaton/aia"

module Relaton
  module Fetch
    module Adapters
      #
      # AIA — the National Aerospace Standards, as `relaton-data-aia` publishes
      # them.
      #
      # A **mailing** dataset (`mode :enumerable`): AIA publishes no catalogue
      # search, no JSON endpoint and no Crossref source. What it publishes is
      # one **NAS/NASM mailing** a month at
      # `https://www.aia-aerospace.org/standards/` — a PDF memorandum addressed
      # to the National Aerospace Standards Committee, listing the standards the
      # mailing carries in a fixed column layout. Fourteen public mailings at
      # the 2026-12-27 count, holding 198 standards between them.
      #
      # Enumeration therefore reads each mailing once and yields one record per
      # row; the rows are carried in the record's `raw`, so `fetch` maps a row
      # without reading the PDF a second time. The PDFs are read with
      # `pdftotext -layout` (poppler), the tool the Adobe adapter reads its
      # tech-note covers with — the one external binary this dataset needs. See
      # docs/adapters/aia.md.
      #
      class Aia < Adapter
        STANDARDS = "https://www.aia-aerospace.org/standards/".freeze

        # The mailings the standards page links, by the file name AIA gives
        # them (`25-10-NAS-Mailing-31-October-2025.pdf`).
        MAILING_PDF = %r{href="([^"]*NAS-Mailing[^"]*\.pdf)"}i.freeze

        # One mailing's **status legend**, as the memorandum prints it: the
        # code the `Status` column carries and what it stands for.
        LEGEND = Relaton::Shareable.deep_freeze(
          "**" => "New Revision",
          "*" => "Inactive for New Design",
          "+" => "New Standard",
          "X" => "Cancelled",
          "R" => "Reaffirmed",
          "RA" => "Reactivated",
          "S" => "Stabilized",
          "A" => "Amendment",
        ).freeze

        dataset "aia"
        pubid_flavor :Aia
        item_class Relaton::Aia::Item
        display "AIA"
        source_url STANDARDS
        default_prefix "AIA"
        index_name "index-v2"
        # The repository publishes **no legacy index**: it postdates the pubid
        # migration, so no released consumer reads an `index-v1` from it.
        derives_v1 false
        prune :guard

        #
        # The mailings the standards page links, in the order it links them.
        #
        # @param ctx [Context]
        # @return [Array<Record>] one record per standard the mailings carry
        # @raise [Errors::UpstreamChanged] a page that links no mailing
        # @raise [Errors::UpstreamError] a mailing could not be read
        #
        def enumerate(ctx)
          pdfs = ctx.http.get(STANDARDS).body.to_s.scan(MAILING_PDF).flatten.uniq
          if pdfs.empty?
            raise Errors::UpstreamChanged,
                  "#{STANDARDS}: the page links no NAS/NASM mailing"
          end

          pdfs.flat_map { |pdf| mailing_records(pdf, ctx) }
        end

        # @param record [Record]
        # @param ctx [Context]
        # @return [Document]
        # @raise [Errors::UpstreamChanged] the row could not be mapped
        def fetch(record, ctx)
          row = record.raw
          Document.new(
            item: Relaton::Aia::Parser.parse(row),
            fetched_at: Date.today,
            source_url: record.url,
            provenance: { "record_id" => record.printed_id,
                          "mailing" => row["url"],
                          "revision" => row["revision"],
                          "status_code" => row["status"] },
          )
        rescue Errors::Error
          raise
        rescue StandardError => e
          raise Errors::UpstreamChanged,
                "#{record.printed_id}: the mailing row could not be mapped " \
                "(#{e.class}: #{e.message})"
        end

        #
        # The text of one mailing PDF, as `pdftotext -layout` renders it. The
        # external binary is this dataset's boundary: a machine without poppler
        # answers nil, and the crawl reports that rather than indexing nothing
        # silently.
        #
        # @param body [String] a mailing PDF's bytes
        # @return [String, nil] the layout text, nil when it could not be read
        #
        def self.pdf_text(body)
          file = Tempfile.new(["aia-nas-mailing", ".pdf"])
          file.binmode
          file.write body
          file.flush
          out, status = Open3.capture2("pdftotext", "-layout", file.path, "-")
          status.success? ? out : nil
        rescue StandardError
          nil
        ensure
          file&.close!
        end

        private

        # @param pdf [String] a mailing PDF's URL
        # @param ctx [Context]
        # @return [Array<Record>] one record per standard the mailing carries
        # @raise [Errors::UpstreamError] the PDF could not be read as text
        # @raise [Errors::UpstreamChanged] a mailing that carries no row
        def mailing_records(pdf, ctx)
          url = Relaton::Core::Escape.unescape_html(pdf)
          text = self.class.pdf_text(ctx.http.get(url).body.to_s)
          unless text
            raise Errors::UpstreamError,
                  "#{url}: the mailing could not be read as text " \
                  "(pdftotext is not installed, or the PDF is not a text PDF)"
          end

          rows = MailingText.rows(text)
          if rows.empty?
            raise Errors::UpstreamChanged, "#{url}: the mailing carries no standard"
          end

          rows.map do |row|
            designation = Relaton::Aia::Designation.for(row["designation"], row["revision"])
            Record.new(
              id: designation.canonical,
              url: url,
              # The date the mailing was circulated: what `--since` filters on.
              updated_at: row["date"] && Date.parse(row["date"]),
              raw: row.merge("url" => url),
            )
          end
        end

        #
        # The rows of one mailing's layout text. A mailing is a table whose
        # columns are fixed by the layout render — designation, date, revision,
        # status, project/custodian, the 3D flag, and a title that wraps over
        # as many lines as it needs. Everything else on the page (the
        # memorandum's head and address block, the table's own header, the page
        # footers, the status legend, the enclosures line) sits left of the
        # title column, so a line is a title line exactly when it starts there.
        #
        # A title cell is **centered** on its row: the layout render puts as
        # many of its lines above the row line as below it, and the row line
        # itself carries the fragment in the middle. The lines between two rows
        # are therefore split between them — the earlier row takes as many as
        # it has above it, and the rest belong to the next — and a row's title
        # is its fragments read in line order.
        #
        #   SCREW, CAPTIVE, PAN HEAD, OFFSET            <- above (line 13)
        #   NAS0132  …  3  **  P755AIA-17446  Y  CRUCIFORM RECESS, TITANIUM, …  (line 14)
        #   SHEAR, METRIC                               <- below (line 15)
        #
        class MailingText
          # A table row: a designation and its columns. The designation column is
          # one of AIA's series tokens and everything up to the next column
          # (`NASM45938/3` carries its style suffix inside the token). The date
          # column is optional here because a mailing may wrap it: when the
          # column is narrow the layout render splits the date across the lines
          # above and below the row (`September 30,` / `2026`), so the row line
          # carries the date's two neighbours and not the date itself — the
          # memorandum's own date is read once, off its head ({MEMORANDUM_DATE}).
          ROW = /\A\s*((?:NASM|NAS|NAM|NA|MS)\S*)\s{2,}(?:([A-Z][a-z]+\s+\d{1,2},\s+\d{4})\s+)?(\S+)\s+(\S+)\s+(\S+)\s+([YN])\b\s*(.*)\z/i.freeze

          # A date, as every mailing prints it.
          DATE = /\A[A-Z][a-z]+\s+\d{1,2},\s+\d{4}\z/.freeze

          # The memorandum's own date, stated once under its title: the date of
          # every row it carries.
          MEMORANDUM_DATE = /\A\s*([A-Z][a-z]+\s+\d{1,2},\s+\d{4})\s*\z/i.freeze

          # The table's own header row, which states where the title column
          # starts: everything after its `3D` column is a title.
          HEADER = /NAS No\./i.freeze
          THREE_D = "3D".freeze
          # Where the title column starts when the mailing prints no header.
          DEFAULT_TITLE_COLUMN = 90

          # One row's title, in the pieces the layout render split it into.
          Title = Struct.new(:above, :own, :below, keyword_init: true) do
            # @return [Array<Array(Integer, String)>] every fragment with the
            #   line it was read from
            def fragments
              [*above, own, *below]
            end

            # @return [String] the title, its fragments in line order
            def to_s
              fragments.sort_by(&:first).map(&:last).reject(&:empty?).join(" ")
            end
          end

          # @param text [String] one mailing's layout text
          # @return [Array<Hash>] one row per standard, in the mailing's order
          def self.rows(text)
            new(text).rows
          end

          # @param text [String] one mailing's layout text
          def initialize(text)
            @lines = text.to_s.lines.map(&:chomp)
            @title_column = title_column
            @date = memorandum_date
          end

          # @return [Array<Hash>] `designation`, `revision`, `title`, `date`,
          #   `status`, `project`
          def rows
            @rows = []
            @titles = []
            @lines.each_with_index do |line, index|
              if (match = line.match(ROW))
                @rows << row_of(index, match)
              elsif title_line?(line)
                @titles << [index, line.strip]
              end
            end
            assign_titles
            @rows.each do |row|
              row["date"] ||= wrapped_date(row["_index"])
              row["title"] = row.delete("_title").to_s
            end
          end

          private

          # @param index [Integer] the row's line
          # @param match [MatchData] a {ROW} match
          # @return [Hash] the row, its title still in fragments
          def row_of(index, match)
            designation, date, revision, status, project, _three_d, title =
              match.captures
            { "designation" => designation, "revision" => revision,
              "date" => date, "status" => status, "project" => project,
              "_index" => index,
              "_title" => Title.new(above: [], own: [index, title.to_s.strip], below: []) }
          end

          # A row whose date column wrapped (`September 30,` above it, `2026`
          # below) takes its date from those two fragments; the memorandum's
          # head is the last resort, and is only trustworthy for the mailings
          # whose rows state no date of their own.
          #
          # @param index [Integer] the row's line
          # @return [String, nil]
          def wrapped_date(index)
            parts = [@lines[index - 1], @lines[index + 1]].map { |line| column_text(line) }
            text = parts.compact.join(" ").strip
            text.match?(DATE) ? text : @date
          end

          # @param line [String, nil] a layout line
          # @return [String, nil] its text left of the title column
          def column_text(line)
            return nil unless line

            text = line[0, @title_column].to_s.strip
            text.empty? ? nil : text
          end

          # The memorandum's own date: the line under its title that states
          # one. Some mailings reuse the previous month's head, so a row's own
          # date column is the date of record ({#wrapped_date}).
          #
          # @return [String, nil]
          def memorandum_date
            line = @lines.find { |l| l.match?(MEMORANDUM_DATE) }
            line && line[MEMORANDUM_DATE, 1]
          end

          # Where the title column starts: after the header's `3D` column.
          #
          # @return [Integer]
          def title_column
            header = @lines.find { |line| line.match?(HEADER) }
            column = header && header.index(THREE_D)
            column || DEFAULT_TITLE_COLUMN
          end

          # @param line [String]
          # @return [Boolean] whether the line starts in the title column
          def title_line?(line)
            line[/\A */].length > @title_column && !line.strip.empty?
          end

          # Split the title lines between the rows, each cell taking as many
          # lines below its row as it has above it (the cells are centered), and
          # give the last row everything after it.
          #
          # @return [Array<Hash>]
          def assign_titles
            return @rows if @rows.empty?

            carry = @titles.select { |index, _| index < @rows.first["_index"] }
            @rows.each_with_index do |row, position|
              row["_title"].above.concat(carry)
              last = position == @rows.size - 1
              between = @titles.select do |index, _|
                index > row["_index"] &&
                  (last || index < @rows[position + 1]["_index"])
              end
              taken = last ? between.size : [carry.size, between.size].min
              row["_title"].below.concat(between.first(taken))
              carry = between.drop(taken)
            end
            @rows
          end
        end
      end
    end
  end
end

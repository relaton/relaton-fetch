# frozen_string_literal: true

require "date"
require "relaton/gb"
require "pubid"

module Relaton
  module Fetch
    module Adapters
      class Gb < Adapter
        #
        # Builds the engineering-construction national standards (GB/GB-T/GB-Z
        # 5xxxx) from the two official sources:
        #
        # * 住房和城乡建设部 标准公告 (Mohurd): the official announcements — the
        #   announcement number, the approving/publication date, the
        #   implementation date, the standard number and name, and the portal
        #   URL of the notice;
        # * 国标电子书库 (Ebook): the catalogue of 中国建筑标准设计研究院 — every
        #   edition (including superseded ones and standards published before
        #   2000) with its 发布日期, 实施日期, 废止日期 and 现行/废止 status.
        #
        # A designation is one record: the current edition when the e-book
        # library lists more than one (an edition note such as （2018年版） is
        # the printed secondary identifier), the official announcement the
        # primary source and the e-book entry the catalogue/status source.
        # Designations the announcement archive does not reach (before 2000)
        # and brand-new standards the e-book library has not yet listed are
        # covered by the other source.
        #
        module Official
          # A GB/GB-T/GB-Z 5xxxx 编号 as the e-book library spells it, e.g.
          # "GB50016-2014(2018年版)", "GB/T50378-2019", "GB 50285-98".
          CODE_RE = /\A(GB(?:\/T|\/Z)?)\s*(\d+(?:\.\d+)*)\s*[-—－]\s*(\d{2,4})(?:\s*[（(]([^）)]*)[）)])?\z/.freeze
          ENGINEERING_RE = /\AGB(?:\/T|\/Z)?\s*5\d{4}/.freeze
          # Catalogue rows that are not standards: drafts, translations and the
          # commentary volumes (条文说明).
          DRAFT_RE = /征求意见|公示|英文版|英文|条文说明|局部修订稿|送审|报批/.freeze
          # The e-book library's status words → the Relaton stage vocabulary.
          STATUS_STAGES = {
            "现行" => "activated",
            "废止" => "obsoleted",
            "被代替" => "replaced",
            "即将实施" => "published",
          }.freeze
          PUBLISHERS = {
            mohurd: ["中华人民共和国住房和城乡建设部",
                     "Ministry of Housing and Urban-Rural Development of the People's Republic of China"].freeze,
            moc: ["中华人民共和国建设部",
                  "Ministry of Construction of the People's Republic of China"].freeze,
          }.freeze
          MINISTRY_RENAMED_YEAR = 2008
          WORKERS = Mohurd::WORKERS

          # One engineering-construction standard.
          Record = Data.define(
            :docid, :printed, :title, :published, :implemented, :abolished,
            :status, :publisher, :source
          )

          module_function

          # The full official record list: the ministry's announcements
          # reconciled with the e-book library's catalogue.
          #
          # @param http [HTTP] the crawl's agent
          # @param workers [Integer] concurrent article/list fetches
          # @return [Array<Record>]
          def records(http, workers: WORKERS)
            announcements = Mohurd.each_announcement(http, workers: workers).to_a
            entries = Ebook.each_entry(http, workers: [workers, Ebook::PAGE_WORKERS].min).to_a
            reconcile(announcements, entries)
          end

          # Reconcile parsed announcements and e-book entries into one record
          # per base designation (pure; the network walk is `records`).
          #
          # @param announcements [Array<Mohurd::Announcement>]
          # @param entries [Array<Ebook::Entry>]
          # @return [Array<Record>]
          def reconcile(announcements, entries)
            ebook = select_entries(entries)
            by_code = announcements.group_by(&:code)
            keys = (ebook.keys + by_code.keys).uniq.sort
            keys.filter_map do |base|
              docid = parse_pubid(base)
              next unless docid

              entry_pair = ebook[base]
              entry = entry_pair&.last
              parsed = entry_pair&.first
              ann = pick_announcement(parsed, entry, by_code[base] || [])
              build_record(docid, base, parsed, entry, ann)
            end
          end

          # @param base [String]
          # @return [Pubid::Gb::Identifier, nil]
          def parse_pubid(base)
            ::Pubid::Gb::Identifier.parse(base)
          rescue StandardError
            nil
          end

          # @param text [String, nil]
          # @return [Date, nil]
          def date_of(text)
            return unless text

            Date.parse(text.to_s)
          rescue ArgumentError, TypeError
            nil
          end

          # Group the e-book entries by base designation and pick the edition
          # that represents each: a current (现行) edition beats a superseded
          # one, then the newest edition year, then the latest publication date.
          #
          # @param entries [Array<Ebook::Entry>]
          # @return [Hash{String => Array(Hash, Ebook::Entry)}]
          def select_entries(entries)
            groups = Hash.new { |hash, key| hash[key] = [] }
            entries.each do |entry|
              next if draft_entry?(entry)

              parsed = parse_ebook_code(entry)
              next unless parsed

              groups[parsed[:base]] << [parsed, entry]
            end
            groups.transform_values { |list| list.max_by { |parsed, entry| selection_key(parsed, entry) } }
          end

          # @param parsed [Hash]
          # @param entry [Ebook::Entry]
          # @return [Array]
          def selection_key(parsed, entry)
            current = entry.status == "现行" ? 1 : 0
            [current, parsed[:edition_year].to_i, entry.published.to_s, entry.book_id.to_i]
          end

          # @param entry [Ebook::Entry]
          # @return [Boolean]
          def draft_entry?(entry)
            DRAFT_RE.match?(entry.code.to_s) || DRAFT_RE.match?(entry.title.to_s)
          end

          # Read the printed 编号 of an e-book entry: the base designation, the
          # edition note (when the entry has one, e.g. "2018年版") and the title.
          #
          # @param entry [Ebook::Entry]
          # @return [Hash, nil] {base:, printed:, title:, edition_year:}
          def parse_ebook_code(entry)
            match = CODE_RE.match(entry.code.to_s.strip)
            return unless match

            prefix, number, year, note = match.captures
            base = "#{prefix} #{number}-#{expand_year(year)}"
            return unless ENGINEERING_RE.match?(base)

            title_note = edition_note_of(entry.title)
            printed_note = note || title_note
            printed = printed_note.to_s.strip.empty? ? base : "#{base}（#{normalize_note(printed_note)}）"
            {
              base: base,
              printed: printed,
              title: clean_title(entry.title),
              edition_year: printed_note.to_s[/\d{4}/],
            }
          end

          # @param year [String]
          # @return [String] a four-digit year (two-digit years are 19xx unless < 50)
          def expand_year(year)
            return year if year.length == 4

            value = year.to_i
            (value >= 50 ? 1900 + value : 2000 + value).to_s
          end

          # @param note [String]
          # @return [String]
          def normalize_note(note)
            text = note.to_s.strip
            text.match?(/\A\d{4}\z/) ? "#{text}年版" : text
          end

          # The title without the site's edition-note suffix ("(2018年版)").
          #
          # @param title [String]
          # @return [String]
          def clean_title(title)
            text = title.to_s.strip
            text.sub(/[（(]\d{4}年?[）)][（(]英文版[）)]\z/, "").strip
            note = edition_note_of(text)
            note ? text[0...(text.length - note.length - 2)].rstrip : text
          end

          # A trailing edition-note bracket ending in 版 ("(2018年版)"), read
          # by index: a bracket regexp is polynomial on a run of "(".
          #
          # @param text [String]
          # @return [String, nil] the note without its brackets
          def edition_note_of(text)
            string = text.to_s.strip
            return unless string.end_with?("）", ")")

            open = [string.rindex("（"), string.rindex("(")].compact.max
            return unless open

            note = string[(open + 1)...-1]
            return if note.empty? || note.include?("（") || note.include?("(")

            note if note.end_with?("版")
          end

          # Choose the announcement a record should cite: the notice announcing
          # this edition (same publication date), else the 局部修订 notice of
          # the edition year, else the 发布 notice of the same title, else the
          # latest notice of the designation.
          #
          # @param parsed [Hash, nil]
          # @param entry [Ebook::Entry, nil]
          # @param announcements [Array<Mohurd::Announcement>]
          # @return [Mohurd::Announcement, nil]
          def pick_announcement(parsed, entry, announcements)
            return if announcements.empty?

            if parsed
              date = entry&.published
              exact = announcements.find { |a| date && a.published == date }
              return exact if exact

              year = parsed[:edition_year]
              if year
                revision = announcements.find { |a| a.revision && a.published.to_s.start_with?(year) }
                return revision if revision
              end

              name = parsed[:title].to_s.gsub(/[[:space:]]+/, "")
              named = announcements.find do |a|
                !a.revision && a.name.to_s.gsub(/[[:space:]]+/, "") == name
              end
              return named if named

              publishing = announcements.find { |a| !a.revision }
              return publishing if publishing
            end
            announcements.max_by { |a| a.published.to_s }
          end

          # @param docid [Pubid::Gb::Identifier]
          # @param base [String]
          # @param parsed [Hash, nil]
          # @param entry [Ebook::Entry, nil]
          # @param ann [Mohurd::Announcement, nil]
          # @return [Record]
          def build_record(docid, base, parsed, entry, ann)
            published = entry&.published || ann&.published
            Record.new(
              docid: docid,
              printed: parsed ? parsed[:printed] : base,
              title: ann&.name.to_s.empty? ? parsed&.fetch(:title, "") : ann.name,
              published: published,
              implemented: entry&.implemented || ann&.implemented,
              abolished: entry&.abolished,
              status: STATUS_STAGES[entry&.status],
              publisher: publisher_for(ann&.issuer, published),
              source: ann&.url || entry&.url,
            )
          end

          # The approving ministry: the announcement's own issuer first, else
          # the ministry in office at the publication date (建设部 until 2008,
          # 住房和城乡建设部 from 2008).
          #
          # @param issuer [String, nil]
          # @param published [String, nil]
          # @return [Array<String>] [zh, en]
          def publisher_for(issuer, published)
            text = issuer.to_s
            return PUBLISHERS[:mohurd] if text.include?("住房和城乡建设部") || text.include?("住房城乡建设部")
            return PUBLISHERS[:moc] if text.include?("建设部")
            return PUBLISHERS[:mohurd] if published.to_s[0, 4].to_i >= MINISTRY_RENAMED_YEAR

            PUBLISHERS[:moc]
          end

          # The Relaton item for one record (fetched stays nil: an unchanged
          # record is byte-identical).
          #
          # @param record [Record]
          # @return [Relaton::Gb::ItemData]
          def build_item(record)
            docid = record.docid
            docids = [Relaton::Gb::Docidentifier.new(content: docid.to_s, type: "Chinese Standard", primary: true)]
            if record.printed && record.printed != docid.to_s
              docids << Relaton::Gb::Docidentifier.new(content: record.printed, type: "Chinese Standard")
            end

            mandate = { "T" => "recommended", "Z" => "guidelines" }.fetch(docid.mandate, "mandatory")
            Relaton::Gb::ItemData.new(
              type: "standard",
              docidentifier: docids,
              title: Relaton::Bib::Title.from_string(record.title, "zh", "Hans"),
              contributor: contributor_of(record.publisher),
              date: dates_of(record),
              status: status_of(record),
              source: [Relaton::Bib::Uri.new(type: "src", content: record.source)],
              language: ["zh"],
              script: ["Hans"],
              ext: ext_of(record, docid, mandate),
            )
          end

          # @param record [Record]
          # @param docid [Pubid::Gb::Identifier]
          # @param mandate [String]
          # @return [Relaton::Gb::Ext]
          def ext_of(record, docid, mandate)
            Relaton::Gb::Ext.new(
              doctype: Relaton::Gb::Doctype.new(content: "standard"),
              gbtype: Relaton::Gb::GbType.new(scope: "national", prefix: "GB_national",
                                              mandate: mandate,
                                              topic: "engineering-and-construction"),
              flavor: "gb",
              structuredidentifier: Relaton::Gb::StructuredIdentifier.new(
                type: "Chinese Standard",
                project_number: Relaton::Gb::ProjectNumber.new(origyr: docid.year, content: docid.to_s),
              ),
              plannumber: docid.exclude(:year).to_s,
            )
          end

          # @param record [Record]
          # @return [Relaton::Bib::Status, nil]
          def status_of(record)
            return unless record.status

            Relaton::Bib::Status.new(stage: Relaton::Bib::Status::Stage.new(content: record.status))
          end

          # @param record [Record]
          # @return [Array<Relaton::Bib::Date>]
          def dates_of(record)
            dates = []
            dates << Relaton::Bib::Date.new(type: "published", at: record.published) if record.published
            dates << Relaton::Bib::Date.new(type: "implemented", at: record.implemented) if record.implemented
            dates << Relaton::Bib::Date.new(type: "obsoleted", at: record.abolished) if record.abolished
            dates
          end

          # @param publisher [Array<String>, nil] [zh, en]
          # @return [Array<Relaton::Bib::Contributor>]
          def contributor_of(publisher)
            return [] unless publisher

            names = publisher.filter_map.with_index do |content, i|
              next if content.to_s.empty?

              Relaton::Bib::TypedLocalizedString.new(language: i.zero? ? "zh" : "en",
                                                     content: content)
            end
            org = Relaton::Bib::Organization.new(name: names)
            role = Relaton::Bib::Contributor::Role.new(type: "publisher")
            [Relaton::Bib::Contributor.new(organization: org, role: [role])]
          end
        end
      end
    end
  end
end

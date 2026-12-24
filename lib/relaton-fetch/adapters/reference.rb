# frozen_string_literal: true

require "date"
require "yaml"

module Relaton
  module Fetch
    module Adapters
      #
      # The pipeline's own adapter, and the worked example of the shape: it
      # enumerates from a local rows file and reads each record from disk, so
      # the specs exercise the whole pipeline — the store, pruning, tombstones,
      # the index and its manifest, telemetry — with no network and no
      # clock-dependent behaviour.
      #
      # It is **spec-only** (`spec_only true`): `relaton-fetch list` hides it
      # unless `--all` is given, because no `relaton-data-reference`
      # repository exists. Real adapters have their own file here, and each is
      # documented in `docs/adapters/<flavor>.md`.
      #
      # The fixture layout it reads (`--fixture PATH`, the adapter's one extra
      # option):
      #
      #   rows.yml              the catalogue: one row per record
      #     - id: ISO 9001:2015            the printed designation
      #       url: https://example.org/…   where the record came from
      #       updated_at: 2026-01-02       what `--since` filters on
      #       file: iso-9001-2015.yaml     the record fixture to read
      #   records/<file>        the record, as the flavor's model writes it
      #
      # A row may instead carry `fail: <message>`: its fetch raises
      # {UpstreamChanged}, which is how the specs cover "a failing record is
      # counted and reported, never fatal".
      #
      class Reference < Adapter
        dataset "reference"
        pubid_flavor :Iso
        item_class Relaton::Iso::Item
        display "Reference (spec fixture)"
        source_url "https://example.invalid/relaton-fetch/reference"
        default_prefix "ISO"
        index_name "index-v2"
        derives_v1 true
        prune :guard
        tombstones true
        spec_only true
        extra_options({
          "fixture" => {
            type: :string,
            desc: "path to the rows fixture this adapter enumerates",
          },
        })

        # @param ctx [Context]
        # @return [Array<Record>]
        def enumerate(ctx)
          path = ctx.options.extra[:fixture] || ctx.options.extra["fixture"]
          raise Errors::Error, "the reference adapter needs --fixture PATH" unless path

          rows = YAML.safe_load_file(File.expand_path(path.to_s), permitted_classes: [Date])
          Array(rows["rows"] || rows).map { |row| record_for(row, File.dirname(File.expand_path(path.to_s))) }
        end

        # @param record [Record]
        # @param ctx [Context]
        # @return [Document]
        def fetch(record, ctx)
          payload = record.raw
          raise Errors::UpstreamChanged, payload["fail"] if payload["fail"]

          item = self.class.resolved_item_class.from_yaml(
            File.read(payload["path"], encoding: "UTF-8"),
          )
          # A fetched record carries the date it was fetched, which is what
          # `--resume` and the unchanged-record check read. The fixture's own
          # date is the date it was generated, so it is stamped here the way a
          # live adapter's scraper stamps what it just read.
          item.fetched = Date.today.to_s
          Document.new(
            item: item,
            fetched_at: Date.today,
            source_url: record.url,
            provenance: { "record_id" => record.printed_id, "fixture" => payload["path"] },
          )
        end

        private

        def record_for(row, base)
          file = row["file"]
          Record.new(
            id: row["id"],
            url: row["url"],
            updated_at: row["updated_at"],
            checksum: row["checksum"],
            raw: {
              "path" => file && File.expand_path(file, File.join(base, "records")),
              "fail" => row["fail"],
            },
          )
        end
      end
    end
  end
end

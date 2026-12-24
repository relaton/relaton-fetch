# frozen_string_literal: true

require "date"

module Relaton
  module Fetch
    #
    # One catalogue row: what an adapter's `enumerate` yields and what its
    # `fetch` turns into a {Document}. A plain value object — a row carries no
    # behaviour of its own, so it is a Struct and not a class with a
    # constructor contract (see CLAUDE.md).
    #
    #   Relaton::Fetch::Record.new(
    #     id: "EN 13306:2017",
    #     url: "https://standards.cencenelec.eu/ords/f?p=...:42666",
    #     updated_at: Date.new(2017, 5, 1),
    #     raw: { "FSP_PROJECT_ID" => "42666" },
    #   )
    #
    # `id` is the *printed* designation exactly as the catalogue spells it —
    # the string that becomes the record's primary docidentifier, the file
    # name's source and the index row's key. `raw` is the adapter's own
    # payload (a Hash, a parsed page, a hit object): the pipeline never looks
    # inside it, so an adapter can carry whatever its `fetch` needs without a
    # second enumeration pass.
    #
    Record = Struct.new(:id, :url, :updated_at, :checksum, :raw, keyword_init: true) do
      # @return [String] the printed designation (`id`, under the name the
      #   pipeline's specs and reports use)
      def printed_id
        id
      end

      # A record is enumerable only with a designation: a row without one has
      # no file name, no docidentifier and no index row.
      #
      # @return [Boolean]
      def valid?
        !id.to_s.strip.empty?
      end

      # @param date [Date, nil] when given, the record is stale unless its
      #   own `updated_at` is on or after that date. A record with no
      #   `updated_at` is never filtered out (an absent date is "unknown",
      #   not "old").
      # @return [Boolean]
      def updated_since?(date)
        return true unless date
        return true unless updated_at

        Date.parse(updated_at.to_s) >= date
      rescue ArgumentError, TypeError
        true
      end

      def to_s
        id.to_s
      end
    end
  end
end

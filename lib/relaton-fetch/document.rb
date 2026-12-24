# frozen_string_literal: true

require "date"

module Relaton
  module Fetch
    #
    # What an adapter's `fetch` answers with: the built item plus everything
    # the run knows about where it came from. A plain value object.
    #
    #   Relaton::Fetch::Document.new(
    #     item: Relaton::Cen::Item.from_yaml(yaml),
    #     file_name: "en-13306-2017",
    #     fetched_at: Date.today,
    #     source_url: "https://standards.cencenelec.eu/...",
    #     provenance: { "record_id" => "EN 13306:2017", "run_id" => "42" },
    #   )
    #
    # `file_name` is the base name without extension: the Store adds
    # `.yaml`, so one name cannot be spelled two ways across the corpus.
    # `item` is a flavor Item instance (`Relaton::Cen::Item`,
    # `Relaton::Iso::Item`, …) — the object the adapter's `validate`
    # round-trips and the Store serializes.
    #
    Document = Struct.new(:item, :file_name, :fetched_at, :source_url,
                          :provenance, keyword_init: true) do
      # The record's primary docidentifier, or its only one, or nil.
      #
      # @return [Relaton::Bib::Docidentifier, nil]
      def primary_docid
        return nil unless item.respond_to?(:docidentifier)

        item.docidentifier.find(&:primary) || item.docidentifier.first
      end

      # The printed designation this document claims — the index row's key.
      #
      # @return [String, nil]
      def printed_id
        docid = primary_docid
        docid&.content&.to_s
      end

      # @return [String] "<file_name>.yaml"
      def file
        "#{file_name}.yaml"
      end
    end
  end
end

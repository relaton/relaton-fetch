# frozen_string_literal: true

require "json"
require "time"

module Relaton
  module Fetch
    #
    # What the data-repository contract calls crawl provenance: one object per
    # crawl, written to `provenance.json` in the output repository root and
    # committed with the data. It answers "which revision produced this corpus,
    # when, and by which run" without a per-flavor mechanism
    # (docs/data-repository-format.adoc, "Crawl provenance and tombstones").
    #
    # A plain value object: the fields are the published schema, so they are
    # named here and nowhere else.
    #
    Provenance = Struct.new(
      :repository, :workflow, :run_id, :run_attempt, :source_revision,
      :crawler, :crawled_at,
      keyword_init: true,
    ) do
      # @return [Provenance] the crawl's provenance, read from the context
      def self.from_context(ctx)
        new(
          repository: ctx.repository,
          workflow: ctx.workflow,
          run_id: ctx.run_id,
          run_attempt: ctx.run_attempt,
          source_revision: ctx.source_revision,
          crawler: ctx.command,
          crawled_at: Time.now.utc.iso8601,
        )
      end

      #
      # Write `provenance.json`. Keys are the published schema's, in its order.
      #
      # @param path [String]
      # @return [String] the path written
      #
      def write(path)
        File.write(path, JSON.pretty_generate(to_h.transform_keys(&:to_s)) + "\n")
        path
      end
    end
  end
end

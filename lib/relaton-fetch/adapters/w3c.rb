# frozen_string_literal: true

module Relaton
  module Fetch
    module Adapters
      #
      # W3C — the World Wide Web Consortium's publications, as
      # `relaton-data-w3c` publishes them.
      #
      # A **wrapped** dataset: the flavor's own fetcher does the whole crawl (it
      # pages api.w3.org's specifications index, fans every specification and its
      # version history out over a bounded worker pool, and writes `data/` plus
      # the pubid `index-v2` itself). This adapter declares what the dataset is,
      # hands the fetcher today's options, identifies and paces the crawl, and
      # derives the legacy index.
      #
      # What `crawler.rb` does today, kept exactly:
      #
      #   FileUtils.rm Dir.glob("index-v*.{yaml,zip}")
      #   ConfigureCrawl.apply                      # three ENV defaults
      #   Relaton::W3c::DataFetcher.fetch
      #   IndexV1.write                            # derive_index_v1.rb
      #
      # The index wipe is gone by design: the pipeline rebuilds both indexes from
      # what the run produced. The ENV defaults are {#prepare}'s (and
      # {#after_crawl} restores what it replaced), and the derivation is
      # {#derive_v1_rows}. See docs/adapters/w3c.md.
      #
      class W3c < Adapter
        dataset "w3c"
        mode :passthrough
        # The fetcher takes no source name (`fetch(_source = nil)`); this is the
        # pipeline's name for the one bulk source it crawls — the specifications
        # index at api.w3.org.
        sources "w3c"
        pubid_flavor :W3c
        item_class Relaton::W3c::Item
        display "W3C"
        source_url "https://api.w3.org/specifications"
        default_prefix "W3C"
        index_name "index-v2"
        # Released relaton v2 consumers still read `index-v1.zip` from this
        # repository, so the run derives it from the `index-v2` it just built.
        derives_v1 true
        prune :guard

        # How many workers the fetcher runs, one fewer than its own default: a
        # bigger pool bursts the per-spec version-history requests fast enough to
        # trip api.w3.org's rate limiter, and a ban is not recoverable within a
        # run.
        CONCURRENCY = "3"

        # The gap the fetcher's own pacer leaves between requests.
        GAP = "0.15"

        # The environment variables the fetcher reads per crawl, and the default
        # each one gets. All three are `relaton`'s own; an operator who sets one
        # keeps their value.
        #
        # The User-Agent names the crawl because W3C asks API consumers to
        # identify themselves, so it can tell traffic sources apart and reach an
        # operator instead of throttling silently. `w3c_api` otherwise sends only
        # its own name, which identifies the gem and not the crawl running it;
        # the gem default is kept as the suffix, the pattern
        # `W3cApi::Hal.configure_user_agent` documents.
        #
        # @return [Hash{String => String}]
        def self.env_defaults
          require "w3c_api/hal"

          {
            W3cApi::Hal::USER_AGENT_ENV_VAR =>
              "relaton-data-w3c/crawler (+https://github.com/relaton/relaton-data-w3c) " \
              "#{W3cApi::Hal::DEFAULT_USER_AGENT}",
            "RELATON_W3C_FETCH_CONCURRENCY" => CONCURRENCY,
            "RELATON_W3C_GAP" => GAP,
          }.freeze
        end

        # @param record [Record] the synthetic record of one declared source
        # @param ctx [Context]
        # @return [Object] whatever the flavor's fetcher answers
        def fetch(record, ctx)
          # `relaton` lazy-loads a flavor's fetcher: its processor requires the
          # file inside `fetch_data`, so nothing has loaded it by the time a
          # crawl gets here — and `relaton-fetch list`, which reads every
          # adapter's declarations, must not load ten crawlers to do it.
          require "relaton/w3c/data_fetcher"

          Relaton::W3c::DataFetcher.fetch(record.raw["source"], **ctx.fetch_opts)
        end

        #
        # Identify and pace the crawl, exactly as the repository's
        # `configure_crawl.rb` does: fill in every unset knob, leaving the ones
        # an operator already set alone.
        #
        # api.w3.org is fronted by Cloudflare, whose rate limiting is bimodal — a
        # crawl either never trips it or trips it and stays banned for the rest of
        # the run — so these three values are the difference between a completed
        # crawl and a `CrawlIncompleteError`. They are process-wide environment
        # variables because that is what the flavor's fetcher reads; what this
        # method replaced is written back by {#after_crawl}, so a second crawl in
        # the same process (or a spec) starts from the environment it was given.
        #
        # @param ctx [Context]
        # @return [void]
        #
        def prepare(ctx)
          @replaced_env = {}
          self.class.env_defaults.each do |name, value|
            next unless ENV[name].to_s.strip.empty?

            @replaced_env[name] = ENV[name]
            ENV[name] = value
          end
          return if @replaced_env.empty?

          ctx.logger.info { "crawl policy: #{@replaced_env.keys.join(', ')} set to their defaults" }
        end

        #
        # Restore the environment {#prepare} changed. A crawl leaves no process
        # state behind: the fetcher's knobs belong to the run, not to the host.
        #
        # @param ctx [Context]
        # @return [void]
        #
        def after_crawl(ctx)
          (@replaced_env || {}).each do |name, value|
            value.nil? ? ENV.delete(name) : ENV[name] = value
          end
          @replaced_env = {}
        end

        #
        # The legacy rows, one per `index-v2` row the run just wrote.
        #
        # `index-v1` is **derived, never crawled**: `Relaton::W3c::PubId` and
        # `Pubid::W3c` decompose a reference differently (PubId splits `year`
        # from `date` and keeps a `/`-suffix in `suff`, where pubid folds both
        # into the slug — 44 rows of the published corpus depend on it), so the
        # pubid is rendered without its publisher and re-parsed by `PubId`, which
        # restores the v1 shape.
        #
        # Answering `nil` **declines**: nothing is written and a committed
        # `index-v1.yaml` is left untouched. That is the repository's own guard —
        # deriving from no v2 index would replace the published file with `--- []`
        # — and it is what keeps a run correct against a flavor fetcher that
        # writes no v2 index of its own.
        #
        # @param ctx [Context]
        # @return [Array<Array(Hash, String)>, nil] nil when there is no v2
        #   index to derive from
        #
        def derive_v1_rows(ctx)
          rows = structured_index_rows(ctx)
          return nil if rows.empty?

          rows.map { |row| [legacy_row_id(row[:id]), row[:file]] }
        end

        #
        # The `index-v1` row id of one `index-v2` identifier.
        #
        # @param pubid [Pubid::W3c::Identifier] an `index-v2` row identifier
        # @return [Hash] the `index-v1` row id (`code`, `stage`, `type`, `year`,
        #   `date`, `suff` — whichever parts the reference carries)
        #
        def legacy_row_id(pubid)
          # `PubId` is not loaded by the fetcher's own file: it is retained
          # public upstream only for this derivation.
          require "relaton/w3c/pubid"

          Relaton::W3c::PubId.parse(pubid.to_s(with_publisher: false)).to_hash
        end

        #
        # The legacy row a printed designation derives to — what the shared
        # examples check the published `index-v1` against.
        #
        # @param printed [String] a record's primary docidentifier
        # @return [Hash] the `index-v1` row id
        #
        def legacy_row_id_for(printed)
          legacy_row_id(self.class.pubid_class.parse(printed.to_s))
        end
      end
    end
  end
end

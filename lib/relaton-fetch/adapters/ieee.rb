# frozen_string_literal: true

require "fileutils"
require "open3"

module Relaton
  module Fetch
    module Adapters
      #
      # IEEE — the Institute of Electrical and Electronics Engineers' standards,
      # as `relaton-data-ieee` publishes them (about 12,800 records at the 2026-12
      # census), converted from the **private** `ietf-tools/ieee-rawbib`
      # repository: one raw XML (or a zip of them) per document.
      #
      # A **wrapped** dataset over a private clone. `Relaton::Ieee::DataFetcher`
      # reads the checkout (`ieee-rawbib/**/*.{xml,zip}`) and writes `data/`;
      # the flavor's own `build_index` wrote `index-v2.yaml` afterwards, which is
      # the pipeline's index build here. This adapter declares what the dataset
      # is, obtains the checkout with the token the workflow passes, and owns the
      # two guards the repository's `crawler.rb` wraps the fetch in.
      #
      # What `crawler.rb` does today, kept exactly:
      #
      #   token = ARGV.last.to_s
      #   abort "…" unless token.match?(TOKEN)                       # /\A(?:gh[pousr]_|github_pat_)\w+\z/
      #   output, status = Open3.capture2e("git", "clone", "--depth", "1", "--quiet",
      #                                     "https://oauth2:#{token}@github.com/ietf-tools/ieee-rawbib.git",
      #                                     "ieee-rawbib")
      #   $stderr.print output.gsub(token, "***")                    # git prints the URL it failed on
      #   FileUtils.rm_rf("data") ; FileUtils.rm(Dir.glob("index*")) # only once the source is present
      #   Relaton::Ieee::DataFetcher.fetch
      #   abort "…" if Dir["data/*.yaml"].empty?
      #   Relaton::Ieee::DataFetcher.build_index(dir: "data", index_file: "index-v2.yaml")
      #   ensure FileUtils.rm_rf("ieee-rawbib") if cloned
      #
      # The token is the `TOKEN` positional — shaped, so a word that is not a PAT
      # is nobody's (the repository's regex check, as a declaration) — and
      # `secret: true`, so it is masked out of everything the context writes,
      # git's own output included. The clone is {#prepare}'s (and `data/` is
      # emptied only once it succeeded); the empty-corpus abort is
      # {#validate_corpus}; the checkout is removed as soon as the fetch has read
      # it, which is the crawler's `ensure`; the build_index is the pipeline's.
      # See docs/adapters/ieee.md.
      #
      class Ieee < Adapter
        dataset "ieee"
        mode :passthrough
        # The fetcher takes no source name (`fetch(_source = nil)` — it reads the
        # checkout); this is the pipeline's name for the one bulk source it
        # crawls, and the checkout's own name.
        sources "ieee-rawbib"
        pubid_flavor :Ieee
        item_class Relaton::Ieee::Item
        display "IEEE"
        source_url "https://github.com/ietf-tools/ieee-rawbib"
        default_prefix "IEEE"
        index_name "index-v2"
        # `index-v1` is not built: the v2 reader reads `index-v2` from this
        # branch, and the repository commits no legacy index.
        derives_v1 false
        # The repository's producer never deletes per record: `prepare` empties
        # `data/` wholesale before the fetch ({#prepare}) and `crawler.rb` calls
        # `fetch` with no `prune:`.
        prune :none
        # A PAT that can read the private dataset, shaped the way the repository
        # checked it: a word that is not one is never the token, so a dispatch
        # whose `args` carries something else does not start a clone with it.
        positional "TOKEN",
                   desc: "a GitHub PAT that can read ietf-tools/ieee-rawbib (IEEE_RAWBIB_TOKEN)",
                   secret: true,
                   match: /\A(?:gh[pousr]_|github_pat_)\w+\z/

        # The private dataset and its checkout, in the output root.
        SOURCE_URL = "https://github.com/ietf-tools/ieee-rawbib.git".freeze
        CHECKOUT = "ieee-rawbib".freeze

        # How a clone authenticates against GitHub over HTTPS.
        AUTHENTICATED = "https://oauth2:%s@".freeze

        #
        # Obtain the checkout, then empty `data/`.
        #
        # A checkout already in the output root — a clone, a symlink to one — is
        # used as it is, and nothing is cloned: that is how a local run reads a
        # private dataset without a token. Otherwise the `TOKEN` positional
        # clones it, and the clone **fails the crawl** when it fails.
        #
        # The order is the point: `data/` is deleted only once the source is
        # present, because a failed clone followed by the wipe would commit the
        # deletion of every document. The bare `rm index*` the repository ran
        # beside it is gone by design — it would have deleted any `index*.rb`
        # next to the crawler (relaton-data-bipm hit that bug), and the pipeline
        # rewrites the index files it publishes from scratch.
        #
        # @param ctx [Context]
        # @return [void]
        # @raise [Errors::ValidationError] no token, or one that is not a PAT
        # @raise [Errors::Error] the clone failed
        #
        def prepare(ctx)
          return if ctx.options.dry_run

          clone_source(ctx) unless checkout?(ctx)
          FileUtils.rm_rf(ctx.store.dir)
        end

        #
        # Convert the checkout into records.
        #
        # The fetcher globs `ieee-rawbib/` and writes `data/` relative to the
        # working directory, as the repository's own crawler runs from the
        # repository root — so the call is made from the output root, whatever
        # directory the crawl was started in. The checkout is removed as soon as
        # the fetch has read it (`ensure`): a clone the crawl made is not part of
        # the repository, and leaving it behind would put a private dataset in
        # the working tree of a public one.
        #
        # @param record [Record] the synthetic record of the one declared source
        # @param ctx [Context]
        # @return [Object] whatever the flavor's fetcher answers
        #
        def fetch(record, ctx)
          # `relaton` lazy-loads a flavor's fetcher: its processor requires the
          # file inside `fetch_data`, so nothing has loaded it by the time a
          # crawl gets here — and `relaton-fetch list`, which reads every
          # adapter's declarations, must not load ten crawlers to do it.
          require "relaton/ieee/data_fetcher"

          Dir.chdir(ctx.output_dir) do
            begin
              # The fetcher ignores its source argument (it reads the checkout);
              # the declared source is handed over anyway, as the one bulk
              # source this run crawled.
              Relaton::Ieee::DataFetcher.fetch(record.raw["source"], **ctx.fetch_opts)
            ensure
              remove_checkout(ctx)
            end
          end
        end

        #
        # A source with no usable file gives an empty `data/`: fail the job, so
        # that the shared workflow does not commit the deletion of every
        # document.
        #
        # @param ctx [Context]
        # @return [void]
        # @raise [Errors::ValidationError] the checkout produced no record
        #
        def validate_corpus(ctx)
          return unless ctx.store.paths.empty?

          raise Errors::ValidationError.new(
            "#{CHECKOUT} gave no documents", field: :corpus,
          )
        end

        #
        # The index key of a record, under the fetcher's own acceptance test:
        # a designation that will not parse, or whose structured id does not
        # round-trip through the index's own serialization, is left out rather
        # than allowed to break the all-pubid index the consumer deserializes
        # and number-sorts (`Relaton::Ieee::DataFetcher.build_index`). Raising
        # here is how the pipeline's builder "skips and lists" it.
        #
        # @param printed [String] a record's primary docidentifier
        # @return [Pubid::Ieee::Identifier]
        # @raise [Errors::ValidationError] the designation does not round-trip
        #
        def parse_pubid(printed)
          pubid = super
          return pubid unless pubid

          hash = pubid.to_hash
          return pubid if self.class.pubid_class.from_hash(hash).to_hash == hash

          raise Errors::ValidationError.new("#{printed}: does not round-trip through #{self.class.pubid_class}",
                                            field: :pubid)
        end

        private

        # @param ctx [Context]
        # @return [Boolean] whether the output root already holds the checkout
        def checkout?(ctx)
          path = File.join(ctx.output_dir, CHECKOUT)
          File.symlink?(path) || File.exist?(path)
        end

        #
        # Clone the private dataset into the output root, one commit deep (the
        # fetch reads only the files of the checkout).
        #
        # The token travels in the URL, which git prints when it fails — so the
        # command is never logged with it (the public URL is), and git's own
        # output goes through {Context#mask} before it reaches the log.
        #
        # @param ctx [Context]
        # @return [void]
        # @raise [Errors::ValidationError] no token, or one that is not a PAT
        # @raise [Errors::Error] the clone failed
        #
        def clone_source(ctx)
          token = ctx.positional("TOKEN").to_s
          unless token.match?(self.class.settings[:positionals].first[:match])
            raise Errors::ValidationError.new(
              "no #{CHECKOUT} token: the TOKEN argument is missing or is not a " \
              "GitHub PAT (secret IEEE_RAWBIB_TOKEN)",
              field: :token,
            )
          end

          ctx.logger.info { "cloning #{SOURCE_URL} into #{CHECKOUT}/" }
          output, status = Open3.capture2e(
            "git", "clone", "--depth", "1", "--quiet", authenticated_url(token), CHECKOUT,
            chdir: ctx.output_dir,
          )
          ctx.logger.info { ctx.mask(output) } unless output.to_s.empty?
          unless status.success?
            # only git can have made it: it did not exist before
            FileUtils.rm_rf(File.join(ctx.output_dir, CHECKOUT))
            raise Errors::Error, "cannot clone #{SOURCE_URL} (#{status.exitstatus})"
          end
          @cloned = true
        end

        # The clone URL: the public URL, with the token as the HTTPS credential
        # — only where the URL is HTTPS (a spec's local repository path is used
        # as it is).
        #
        # @param token [String]
        # @return [String]
        def authenticated_url(token)
          return SOURCE_URL unless SOURCE_URL.start_with?("https://")

          SOURCE_URL.sub("https://", format(AUTHENTICATED, token))
        end

        # The crawler's `ensure`: remove what this run cloned. A checkout that
        # was already there — a local run's — is left alone.
        #
        # @param ctx [Context]
        # @return [void]
        def remove_checkout(ctx)
          return unless @cloned

          FileUtils.rm_rf(File.join(ctx.output_dir, CHECKOUT))
          @cloned = false
        end
      end
    end
  end
end

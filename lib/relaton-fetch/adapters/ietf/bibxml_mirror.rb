# frozen_string_literal: true

module Relaton
  module Fetch
    module Adapters
      class Ietf
        #
        # The IETF drafts mirror, shared by the two datasets that read it.
        #
        # `rsync.ietf.org::bibxml-ids` holds the Internet-Draft reference files —
        # about 167k of them — and `Relaton::Ietf::DataFetcher` reads them from a
        # `bibxml-ids/` directory **relative to the working directory**, doing no
        # fetching of its own. Both datasets of that flavor which crawl the drafts
        # (`ietf`, `ids`) sync it first, and both fail the crawl when the sync fails:
        # without the mirror the drafts fetch reads an empty directory and silently
        # produces no drafts — a corpus half short, published as a whole one.
        #
        # It lives under the `ietf` adapter's namespace because it is the flavor's
        # mirror, not one dataset's: `Adapters::Ids` syncs it through here too.
        #
        module BibxmlMirror
          # The rsync module the mirror is published from.
          SOURCE = "rsync.ietf.org::bibxml-ids".freeze

          # Where the fetcher globs the reference files, relative to the output root.
          DIRECTORY = "bibxml-ids".freeze

          # `-a` archive, `-v` verbose, `-c` checksum, `-i` itemize, `-z` compress,
          # `-x` one filesystem, `-L` resolve symlinks: the flags the repositories'
          # own `crawler.rb` passes.
          FLAGS = %w[-avcizxL].freeze

          module_function

          #
          # Sync the mirror into the output root.
          #
          # @param ctx [Context]
          # @return [void]
          # @raise [Errors::Error] the sync failed
          #
          def sync(ctx)
            ctx.logger.info { "syncing #{SOURCE} -> #{DIRECTORY}/" }
            ctx.run_subprocess(["rsync", *FLAGS, SOURCE, "./#{DIRECTORY}"])
          end

          # @param ctx [Context]
          # @return [String] the mirror's path inside the output root
          def path(ctx)
            File.join(ctx.output_dir, DIRECTORY)
          end
        end
      end
    end
  end
end

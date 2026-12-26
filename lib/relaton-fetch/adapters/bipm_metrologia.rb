# frozen_string_literal: true

require "digest"
require "fileutils"
require "rubygems/package"
require "stringio"
require "zlib"
require "zip"

module Relaton
  module Fetch
    module Adapters
      #
      # BIPM Metrologia raw data — the JATS XML archive BIPM publishes for the
      # Metrologia journal (relaton/rawdata-bipm-metrologia, **private**): the
      # raw bibliographic input the `bipm` dataset's Metrologia parser reads.
      #
      # This is **not a Relaton dataset**: no pubid flavor, no flavor model,
      # no index, no record. The repository is an extractor — it downloads
      # `iopp.tgz`, checks it against `iopp.md5` and unpacks the per-content
      # archive of nested zips into `data/<content>/…` (raw XML, not YAML), one
      # content snapshot at a time: the archive is a **rolling window**, and a
      # snapshot that dropped out of it is history, not a deletion (see
      # {#extract}). `Relaton::Fetch` hosts it for the **provenance, report and
      # stage-file** the pipeline writes around any bulk unit, and for its
      # HTTP agent (pacing, retries, redirects).
      #
      # What `crawler.rb` does today, kept exactly:
      #
      #   expected = URI('…/iopp.md5').read.split(' ').first
      #   keep a local iopp.tgz whose MD5 matches; drop one that does not
      #   else download iopp.tgz; abort if its MD5 does not match
      #   for each *.zip member of the tar: wipe data/<zip basename>/ and unzip into it
      #
      # The adapter declares no `sources` (the instance-API shape: one bulk
      # unit, {#fetch}) and no index. The archive is kept in the output root
      # (the repository gitignores it as `/iopp.tgz`) and reused when its MD5
      # still matches. See docs/adapters/bipm-metrologia.md.
      #
      class BipmMetrologia < Adapter
        # The repository is `relaton/rawdata-bipm-metrologia`, not
        # `relaton-data-*`: the shared crawler workflow derives its dataset from
        # the repository name, so `repo_slug` makes that word resolve to this
        # adapter and its scheduled run needs no `dataset` input
        # (relaton/support#128).
        dataset "bipm-metrologia"
        repo_slug "rawdata-bipm-metrologia"
        mode :passthrough
        display "BIPM Metrologia (raw)"
        source_url "https://metrologia.bipm.org/download/iopp.tgz"
        # The extractor replaces `data/` itself; the pipeline never prunes.
        prune :none
        # No pubid flavor, no item_class, no index_name, no derives_v1: the
        # files are raw XML, not Relaton records.

        ARCHIVE_URL = "https://metrologia.bipm.org/download/iopp.tgz".freeze
        CHECKSUM_URL = "https://metrologia.bipm.org/download/iopp.md5".freeze

        # The downloaded archive's name, in the output root (gitignored there,
        # as in the repository).
        ARCHIVE = "iopp.tgz".freeze

        #
        # The bulk unit: verify or download the archive, then extract it.
        #
        # The download and the MD5 check come **before** `data/` is touched: a
        # failed download must never leave the tree touched. Each snapshot the
        # archive carries is then rewritten wholesale (see {#extract}).
        #
        # @param _record [Record] the one synthetic record of the bulk crawl
        # @param ctx [Context]
        # @return [Integer] how many files were extracted
        #
        def fetch(_record, ctx)
          archive = ctx.stage_path(ARCHIVE)
          expected = expected_md5(ctx)
          obtain_archive(ctx, archive, expected)
          extract(ctx, archive)
        end

        #
        # An archive that extracted nothing is never publishable: a wiped
        # `data/` would be committed empty. (The repository's crawler has no
        # such check; this is the one deliberate addition, and the rule the
        # rest of the fleet keeps.)
        #
        # @param ctx [Context]
        # @return [void]
        # @raise [Errors::ValidationError] the archive yielded no file
        #
        def validate_corpus(ctx)
          return unless extracted_files(ctx).empty?

          raise Errors::ValidationError.new(
            "#{ARCHIVE} yielded no file; refusing to publish an empty corpus",
            field: :corpus,
          )
        end

        private

        #
        # The digest the archive must have, from the published `.md5` file
        # (`<md5> <filename>`).
        #
        # @param ctx [Context]
        # @return [String]
        #
        def expected_md5(ctx)
          ctx.http.get(CHECKSUM_URL).body.to_s.split(" ").first.to_s.strip
        end

        #
        # Keep a cached archive whose MD5 still matches; download one that is
        # missing or stale and check what came back.
        #
        # @param ctx [Context]
        # @param archive [String] path of `iopp.tgz` in the output root
        # @param expected [String] the published MD5
        # @return [void]
        # @raise [Errors::UpstreamChanged] the download's MD5 does not match
        #
        def obtain_archive(ctx, archive, expected)
          if File.exist?(archive)
            if Digest::MD5.file(archive).hexdigest == expected
              ctx.logger.info { "#{ARCHIVE} with the right MD5 already here; skipping the download" }
              return
            end

            ctx.logger.warn { "MD5 mismatch for the cached #{ARCHIVE}; discarding it" }
            File.delete(archive)
          end

          ctx.logger.info { "downloading #{ARCHIVE_URL}" }
          body = ctx.http.get(ARCHIVE_URL).body
          File.binwrite(archive, body)
          actual = Digest::MD5.file(archive).hexdigest
          return if actual == expected

          File.delete(archive)
          raise Errors::UpstreamChanged,
                "MD5 mismatch for #{ARCHIVE_URL}: expected #{expected}, got #{actual}"
        end

        #
        # Unpack the archive: every `*.zip` member of the tar is one content
        # snapshot, unpacked into `data/<zip basename>/…`.
        #
        # The archive is a **rolling window**, not the whole corpus. BIPM's
        # first `iopp.tgz` carried the journal's backfile — 5,647 articles in
        # the `2022-04-05T10_55_52_content` snapshot — and the archive that
        # replaced it in April 2023 carried only the snapshots of the following
        # weeks. The repository wiped `data/` and re-extracted, so it lost the
        # backfile with it: 5,931 files to 274 under `215c47a`, and 285 of the
        # 337 snapshots the repository ever held are gone from its tree
        # (relaton/rawdata-bipm-metrologia#5).
        #
        # So a run **replaces one snapshot at a time**: a snapshot the archive
        # carries is rewritten wholesale, and one that has dropped out of the
        # window is history, not a deletion — the same rule `prune :none`
        # states for the pipeline. A zip entry that would land outside `data/`
        # (a `../` name) is skipped — the pipeline's promise that nothing is
        # written outside the output directory — and the files extracted are
        # counted in the run report (`files_written`; the pipeline's own
        # snapshot counts YAML records, and there are none).
        #
        # @param ctx [Context]
        # @param archive [String]
        # @return [Integer] how many files were extracted
        #
        def extract(ctx, archive)
          dir = ctx.store.dir
          FileUtils.mkdir_p(dir)
          count = 0
          Zlib::GzipReader.open(archive) do |gz|
            Gem::Package::TarReader.new(gz) do |tar|
              tar.each do |member|
                next unless member.file? && member.full_name.end_with?(".zip")

                count += extract_member(ctx, member, dir)
              end
            end
          end
          ctx.telemetry.increment(:files_written, count)
          count
        end

        # Unpack one content snapshot (a zip inside the tar) under `data/`,
        # replacing that snapshot's own directory and nothing else.
        #
        # @param ctx [Context]
        # @param member [Gem::Package::TarReader::Entry]
        # @param dir [String] `data/`
        # @return [Integer] how many files were written
        def extract_member(ctx, member, dir)
          content = File.basename(member.full_name, ".zip")
          FileUtils.rm_rf(File.join(dir, content))
          written = 0
          Zip::File.open_buffer(StringIO.new(member.read)) do |zip|
            zip.each do |entry|
              next if entry.directory?

              target = contained_path(dir, content, entry.name)
              next unless target

              FileUtils.mkdir_p(File.dirname(target))
              File.binwrite(target, entry.get_input_stream.read)
              written += 1
            end
          rescue Zip::Error => e
            ctx.logger.warn { "skipping #{content}: #{e.message}" }
          end
          written
        end

        # The destination of one zip entry, or nil when it would escape `data/`.
        #
        # @param dir [String] `data/`
        # @param content [String] the content snapshot's basename
        # @param name [String] the entry's name inside the zip
        # @return [String, nil]
        def contained_path(dir, content, name)
          target = File.expand_path(File.join(content, name), dir)
          return nil unless target.start_with?("#{File.expand_path(dir)}/")

          target
        end

        # @param ctx [Context]
        # @return [Array<String>] every extracted file under `data/`
        def extracted_files(ctx)
          Dir[File.join(ctx.store.dir, "**/*")].select { |path| File.file?(path) }
        end
      end
    end
  end
end

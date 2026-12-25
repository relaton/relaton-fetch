# frozen_string_literal: true

require "date"
require "fileutils"
require "yaml"

module Relaton
  module Fetch
    #
    # The output repository's file layer: one YAML record per file under
    # `data/`, written atomically, plus the run's own artifacts in the root
    # (`provenance.json`, `crawl-report.json`, `tombstones.yaml`).
    #
    # Two rules this class exists to enforce:
    #
    # 1. **Nothing is written outside the output directory.** Every path is
    #    built from `#root` and a name is rejected when it would escape it —
    #    a crawl is a guest in a data repository (docs/data-repo-contract.md).
    # 2. **A reader never sees a half-written record.** A write goes to a
    #    temporary file in the same directory and is renamed into place, so a
    #    `git add` running beside the crawl either sees the old file or the
    #    new one.
    #
    # It also owns the idempotency policy the pipeline asks about
    # ({#writable?}): whether a record needs writing at all under `--resume`,
    # `--skip-existing` and `--force`, and whether a re-scrape changed
    # anything but its `fetched:` date — so a daily crawl commits only real
    # changes.
    #
    # One instance per crawl (it lives in the {Context}).
    #
    class Store
      DATA_DIR = "data"
      EXTENSION = ".yaml"
      TOMBSTONES_FILE = "tombstones.yaml"

      # The line a re-scrape always moves; everything else is compared.
      FETCHED_LINE = /^fetched:.*\n/.freeze

      # The `fetched:` line's date, however the serializer quoted it.
      FETCHED_DATE = /^fetched:\s*['"]?([^'"\n]+)['"]?\s*$/.freeze

      # @param root [String] the output directory — a `relaton-data-*`
      #   repository root, which holds `data/` and the index files
      def initialize(root)
        @root = File.expand_path(root.to_s)
        @dir = File.join(@root, DATA_DIR)
        @mutex = Mutex.new
      end

      # @return [String] the output directory (absolute)
      attr_reader :root

      # @return [String] `<root>/data` (absolute)
      def dir
        @dir
      end

      #
      # @param file_name [String] a record's base name, with or without
      #   `.yaml`
      # @return [String] `<root>/data/<file_name>.yaml` (absolute)
      #
      def path_for(file_name)
        inside(File.join(@dir, "#{file_name.to_s.sub(/#{EXTENSION}\z/, "")}#{EXTENSION}"))
      end

      # @return [String] the path of an output-root file (provenance, report,
      #   index, tombstones)
      def root_path_for(name)
        inside(File.join(@root, name.to_s))
      end

      #
      # Write one record, atomically.
      #
      # @param file_name [String]
      # @param yaml [String] the serialized record
      # @return [String] the path written
      #
      def write(file_name, yaml)
        path = path_for(file_name)
        atomic_write(path, yaml)
        clear_tombstone(File.basename(path))
        path
      end

      # @param file_name [String]
      # @return [String, nil] the stored YAML text, nil when absent
      def read(file_name)
        path = path_for(file_name)
        File.read(path, encoding: "UTF-8") if File.exist?(path)
      end

      # @param file_name [String]
      # @return [Hash, nil] the parsed record, nil when absent or unparseable
      def load(file_name)
        yaml = read(file_name)
        return unless yaml

        YAML.safe_load(yaml, permitted_classes: [Date, Time], aliases: true)
      rescue Psych::SyntaxError
        nil
      end

      # @param file_name [String]
      def exist?(file_name)
        File.exist?(path_for(file_name))
      end

      # @param file_name [String]
      def delete(file_name)
        path = path_for(file_name)
        File.delete(path) if File.exist?(path)
      end

      #
      # Delete a record by its path — the form the passthrough prune uses, since
      # a source may write into a subdirectory (`data/projects/…`) that
      # {#path_for} does not reach.
      #
      # @param path [String] a path inside the output directory
      #
      def delete_path(path)
        path = inside(path)
        File.delete(path) if File.exist?(path)
      end

      # @return [Integer] how many records `data/` holds
      def count
        names.length
      end

      # @return [Array<String>] the base names under `data/`, sorted — without
      #   the extension, which is the form every other API here takes
      def names
        Dir[File.join(@dir, "*#{EXTENSION}")].sort.map { |p| File.basename(p, EXTENSION) }
      end

      # @return [Array<String>] the record paths under `data/` — a source may
      #   write in subdirectories (`data/projects/…`), so this recurses
      def paths
        Dir[File.join(@dir, "**/*#{EXTENSION}")].sort
      end

      #
      # Every record path under `data/` with its modification time — how a
      # passthrough crawl knows what it wrote, since the flavor's fetcher writes
      # `data/` itself and reports nothing.
      #
      # @return [Hash{String => Time}]
      #
      def snapshot
        paths.to_h { |path| [path, File.mtime(path)] }
      end

      # @return [String] a record path relative to the output root — the form
      #   an index row's `:file` carries (`data/<name>.yaml`)
      def relative_path(file_name)
        path_for(file_name).delete_prefix("#{@root}/")
      end

      #
      # Whether a record needs writing, and if not, why.
      #
      #   :write         no decision against it
      #   :force         it exists and `--force` says rewrite it anyway
      #   :skip_existing it exists and `--skip-existing` says leave it
      #   :resume        it was fetched today and `--resume` says leave it
      #   :unchanged     a re-scrape produced the same serialization
      #
      # @param file_name [String]
      # @param yaml [String] the serialization the crawl just produced
      # @return [Symbol]
      #
      def writable?(file_name, yaml, resume: false, skip_existing: false, force: false)
        return :write unless exist?(file_name)
        return :force if force
        return :skip_existing if skip_existing
        return :resume if resume && fetched_on(file_name) == Date.today.to_s

        unchanged?(file_name, yaml) ? :unchanged : :write
      end

      #
      # Write a run artifact into the output root (the report, provenance, the
      # index and its manifest). Atomic for the same reason a record write is.
      #
      # @param path [String] an absolute path inside the output root
      # @param content [String]
      # @return [String] the path written
      #
      def write_file(path, content)
        inside(path)
        FileUtils.mkdir_p(File.dirname(path))
        atomic_write(path, content)
        path
      end

      #
      # Record that a document disappeared from the source: one entry per
      # file, kept in `tombstones.yaml` in the output root. Publishing the same
      # path again clears its entry (a document that returns under a *new*
      # name keeps its marker — the conservative direction).
      #
      # @param file_name [String] the record's last base name
      # @param id [String] its printed designation
      # @param run_id [String]
      # @param at [Date, Time, nil] defaults to today
      # @param file [String, nil] the path it lived at, when it was not
      #   `data/<file_name>.yaml` (a source that writes a subdirectory)
      #
      def tombstone!(file_name, id:, run_id:, at: Date.today, file: nil)
        @mutex.synchronize do
          entry = {
            "id" => id.to_s,
            "file" => file || relative_path(file_name),
            "tombstoned_at" => at.to_s,
            "run_id" => run_id.to_s,
          }
          entries = read_tombstones.reject { |e| e["file"] == entry["file"] }
          write_file(root_path_for(TOMBSTONES_FILE),
                     YAML.dump(entries + [entry]))
        end
      end

      # @return [Array<Hash{String => String>}]
      def tombstones
        @mutex.synchronize { read_tombstones }
      end

      # @return [Boolean] whether `tombstones.yaml` exists in the output root
      def tombstones?
        File.exist?(root_path_for(TOMBSTONES_FILE))
      end

      private

      # `path` must be the output root itself or something inside it.
      def inside(path)
        expanded = File.expand_path(path)
        return expanded if expanded == @root || expanded.start_with?("#{@root}/")

        raise ArgumentError,
              "refusing to touch #{path}: outside the output directory #{@root}"
      end

      def atomic_write(path, content)
        FileUtils.mkdir_p(File.dirname(path))
        temp = "#{path}.#{Process.pid}.tmp"
        begin
          File.binwrite(temp, content)
          File.rename(temp, path)
        ensure
          File.delete(temp) if File.exist?(temp)
        end
      end

      # A record whose stored `fetched:` date is today was fetched by this or
      # an earlier run today: a resumed crawl skips it rather than paying for
      # its page again.
      def fetched_on(file_name)
        yaml = read(file_name)
        return unless yaml

        yaml.match(FETCHED_DATE)&.[](1)
      end

      # A record whose serialization is unchanged apart from its `fetched:`
      # date is left alone, so a daily crawl commits only real changes.
      def unchanged?(file_name, yaml)
        old = read(file_name)
        return false unless old

        strip_fetched(old) == strip_fetched(yaml)
      end

      def strip_fetched(yaml)
        yaml.to_s.gsub(FETCHED_LINE, "")
      end

      def read_tombstones
        path = root_path_for(TOMBSTONES_FILE)
        return [] unless File.exist?(path)

        Array(YAML.safe_load_file(path, permitted_classes: [Date, Time]))
      rescue Psych::SyntaxError
        []
      end

      def clear_tombstone(file_name)
        @mutex.synchronize do
          entries = read_tombstones
          path = relative_path(file_name)
          return if entries.none? { |e| e["file"] == path }

          write_file(root_path_for(TOMBSTONES_FILE),
                     YAML.dump(entries.reject { |e| e["file"] == path }))
        end
      end
    end
  end
end

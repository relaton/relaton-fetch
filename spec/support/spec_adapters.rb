# frozen_string_literal: true

#
# Adapter classes the specs declare for themselves — the modes, the secrets,
# the collision case — so an edge of the contract can be exercised without a
# real dataset. They live OUTSIDE `Relaton::Fetch::Adapters`, so the Registry
# (which reads that namespace's constants) never sees them: a spec adapter
# cannot leak into `relaton-fetch list`.
#
module SpecAdapters
  ISO_FIXTURE = File.expand_path("../fixtures/reference/records/iso-9001-2015.yaml", __dir__)

  # An ISO item whose primary docidentifier is the given designation.
  def self.iso_item(printed)
    item = ::Relaton::Iso::Item.from_yaml(File.read(ISO_FIXTURE, encoding: "UTF-8"))
    item.docidentifier = [::Relaton::Iso::Docidentifier.new(content: printed, type: "ISO", primary: true)]
    item
  end

  # Declares positionals, one of them a secret.
  class Secretive < Relaton::Fetch::Adapter
    dataset "secretive"
    pubid_flavor :Iso
    item_class Relaton::Iso::Item
    display "Secretive"
    positional "MODE", desc: "full or top_up"
    positional "TOKEN", desc: "the access token", secret: true, required: true

    def enumerate(ctx)
      []
    end
  end

  # Declares a shaped optional positional before a secret: the shape is what
  # keeps a command line carrying the secret alone (iso's scheduled run) from
  # reading it as the optional argument.
  class Shaped < Relaton::Fetch::Adapter
    dataset "shaped-fixture"
    pubid_flavor :Iso
    item_class Relaton::Iso::Item
    display "Shaped"
    positional "SOURCE", desc: "the feed, or its forced renewal",
               match: /\Aiso-open-data(?:-all)?\z/
    positional "GITHUB_TOKEN", desc: "the reporting token", secret: true

    def enumerate(ctx)
      []
    end
  end

  # A shaped required secret: a word that is not a token is nobody's, so the
  # argument stays missing and the command refuses to start.
  class TokenOnly < Relaton::Fetch::Adapter
    dataset "token-only-fixture"
    pubid_flavor :Iso
    item_class Relaton::Iso::Item
    display "Token only"
    positional "TOKEN", desc: "the access token", secret: true, required: true,
               match: /\A(?:gh[pousr]_|github_pat_)\w+\z/

    def enumerate(ctx)
      []
    end
  end

  # Passthrough: one synthetic record per source; the "flavor fetcher" writes
  # data/ itself, as a wrapped flavor's DataFetcher does.
  class Bulk < Relaton::Fetch::Adapter
    dataset "bulk"
    mode :passthrough
    sources "alpha", { "beta" => "data/projects" }
    index_name "index-v2"
    pubid_flavor :Iso
    item_class Relaton::Iso::Item
    display "Bulk"
    source_url "https://example.invalid/bulk"

    def fetch(record, ctx)
      source = record.raw["source"]
      target = source == "beta" ? ctx.store.dir : File.join(ctx.store.dir, "projects")
      FileUtils.mkdir_p(target)
      printed = source == "beta" ? "ISO 27001:2022" : "ISO 9001:2015"
      File.write(File.join(target, "#{source}.yaml"), SpecAdapters.iso_item(printed).to_yaml)
    end

    def validate_corpus(ctx)
      return unless ctx.store.count.zero?

      raise Relaton::Fetch::Errors::ValidationError.new("nothing was written", field: :corpus)
    end
  end

  # The third prune policy, which no real dataset declares today: `--prune`'s
  # resolution is spec'd per policy (spec/relaton-fetch/context_spec.rb), and
  # `:always` — delete what the crawl did not see, no guard rail — is one of the
  # three the contract names.
  class PruneAlways < Relaton::Fetch::Adapter
    dataset "prune-always-fixture"
    mode :passthrough
    sources "one"
    index_name "index-v2"
    pubid_flavor :Iso
    item_class Relaton::Iso::Item
    display "Prunes always"
    prune :always

    def fetch(record, ctx)
      FileUtils.mkdir_p(ctx.store.dir)
      File.write(File.join(ctx.store.dir, "one.yaml"), SpecAdapters.iso_item("ISO 9001:2015").to_yaml)
    end
  end

  # Index-only: enumerate yields nothing by design; the run is an index build.
  class IndexOnly < Relaton::Fetch::Adapter
    dataset "index-only-fixture"
    mode :index_only
    index_name "index-v2"
    pubid_flavor :Iso
    item_class Relaton::Iso::Item
    display "Index only"
  end

  # No crawl at all — not even prepare/after_crawl.
  class NoCrawl < Relaton::Fetch::Adapter
    dataset "no-crawl-fixture"
    crawl false
    index_name nil
  end

  # A non-relaton source: no pubid flavor, no index, no model.
  class Raw < Relaton::Fetch::Adapter
    dataset "raw-fixture"
    item_class nil
    index_name nil
    display "Raw extractor"

    def enumerate(ctx)
      []
    end

    def fetch(record, ctx)
      raise NotImplementedError
    end
  end

  # Two designations that slug to the same file name.
  class Colliding < Relaton::Fetch::Adapter
    dataset "colliding-fixture"
    index_name "index-v2"
    pubid_flavor :Iso
    item_class Relaton::Iso::Item
    display "Colliding"

    def enumerate(ctx)
      ["ISO 1000:2015", "ISO-1000:2015"].map { |id| Relaton::Fetch::Record.new(id: id) }
    end

    def fetch(record, ctx)
      Relaton::Fetch::Document.new(item: SpecAdapters.iso_item(record.printed_id),
                                   fetched_at: Date.today, source_url: record.url)
    end
  end
end

module SpecAdapters
  # A passthrough whose second source raises: the first source's work stands.
  class HalfBrokenBulk < Relaton::Fetch::Adapter
    dataset "half-broken-fixture"
    mode :passthrough
    sources "good", "broken"
    index_name "index-v2"
    pubid_flavor :Iso
    item_class Relaton::Iso::Item
    display "Half broken"

    def fetch(record, ctx)
      raise Relaton::Fetch::Errors::UpstreamChanged, "the API shape changed" if record.raw["source"] == "broken"

      FileUtils.mkdir_p(ctx.store.dir)
      File.write(File.join(ctx.store.dir, "good.yaml"),
                 SpecAdapters.iso_item("ISO 9001:2015").to_yaml)
    end
  end

  # A passthrough that writes nothing: validate_corpus refuses the empty corpus.
  class EmptyBulk < Relaton::Fetch::Adapter
    dataset "empty-bulk-fixture"
    mode :passthrough
    sources "nothing"
    index_name "index-v2"
    pubid_flavor :Iso
    item_class Relaton::Iso::Item
    display "Empty"

    def fetch(record, ctx); end

    def validate_corpus(ctx)
      return unless ctx.store.count.zero?

      raise Relaton::Fetch::Errors::ValidationError.new("nothing was written", field: :corpus)
    end
  end

  # A catalogue handle that is a whole product title: the record's file name
  # must fit the file system (relaton-fetch#45).
  class LongName < Relaton::Fetch::Adapter
    dataset "long-name-fixture"
    index_name "index-v2"
    pubid_flavor :Iso
    item_class Relaton::Iso::Item
    display "Long name"

    def enumerate(ctx)
      [Relaton::Fetch::Record.new(id: "ISO 1000:2015")]
    end

    def fetch(record, ctx)
      Relaton::Fetch::Document.new(item: SpecAdapters.iso_item(record.printed_id),
                                   fetched_at: Date.today, source_url: record.url)
    end

    def file_name_for(_doc)
      "product-standard-to-demonstrate-compliance-" * 8
    end
  end

  # A handle of 220 bytes: longer than MAX_FILE_NAME_BYTES (180) but still a
  # legal file name — the state a record is in when a bounded-name crawl
  # supersedes the file an earlier crawl stored under its full handle
  # (relaton-fetch#53).
  class StoredLongName < Relaton::Fetch::Adapter
    dataset "long-name-fixture"
    index_name "index-v2"
    pubid_flavor :Iso
    item_class Relaton::Iso::Item
    display "Stored long name"

    def enumerate(ctx)
      [Relaton::Fetch::Record.new(id: "ISO 1000:2015")]
    end

    def fetch(record, ctx)
      Relaton::Fetch::Document.new(item: SpecAdapters.iso_item(record.printed_id),
                                   fetched_at: Date.today, source_url: record.url)
    end

    def file_name_for(_doc)
      "a" * 220
    end
  end
end

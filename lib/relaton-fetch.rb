# frozen_string_literal: true

require "relaton"
require "pubid"
require_relative "relaton-fetch/version"

module Relaton
  # The producer side of relaton (relaton/relaton#873, #861): everything
  # that fills a `relaton-data-*` repository — the crawl pipeline, the
  # store, the index build, the CLI — and nothing that reads one.
  #
  # Loading is lazy: each component is autoloaded from this file, so
  # `require "relaton-fetch"` and resolving one adapter does not load the
  # CLI, the HTTP agent or the index builder. Adding a component means one
  # file plus one `autoload` line here; adding a *dataset* means one file
  # under adapters/ plus one line in `lib/relaton-fetch/adapters.rb`.
  #
  # The gem holds no module-level state: everything a crawl needs lives in
  # the `Relaton::Fetch::Context` object that every step receives, so two
  # crawls in one process (or in two Ractors) cannot observe each other.
  module Fetch
    autoload :Errors, "relaton-fetch/errors"
    autoload :Adapter, "relaton-fetch/adapter"
    autoload :Context, "relaton-fetch/context"
    autoload :Record, "relaton-fetch/record"
    autoload :Document, "relaton-fetch/document"
    autoload :Provenance, "relaton-fetch/provenance"
    autoload :Store, "relaton-fetch/store"
    autoload :IndexBuilder, "relaton-fetch/index_builder"
    autoload :Checker, "relaton-fetch/checker"
    autoload :HTTP, "relaton-fetch/http"
    autoload :Pacing, "relaton-fetch/pacing"
    autoload :Workers, "relaton-fetch/workers"
    autoload :Telemetry, "relaton-fetch/telemetry"
    autoload :Registry, "relaton-fetch/registry"
    autoload :Adapters, "relaton-fetch/adapters"
    autoload :Fetchers, "relaton-fetch/fetchers"
    autoload :CLI, "relaton-fetch/cli"
  end
end

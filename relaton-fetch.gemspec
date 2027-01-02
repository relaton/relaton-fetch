# frozen_string_literal: true

lib = File.expand_path("lib", __dir__)
$LOAD_PATH.unshift(lib) unless $LOAD_PATH.include?(lib)
require "relaton-fetch/version"

Gem::Specification.new do |spec|
  spec.name          = "relaton-fetch"
  spec.version       = Relaton::Fetch::VERSION
  spec.authors       = ["Ribose Inc."]
  spec.email         = ["open.source@ribose.com"]

  spec.summary       = "Build the Relaton datasets: crawl standards catalogues " \
                       "into Relaton records and the machine index read by " \
                       "the relaton gem."
  spec.description   = <<~DESCRIPTION
    relaton-fetch builds the Relaton datasets: the machine-readable
    bibliographic records and indexes of standards from the standards
    bodies of the world (ISO, IEC, IEEE, ITU, BSI, ASTM, ASME, SAE, IETF
    and more), as served at https://api.relaton.org.

    Given a standards body's catalogue, relaton-fetch enumerates its
    documents, fetches and validates each one, writes a Relaton record per
    document, and builds the published machine index (YAML, zip and a
    release manifest) that the relaton gem reads.

    Datasets are defined as adapters: enumeration, fetching, validation,
    storage, pruning, indexing and telemetry share one pipeline, so adding
    a standards body needs no pipeline code.

    relaton-fetch is the producer side of Relaton. It depends on the
    relaton gem (for the models) and pubid; consumers read the published
    datasets through relaton and never need relaton-fetch.
  DESCRIPTION

  spec.homepage      = "https://github.com/relaton/relaton-fetch"
  spec.license       = "BSD-2-Clause"

  spec.bindir        = "bin"
  spec.executables   = ["relaton-fetch"]
  spec.require_paths = ["lib"]
  # Identical to the relaton gem's floor: this gem cannot run on a Ruby the
  # models cannot. Never raise or lower it here — that is the owner's
  # decision (see CLAUDE.md).
  spec.required_ruby_version = ">= 3.3.0"

  # Explicit globs: the repo root holds more than the gem ships. spec/ is
  # test-only; docs/ ships as operator documentation (it is what a flavor
  # author reads while writing an adapter).
  spec.files = Dir.glob("lib/**/*.rb") +
               Dir.glob("bin/*").select { |f| File.file?(f) } +
               Dir.glob("docs/**/*.md") +
               %w[LICENSE README.adoc].select { |f| File.file?(f) }

  # Bounded pairs everywhere (the fleet's constraint style): `~> X.Y` caps
  # the line, `>= X.Y.Z` names the floor the code actually needs.
  #
  # relaton: the models (Relaton::Bib, the flavor Item classes) and
  # Relaton::Index, which builds the machine index. During bootstrap the
  # Gemfile pins relaton to git main; switch it to the released gem (drop
  # the Gemfile line) once a release carries everything this gem needs.
  spec.add_dependency "relaton", "~> 3.1", ">= 3.1.69"
  # pubid: the flavor Identifier class an adapter declares with
  # `pubid_flavor`, which parses each record's primary docidentifier into
  # the structured id an index-v2 row carries.
  spec.add_dependency "pubid", "~> 2.0", ">= 2.0.64"
  spec.add_dependency "thor", "~> 1.0", ">= 1.3.0"
  spec.add_dependency "parallel", "~> 1.26", ">= 1.26.0"
  # The `.zip` sibling of each published index — the artifact a consumer
  # downloads (`Relaton::Index`, `url:`).
  spec.add_dependency "rubyzip", "~> 3.7", ">= 3.7.0"
  spec.add_dependency "logger", "~> 1.6"
  # The moved Core fetcher base reads/writes the digest ledger through
  # Yeptris::Psych (relaton#873); pin matches relaton's own floor.
  spec.add_dependency "yeptris", "~> 0.6.51"

  spec.add_development_dependency "rake", "~> 13.0"
  spec.add_development_dependency "rspec", "~> 3.13"
  spec.add_development_dependency "webmock", "~> 3.12"
  spec.add_development_dependency "vcr", "~> 6.4"

  spec.metadata["rubygems_mfa_required"] = "true"
end

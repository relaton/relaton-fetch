# frozen_string_literal: true

module Relaton
  module Fetch
    #
    # Every dataset this gem can populate, one file and one line each.
    #
    # Adding a flavor: drop `lib/relaton-fetch/adapters/<flavor>.rb` here and
    # add one `autoload` line below. Nothing else in the gem changes — not the
    # pipeline, not the CLI, not the index builder (see
    # docs/adding-a-flavor.md). `Relaton::Fetch::Registry` reads these
    # constants, and `spec/relaton-fetch/registry_spec.rb` fails if a file
    # under this directory has no line here.
    #
    module Adapters
      # The pipeline's own fixture-driven adapter: it enumerates from a local
      # rows file and reads its records from disk, so the specs exercise the
      # whole pipeline with no network. Spec-only — `relaton-fetch list`
      # hides it unless `--all` is given.
      autoload :Reference, "relaton-fetch/adapters/reference"

      # The W0 pilots: the smallest possible wrapped datasets — one bulk
      # `DataFetcher.fetch(prune: true)` each — with OGC also exercising the
      # derived legacy index.
      autoload :Cie, "relaton-fetch/adapters/cie"
      autoload :Ogc, "relaton-fetch/adapters/ogc"

      # W1, batch 1: pure wraps with no argv and no secrets — and the three
      # ways a dataset publishes its legacy index (from data/, from the v2 the
      # run just wrote, and none at all).
      autoload :Oasis, "relaton-fetch/adapters/oasis"
      autoload :Etsi, "relaton-fetch/adapters/etsi"
      autoload :Ecma, "relaton-fetch/adapters/ecma"
      autoload :Jis, "relaton-fetch/adapters/jis"

      # W1, batch 2: the wraps that need no derivation (nema, niso — their
      # repositories postdate the pubid migration), a frozen legacy index
      # (itu-r), and a dataset whose rows mix two pubid grammars (niso).
      autoload :Xsf, "relaton-fetch/adapters/xsf"
      autoload :ItuR, "relaton-fetch/adapters/itu_r"
      autoload :Nema, "relaton-fetch/adapters/nema"
      autoload :Niso, "relaton-fetch/adapters/niso"

      # W2, the wraps that need one thing more than a call: calconnect's
      # `--force` wipe and empty-corpus abort, w3c's crawl-policy environment
      # and its derived legacy index, and sae — the fleet's only data
      # repository on a released relaton.
      autoload :Calconnect, "relaton-fetch/adapters/calconnect"
      autoload :W3c, "relaton-fetch/adapters/w3c"
      autoload :Sae, "relaton-fetch/adapters/sae"

      # W2, batch 2 — the first ports: the repository's own self-contained
      # fetcher becomes the adapter, so the crawl runs under the shared
      # pipeline (its pacing, its store, its index) instead of a private one.
      autoload :Adobe, "relaton-fetch/adapters/adobe"
      autoload :Omg, "relaton-fetch/adapters/omg"
      autoload :Wmo, "relaton-fetch/adapters/wmo"

      # W2, batch 3 — the two catalogue walks a port moves under the shared
      # pacing: a sitemap-driven shop and a paged national portal.
      autoload :Evs, "relaton-fetch/adapters/evs"
      autoload :Gb, "relaton-fetch/adapters/gb"

      # W3, batch 1 — the Oracle APEX portal walk: a search that truncates at
      # 1000 rows, partitioned on the search form's own facets.
      autoload :Cen, "relaton-fetch/adapters/cen"

      # W3, batch 2 — the Algolia index walked by id-range partitioning: the
      # search-only key paginates one page per query, and answers in its own
      # ranking order, so the catalogue is split on the numeric product id.
      autoload :Bsi, "relaton-fetch/adapters/bsi"

      # W3, batch 3 — the four index-only datasets: the repository's
      # `crawler.rb` builds the indexes over `data/` and the record crawl is its
      # own `exe/*-fetch`, so the adapter is the index half.
      autoload :Easc, "relaton-fetch/adapters/easc"
      autoload :Gost, "relaton-fetch/adapters/gost"
      autoload :Iala, "relaton-fetch/adapters/iala"
      autoload :Oiml, "relaton-fetch/adapters/oiml"

      # W4 — the special datasets that need no secret: a clone in `prepare`, a
      # curated static tree merged into the index, a retention guard, a pubid-v1
      # child process. The first is the fleet's largest dataset, and the one
      # whose cursor file nothing staged (`commit_paths`).
      autoload :ThreeGpp, "relaton-fetch/adapters/three_gpp"

      # W4, batch 2 — the dataset whose legacy index needs a pubid-v1 child
      # process, and the one whose single index *is* `index-v1` (this flavor
      # never had a v1/v2 split) with a curated static tree merged into it.
      autoload :Ccsds, "relaton-fetch/adapters/ccsds"
      autoload :Jcgm, "relaton-fetch/adapters/jcgm"

      # W4, batch 3 — the two datasets whose record sets need the pipeline to
      # prune once after the last source, and the one whose legacy index carries
      # the registries the fetcher aliased onto another document's file.
      autoload :Iana, "relaton-fetch/adapters/iana"
      autoload :Plateau, "relaton-fetch/adapters/plateau"

      # W4, batch 4 — a curated static tree indexed beside the crawled records, and
      # the retention guards of a dataset that empties data/ before it crawls.
      autoload :Nist, "relaton-fetch/adapters/nist"
      autoload :Ietf, "relaton-fetch/adapters/ietf"
      autoload :Ids, "relaton-fetch/adapters/ids"

      # W5 — the special datasets that read positional argv and secrets, and
      # keep a cursor the shared workflow has to stage. Batch 1: the two whose
      # legacy index is a pubid-v1 child process over a curated static tree —
      # one with a post-fetch designation overlay and a pubid smoke test before
      # any wipe, the other with two fetchers, two secrets and two cursors.
      autoload :Iso, "relaton-fetch/adapters/iso"
      autoload :Iec, "relaton-fetch/adapters/iec"

      # W5, batch 2 — the dataset whose source is chosen by the day (a full
      # crawl monthly, the works CELLAR changed daily, from one cursor file the
      # workflow never staged), and the one whose upstream is a private clone
      # the workflow passes a PAT for.
      autoload :Eu, "relaton-fetch/adapters/eu"
      autoload :Ieee, "relaton-fetch/adapters/ieee"

      # W5, batch 3 — the dataset with no `fetch(source)` to wrap: one flavor
      # fetcher instance driven through its harvest (a full re-derivation or a
      # top-up, chosen by a positional that reaches the flavor as an
      # environment variable), behind five retention guards.
      autoload :Itu, "relaton-fetch/adapters/itu"

      # W6 — the heaviest dataset: three sibling checkouts (one **private**,
      # cloned with a PAT positional; one built into RXLs by its own
      # metanorma site) read by ONE fetcher instance into one nested `data/`
      # tree that is pruned once from the fetcher's own ledger, with a curated
      # `static/` record merged into both indexes.
      autoload :Bipm, "relaton-fetch/adapters/bipm"

      # W6, batch 2 — the tri-index dataset: no crawl at all (`crawl false`),
      # the pubid v2 `index-v3` built in-process from data/, and the legacy
      # pair — string `index-v1` and pubid-v1-hash `index-v2` — written by the
      # repository's own child process under a second Gemfile.
      autoload :Iho, "relaton-fetch/adapters/iho"

      # W7 — the dataset with no crawl at all: ten hand-curated records and one
      # index (`crawl false`), and the series inventory excluded from the index
      # it is not a row of.
      autoload :Bsh, "relaton-fetch/adapters/bsh"

      # W6/W7 — the raw-data extractor: not a Relaton dataset at all (no pubid,
      # no model, no index) — a tarball, an MD5 and nested zips unpacked into
      # `data/`, hosted for the pipeline's provenance, report and HTTP agent.
      autoload :BipmMetrologia, "relaton-fetch/adapters/bipm_metrologia"

      # The five native BSI-resold publishers (relaton/relaton#951). The
      # Crossref walk two of them share is a module, not an adapter — it declares
      # no dataset, and the Registry's `adapter_classes` never sees it.
      autoload :Crossref, "relaton-fetch/adapters/crossref"
      autoload :Astm, "relaton-fetch/adapters/astm"
      autoload :Aami, "relaton-fetch/adapters/aami"
      autoload :Asme, "relaton-fetch/adapters/asme"
      autoload :Api, "relaton-fetch/adapters/api"

      # The second wave of native publishers (relaton/relaton#951): three
      # catalogues a crawler can read — ASD-STAN's listing pages, AIA's NAS/NASM
      # mailings, AMCA's sitemap — and the two publishers whose sites answer
      # every request with a Cloudflare challenge (ASHRAE, CSA), whose datasets
      # are index-only until a source can read them.
      autoload :AsdStan, "relaton-fetch/adapters/asd_stan"
      autoload :Aia, "relaton-fetch/adapters/aia"
      autoload :Amca, "relaton-fetch/adapters/amca"
      autoload :Ashrae, "relaton-fetch/adapters/ashrae"
      autoload :Csa, "relaton-fetch/adapters/csa"
    end
  end
end

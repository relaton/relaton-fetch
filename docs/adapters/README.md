# Adapters

Every dataset this gem can populate has its own file under
`lib/relaton-fetch/adapters/` and **its own page here**,
`docs/adapters/<flavor>.md`.

An adapter page records:

* the upstream the adapter reads (and how it partitions the catalogue);
* its declarations (`dataset`, `mode`, `sources`, `pubid_flavor`, `index_name`,
  `derives_v1`, `prune`, …) and its `extra_options` / `positional` arguments;
* its quirks — the things that are not obvious from the code: a truncating
  search, a private source, a frozen `index-v1`, a pubid-v1 derivation, a
  subset of the corpus it deliberately skips.

| adapter | dataset | mode | page |
|---|---|---|---|
| `Adapters::Reference` | `reference` (spec-only) | `:enumerable` | [reference.md](reference.md) |
| `Adapters::Cie` | `cie` | `:passthrough` | [cie.md](cie.md) |
| `Adapters::Ogc` | `ogc` | `:passthrough` | [ogc.md](ogc.md) |
| `Adapters::Oasis` | `oasis` | `:passthrough` | [oasis.md](oasis.md) |
| `Adapters::Etsi` | `etsi` | `:passthrough` | [etsi.md](etsi.md) |
| `Adapters::Ecma` | `ecma` | `:passthrough` | [ecma.md](ecma.md) |
| `Adapters::Jis` | `jis` | `:passthrough` | [jis.md](jis.md) |
| `Adapters::Xsf` | `xsf` | `:passthrough` | [xsf.md](xsf.md) |
| `Adapters::ItuR` | `itu-r` | `:passthrough` | [itu-r.md](itu-r.md) |
| `Adapters::Nema` | `nema` | `:passthrough` | [nema.md](nema.md) |
| `Adapters::Niso` | `niso` | `:passthrough` | [niso.md](niso.md) |
| `Adapters::Calconnect` | `calconnect` | `:passthrough` | [calconnect.md](calconnect.md) |
| `Adapters::W3c` | `w3c` | `:passthrough` | [w3c.md](w3c.md) |
| `Adapters::Sae` | `sae` | `:passthrough` | [sae.md](sae.md) |
| `Adapters::Adobe` | `adobe` | `:enumerable` | [adobe.md](adobe.md) |
| `Adapters::Omg` | `omg` | `:enumerable` | [omg.md](omg.md) |
| `Adapters::Wmo` | `wmo` | `:enumerable` | [wmo.md](wmo.md) |
| `Adapters::Evs` | `evs` | `:enumerable` | [evs.md](evs.md) |
| `Adapters::Gb` | `gb` | `:enumerable` | [gb.md](gb.md) |
| `Adapters::Cen` | `cen` | `:enumerable` | [cen.md](cen.md) |
| `Adapters::Bsi` | `bsi` | `:enumerable` | [bsi.md](bsi.md) |
| `Adapters::Astm` | `astm` | `:enumerable` | [astm.md](astm.md) |
| `Adapters::Asme` | `asme` | `:enumerable` | [asme.md](asme.md) |
| `Adapters::Aami` | `aami` | `:enumerable` | [aami.md](aami.md) |
| `Adapters::Api` | `api` | `:index_only` | [api.md](api.md) |
| `Adapters::AsdStan` | `asd-stan` | `:enumerable` | [asd-stan.md](asd-stan.md) |
| `Adapters::Aia` | `aia` | `:enumerable` | [aia.md](aia.md) |
| `Adapters::Amca` | `amca` | `:enumerable` | [amca.md](amca.md) |
| `Adapters::Ashrae` | `ashrae` | `:index_only` | [ashrae.md](ashrae.md) |
| `Adapters::Csa` | `csa` | `:index_only` | [csa.md](csa.md) |
| `Adapters::Easc` | `easc` | `:index_only` | [easc.md](easc.md) |
| `Adapters::Gost` | `gost` | `:index_only` | [gost.md](gost.md) |
| `Adapters::Iala` | `iala` | `:index_only` | [iala.md](iala.md) |
| `Adapters::Oiml` | `oiml` | `:index_only` | [oiml.md](oiml.md) |
| `Adapters::ThreeGpp` | `3gpp` | `:passthrough` | [3gpp.md](3gpp.md) |
| `Adapters::Ccsds` | `ccsds` | `:passthrough` | [ccsds.md](ccsds.md) |
| `Adapters::Jcgm` | `jcgm` | `:passthrough` | [jcgm.md](jcgm.md) |
| `Adapters::Iana` | `iana` | `:passthrough` | [iana.md](iana.md) |
| `Adapters::Plateau` | `plateau` | `:passthrough` | [plateau.md](plateau.md) |
| `Adapters::Nist` | `nist` | `:passthrough` | [nist.md](nist.md) |
| `Adapters::Ietf` | `ietf` | `:passthrough` | [ietf.md](ietf.md) |
| `Adapters::Ids` | `ids` | `:passthrough` | [ids.md](ids.md) |
| `Adapters::Iso` | `iso` | `:passthrough` | [iso.md](iso.md) |
| `Adapters::Iec` | `iec` | `:passthrough` | [iec.md](iec.md) |
| `Adapters::Eu` | `eu` | `:passthrough` | [eu.md](eu.md) |
| `Adapters::Ieee` | `ieee` | `:passthrough` | [ieee.md](ieee.md) |
| `Adapters::Itu` | `itu` | `:passthrough` (instance API, no `sources`) | [itu.md](itu.md) |
| `Adapters::Bipm` | `bipm` | `:passthrough` (instance API, no `sources`) | [bipm.md](bipm.md) |
| `Adapters::Iho` | `iho` | `:index_only` (`crawl false`) | [iho.md](iho.md) |
| `Adapters::Bsh` | `bsh` | `:index_only` (`crawl false`) | [bsh.md](bsh.md) |
| `Adapters::BipmMetrologia` | `bipm-metrologia` (raw data) | `:passthrough` (instance API, no `sources`; no pubid, model or index) | [bipm-metrologia.md](bipm-metrologia.md) |

The porting wave adds one row and one page per dataset; the batch order and what
each adapter has to express are in the fleet inventory's wave plan (W0 = the two
pilots, W1 = the pure wraps, then the ports, then the adapters that need
`prepare`, secrets or a pubid-v1 child process).

The forty-two real adapters so far cover the three ways a dataset publishes its
legacy `index-v1`: **rebuilt from `data/`** (ogc, etsi, jis, xsf, oasis,
calconnect, adobe, omg, evs, 3gpp, iana, ietf — with the cross-checks their own crawlers apply), **derived from the
`index-v2` the same run wrote** (ecma, w3c, plateau), **built by a pubid-v1 child process**
(ccsds, iso, iec — their legacy rows are pubid-v1 hashes, which cannot be derived beside the v2
this gem runs on), and **not published at all**, either
because the committed file is frozen (cie, itu-r, nist, ids) or because the repository
postdates the pubid migration and no released consumer reads one (nema, niso,
sae, cen) or because it keeps co-published rows that only the string index can carry
(bsi).

The **index-only** adapters are `easc`, `gost`, `iala` and `oiml` — their
repositories' `crawler.rb` was an index build and nothing else, the record crawl
being their own `exe/*-fetch` tools (which stay in the repositories for now), so
the adapter is the index half — `enumerate` yields nothing by design, `data/` is
never touched, and the prune step never runs. Each rebuilds the `index-v1` its
repository publishes (none is frozen), and each pins its fixture rows against the
repository's own published indexes; `gost` is the one with a deliberate
difference — it parses the printed designation where the repository parsed a
lossy transform of `item.id`, so the tenth of the corpus that transform lost is
indexed again. `iho` and `bsh` are the two with **no crawl at all**
(`crawl false`): `iho`'s tri-index (pubid v2 `index-v3` in-process, the legacy
string `index-v1` and pubid-v1-hash `index-v2` from the repository's own child
process under `Gemfile.legacy`) and `bsh`'s single `index-v2` over ten
hand-curated records (the series inventory excluded from the index it is not a
row of).

The seven **ports** are `adobe`, `omg`, `wmo`, `evs`, `gb`, `cen` and `bsi`: a repository's own
self-contained fetcher becomes the adapter, so the crawl runs under the shared
pipeline (its pacing, its store, its index) instead of a private one. A ported
dataset keeps its fetcher's modules in a directory beside its adapter file
(`adapters/adobe/`), loaded from the adapter's own `autoload` lines; only the
adapter files get a line in `adapters.rb`. Five of them declare `prune :none`,
because their repositories' crawlers write and re-index and never delete (`gb`
and `cen` keep their own 90% ratio guard, which is the pipeline's `:guard`
policy), `wmo`, `omg` and `evs`
carry **alias rows** — one extra row per spelling or per pre-derivation shape a
record answers to (`Adapter#index_aliases`) — and `evs` is also the dataset whose
`fetch` may answer `nil` to **skip** a catalogue entry that is not a publication,
which the pipeline counts as skipped rather than failed.

Three of them record a fact about their data rather than their crawl: `itu-r` is
the dataset whose slug is not its flavor name (the fetcher is the ITU flavor's, and
the source string selects the sector), `niso` is the dataset whose index rows mix
two pubid grammars, so it builds with the base class and parses each designation
with the grammar that reads it, and `w3c` is the dataset whose legacy rows are a
**decomposed** id (`{code:, stage:, date:, suff:}`) rather than a printed
designation, so `Adapter#legacy_row_id_for` states the mapping once.

The ports that read an upstream without an API: `cen` drives an Oracle APEX
search form whose result truncates at 1000 rows, so its enumeration partitions
the catalogue on the form's own facets (committee, deliverable type, then the
reference prefix), and it is the dataset whose own option makes a crawl
partial — `--committee` — so it overrides `Adapter#complete?` and such a run
never reaches the prune step. `bsi` walks an Algolia index the search-only
key paginates one page at a time, so its enumeration splits the catalogue on
the numeric product id (at the median of each full page), and it is the dataset
whose index key is **refused** when a printed designator parses into another
flavor's identifier — the co-published ISO/IEC/CEN rows stay in `index-v1` and
leave `index-v2`, exactly as the repository's indexer did (`Adapter#parse_pubid`).

The wraps that need one thing more than a call: `calconnect` (a `--force` wipe in
`prepare`, an empty-corpus refusal), `w3c` (the crawl-policy environment its
fetcher reads, applied in `prepare` and restored in `after_crawl`), `sae` (the
fleet's only data repository on a *released* relaton, so the adapter uses only the
API that release has), `3gpp` (the fleet's largest dataset, whose cursor file
`current.yaml` the shared workflow never staged — the first `commit_paths`
declaration) and `ccsds` (the dataset whose legacy index is a pubid-v1 **child
process**, the repository's own `build_index_v1.rb`, spawned through
`Context#run_subprocess`).

`nist`, `ietf` and `jcgm` are the three with a **curated static tree** — records the
repository commits by hand beside the crawled ones, named by `Adapter#index_paths`
because the index is rebuilt from scratch after `after_crawl`. `nist` and `ids` are the
two whose committed `index-v1` is **frozen** (19,515 and 171,632 rows against corpora of
20,325 and 174,260), so `derives_v1` stays false and the pipeline never rewrites it.
`ietf` is the dataset with the fleet's strictest retention guards: it empties `data/`
before it crawls, so `validate_corpus` refuses a corpus below 99% of the committed count
(or empty, whatever the baseline) and `validate_index` refuses an index that does not
cover the corpus — the 2026-09-27 failure, an empty `index-v2` committed beside a full
one. `ids` is the same drafts crawl split out of `ietf`, with one source and the frozen
legacy index.

`iana` and `plateau` are the two whose record sets need a rule the pipeline did not
have. `iana` is the dataset whose fetcher **aliases** a record-less registry onto another
document's file: an alias is not a record, so a rebuild from `data/` would drop it, and
`Adapter#index_aliases` files it again from a snapshot taken in `after_crawl`. Its legacy
index is keyed on the registry slug (the record's `docnumber`, which is pubid's `number`
plus its optional `sub_registry`) and cross-checked against the index the fetch just
wrote: an alias is appended, a reference id naming a file the crawl did not produce
**raises**. `plateau` is the dataset with **two sources and one tree**, which is what
`prune_unwritten` is for — a fetcher told to prune per source would delete every record
the sources after it have not written yet, so the pipeline prunes once, after the last
source, and each source is fetched with `prune: false`.

`jcgm` is the dataset whose single index *is* `index-v1` — the flavor never had a
v1/v2 split, so the file holds structured pubid rows under the legacy name and
`derives_v1` stays false. It is also the first dataset with a **curated static
tree**: the guides the repository keeps under `static/` are indexed beside the
crawled meetings, which is what `Adapter#index_paths` names (the index is rebuilt
from scratch after `after_crawl`, so merging them into a pooled index would be
undone by the rebuild).

`iso` and `iec` are the first two datasets that read **positional argv and
secrets**. `iso` takes an optional source name then the `GITHUB_TOKEN` its error
reporter opens an issue with: the source is *shaped* (`positional …, match:`),
so the token alone — the scheduled run's command line, whose `args` is empty — is
never read as the source; `prepare` runs the repository's pubid smoke test
*before* the fetcher's full replace can wipe anything; `after_crawl` re-applies
the `joint-identifiers.yaml` overlay after every crawl, skipped or not, and puts
the token back; and its pubid-v1 child process runs only when the fetch rebuilt
the data (`derive_v1_rows` declines on a skipped run). `iec` takes a mode then
**two** secrets out of one `secrets.args` string, applies them to the environment
its fetcher reads in `prepare`, drives two fetcher classes in order
(publications, then the projects subclass into `data/projects`), indexes the
publications and `static/` but never the projects subtree (`index_paths`), and
runs its pubid-v1 child under the repository's own `Gemfile.legacy`. Both keep a
cursor the shared workflow never staged: `commit_paths`.

`eu` and `ieee` are the other two. `eu` is the dataset whose **source is chosen
per run**: `eu-cellar` is the monthly full crawl and the only run that prunes
(the fetcher's own 90% guard); `eu-cellar-updates` is the daily run over the
works CELLAR changed, handed `prune: false` whatever `--prune` says because the
fetcher raises otherwise. With no argument the adapter applies the repository's
rule — full on the first day of the month (UTC) or with no `cellar-since.txt`,
else updates — so the `data-eu` workflow template's `full` checkbox is gone;
`complete?` is false on an update run, and the index wipe is narrowed to the
index the dataset publishes (the pipeline never deletes a committed `index-v1`).
`ieee` is the dataset whose upstream is a **private clone**: the `TOKEN`
positional is a shaped secret (a word that is not a PAT is nobody's), the clone
is `prepare`'s and fails the crawl before `data/` is touched, git's own output
goes through `ctx.mask`, a checkout already in the output root is used as it is
and one the crawl made is removed in the fetch's `ensure`, and an empty `data/`
fails the job (`validate_corpus`).

`itu` is the dataset with **no `fetch(source)` to wrap**: one flavor fetcher
instance is driven through its harvest (`index_files` on a top-up, then
`fetch_publications`, `fetch_recommendations`, `index.save`, `report_errors`),
so the adapter declares **no `sources`** — the pipeline's instance-API shape, in
which `enumerate` yields one synthetic record for the whole crawl and what the
sequence wrote is counted from the `data/` snapshot around it. The `MODE`
positional (`full`|`top_up`) reaches the flavor as `RELATON_ITU_MODE`, the
environment its own reader is; two seed guards refuse a top-up that would double
a pre-#110 or pre-#402 dataset before anything is touched; and three verdicts
refuse to publish a collapsed ITU-T harvest, a collapsed ITU-R family, or a
metadata-thin corpus — plus the one addition: an empty harvest is refused
whatever the baseline.

`bipm` is the heaviest dataset of the fleet and the second instance-API one
(itu's): ONE flavor fetcher instance reads **three sibling checkouts** — the
committee outcomes, the SI Brochure (built into RXLs by its own metanorma site,
in `prepare`) and the **private** Metrologia data (cloned with the shaped,
`secret:` `RELATON_CI_PAT` positional, branch-pinned) — into one nested `data/`
tree kept between crawls. It is the first dataset that answers
`Adapter#written_paths`: the core fetcher skips a byte-identical write and keeps
the old mtime, so `prune_unwritten` prunes against the fetcher's own ledger of
processed paths instead of file ages, once after all three sources. Its
`index-v2` keys a record on its `docnumber` when the grammar reads it and adds
the SI Brochure's second language row as an alias; its `index-v1` is the legacy
bespoke `Relaton::Bipm::Id` hash index; and its curated `static/**` record is
merged by `index_paths`.

`iho` is the **tri-index** dataset and the second with no crawl at all
(`crawl false`): the pubid v2 `index-v3` the flavor reads is built in-process
with the record's edition placed on its component's own edition slot
(`Adapter#index_pubid`), and the legacy pair — string `index-v1` and the flat
pubid-v1 hash `index-v2` — is written by the repository's `crawler_legacy.rb`
as a child process under `Gemfile.legacy` (pubid v1 cannot load beside v2). The
pipeline rewrites `index-v1` from the child's rows (byte-identical) and
publishes `index-v2`'s zip and release manifest from the child's file
(`IndexBuilder#publish`) — its hashes cannot be deserialized here. `bsh` is the
dataset with ten hand-curated records and **no crawler at all**: `crawl false`,
one `index-v2`, the BSH-Nr. series inventory kept out of the index by
`index_paths`.

`bipm-metrologia` (`Adapters::BipmMetrologia`) is the one **raw-data** adapter
and not a Relaton dataset at all — no pubid flavor, no model, no index: a
tarball (`iopp.tgz`), a published MD5 and nested zips unpacked into `data/`
(the private `rawdata-bipm-metrologia` repository). It is `:passthrough` with
no `sources` (one bulk unit in `fetch`), declares prune `:none`, refuses an
extraction that yielded no file, and is the reason `pubid_flavor`, `index_name`
and `item_class` are optional. Its repository does not follow the
`relaton-data-<slug>` pattern, so the shared crawler workflow must be given the
explicit `dataset` input (`bipm-metrologia`, relaton/support#128).

Datasets that are **index-only** — the crawl tool stays in the repository —
are stated in [../data-repo-contract.md](../data-repo-contract.md)
("Index-only datasets").

Datasets that are **not** hosted here are stated in
[../data-repo-contract.md](../data-repo-contract.md) ("Not hosted here"):
`rfcs` and `rfcsubseries` are frozen (no adapter), `NIST-Tech-Pubs` is not on
the shared pipeline, and `relaton-data-sdo` is not a document index.

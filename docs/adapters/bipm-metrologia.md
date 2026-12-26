# BIPM Metrologia raw data (dataset `bipm-metrologia`)

`Relaton::Fetch::Adapters::BipmMetrologia` populates
`relaton/rawdata-bipm-metrologia` — the **private** repository carrying the raw
JATS XML of the Metrologia journal (the raw bibliographic input the `bipm`
dataset's Metrologia parser reads).

It is **not a Relaton dataset**: no pubid flavor, no flavor model, no index, no
record. The repository is an extractor: it downloads `iopp.tgz` from
metrologia.bipm.org, checks it against `iopp.md5` and unpacks the per-content
archive of **nested zips** into `data/<content>/…` (raw XML, not YAML), one
content snapshot at a time — the archive is a rolling window (see below). `Relaton::Fetch` hosts it for the pipeline's provenance, run report,
stage file and HTTP agent (pacing, retries, redirects), and declares the
contract's raw-data shape.

## Declarations

| declaration | value | why |
|---|---|---|
| `dataset` | `"bipm-metrologia"` | **not** `relaton-data-*`: see below |
| `repo_slug` | `"rawdata-bipm-metrologia"` | the repository's own name, which the shared workflow derives — see below |
| `mode` | `:passthrough`, **no `sources`** | the instance-API shape: one bulk unit, the whole download and extract |
| `pubid_flavor` | *(none)* | nothing to parse |
| `item_class` | *(none)* | no model: `Relaton::BipmMetrologia` does not exist |
| `index_name` | *(none)* | no index is published |
| `derives_v1` | `false` | no legacy index |
| `prune` | `:none` | snapshot by snapshot, the extractor replaces `data/` itself |

## The dataset name and the shared workflow

The repository is `relaton/rawdata-bipm-metrologia`, which does not follow the
`relaton-data-<slug>` pattern the shared crawler workflow (`relaton/support`)
derives its dataset from: `${GITHUB_REPOSITORY#*/relaton-data-}` yields the
whole repo name unchanged. Two words therefore reach this adapter:

* `bipm-metrologia` — the dataset it declares, which a caller can pass as its
  explicit `dataset` input (`relaton/support#128`);
* `rawdata-bipm-metrologia` — the repository's own slug, declared with
  `repo_slug`, which is what the shared workflow derives from the repository
  name: the run reaches the adapter instead of naming a dataset that does not
  exist.

`NIST-Tech-Pubs` is the other oddly named repo; it is not hosted here at all
(see [../data-repo-contract.md](../data-repo-contract.md), "Not hosted here"),
so nothing else declares a repo slug today.

## What `crawler.rb` does today, kept exactly

```ruby
expected = URI('…/iopp.md5').read.split(' ').first
# keep a local iopp.tgz whose MD5 matches; delete one that does not
# else download iopp.tgz; exit(-1) unless its MD5 matches
TarReader(GzipReader(iopp.tgz)) → each *.zip member → wipe data/<zip basename>/ and unzip into it
```

## The crawl

* **Download and MD5 check first, `data/` touched after**: a failed download or a
  checksum mismatch never leaves the tree touched. A cached `iopp.tgz` in the
  output root (gitignored there, as in the repository) is reused when its MD5
  still matches; a stale one is deleted and downloaded again; a download whose
  MD5 does not match fails the crawl (`UpstreamChanged`) and leaves no archive
  behind.
* **Extraction, one snapshot at a time**: every `*.zip` member of the tar is
  one content snapshot, unpacked into `data/<zip basename>/…`; that snapshot's
  own directory is rewritten wholesale, and the snapshots the archive no longer
  carries are kept. A zip entry whose name would land outside `data/` is
  skipped (the pipeline's promise that nothing is written outside the output
  directory).
* **The archive is a rolling window.** BIPM's first `iopp.tgz` carried the
  journal's backfile — 5,647 articles in `2022-04-05T10_55_52_content` — and the
  archive that replaced it in April 2023 carried only the following weeks. The
  repository wiped `data/` and re-extracted, so it lost the backfile with it:
  5,931 files to 274 under `215c47a`, 285 of the 337 snapshots the repository
  ever held gone from its tree (relaton/rawdata-bipm-metrologia#5). Keeping the
  snapshots the archive drops is the fix; the restore of the lost ones is a
  data change in that repository.
* **The run report counts the extracted files** (`files_written`): the
  pipeline's own `data/` snapshot counts YAML records and there are none, so
  the adapter records the count it unpacked.
* **`validate_corpus`** refuses an extraction that yielded no file: an empty
  `data/` is never publishable. (The repository's crawler has no
  such check — the one deliberate addition.)
* **No `data/` file is staged individually**: the shared workflow stages
  `data/` its own way; the stage list carries the run's artifacts.

## Quirks

* **The archive is not committed.** `iopp.tgz` is gitignored in the repository
  and nothing stages it.
* **A dry run touches nothing**: no checksum request, no download, no
  extraction.
* **No index artifacts**: no `index-v*`, no release manifest, no tombstones.

## Running it

```sh
bundle exec relaton-fetch bipm-metrologia --output /tmp/rawdata-bipm-metrologia --dry-run
bundle exec relaton-fetch bipm-metrologia --output /tmp/rawdata-bipm-metrologia
```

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

The porting wave adds one row and one page per dataset; the batch order and what
each adapter has to express are in the fleet inventory's wave plan (W0 = the two
pilots, W1 = the pure wraps, then the ports, then the adapters that need
`prepare`, secrets or a pubid-v1 child process).

The seven real adapters so far cover the three ways a dataset publishes its
legacy `index-v1`: **rebuilt from `data/`** (ogc, etsi, jis, oasis — with the
cross-checks their own crawlers apply), **derived from the `index-v2` the same run
wrote** (ecma), and **not published at all** because the committed file is frozen
(cie).

Datasets that are **not** hosted here are stated in
[../data-repo-contract.md](../data-repo-contract.md) ("Not hosted here"):
`rfcs` and `rfcsubseries` are frozen (no adapter), `NIST-Tech-Pubs` is not on
the shared pipeline, and `relaton-data-sdo` is not a document index.

# btc-light-node

A pruned Bitcoin node for Flare's FDC BTC indexer (`verifier-utxo-indexer`), which runs against it unmodified.
It replaces a public RPC or the full node in `fdc-suite-deployment/nodes-mainnet/btc`.

| | Full node (Flare's setup) | This one |
|---|---|---|
| Disk | ~800 GB + transaction index | ~35 GB (`PRUNE_MB` + ~12-15 GB UTXO set) |
| Bitcoin Core | v30.0 | v32.1, built from source with `trust-snapshot.patch` (3 lines) |

## Why pruning is enough

The indexer calls only `getblockcount`, `getblockhash` and `getblock <hash> 3`. For every input it needs the address and
amount of the output being spent, which can be years old. Bitcoin Core keeps those next to each block (the "undo data"),
so a recent block can be answered in full after the old blocks are deleted.

Flare's image starts with `-txindex=1`, which bitcoind refuses to combine with `-prune`. A compose `command:` of
`-txindex=0 -prune=20000` overrides that, so pruning alone works with Flare's image too. This repo builds its own, with the
same base and paths, for the newer Bitcoin Core and for `trust-snapshot.patch`.

## Start

```bash
scripts/setup.sh            # creates .env and the RPC login
docker compose up -d --build   # compiles Bitcoin Core, ~10-40 minutes; or copy the image from another machine
scripts/load-snapshot.sh    # optional, see below
scripts/check.sh            # says READY when the indexer can use the node
```

**First sync.** Without the snapshot the node validates the whole chain (~770 GB of download, kept pruned) before it is
usable. `load-snapshot.sh` downloads the UTXO set at block 965,000 (9.5 GB), after which only the blocks since then are
needed. bitcoind checks the file against a hash compiled into the release. An official build would then download and
validate all older blocks (~770 GB) in the background to confirm that hash. `trust-snapshot.patch` turns that off: this
node trusts the hash in the release. The data also works with an official build, which would start that validation.

## Switch the indexer over

Only when `scripts/check.sh` says READY. The indexer crashes on a node that is behind its database, so leave it on the
current node until then.

1. In `fdc-suite-deployment/.env` set `BTC_NODE_URL`, `BTC_NODE_USERNAME` and `BTC_NODE_PASSWORD` to the values
   `setup.sh` printed (the password is in this repo's `.env`).
2. Put the same three values in `verifiers/btc/indexer.env` (`NODE_RPC_URL`, `AUTH_USERNAME`, `AUTH_PASSWORD`) and
   `verifiers/btc/verifier.env` (`UNDERLYING_NODE_URL`, `_USER`, `_PASS`), by hand or with `./generate-config.sh`.
3. In `verifiers/btc/`: `docker compose up -d --no-deps indexer-indexer`.

To go back, restore the old values and repeat step 3. The database is not touched either way.

## Settings

In `.env` (see `.env.example`): chain, `PRUNE_MB`, `DBCACHE_MB`, and where the RPC is published. Everything fixed is in
`bitcoin.conf`.

- **`PRUNE_MB`** decides how long the indexer can be down and still catch up. 20,000 keeps roughly 10,000 blocks, about
  two months. A new indexer database starts 22.5 days back (~3,240 blocks). bitcoind's minimum (550) keeps two days.
- **`MEM_LIMIT`, `CPUS`, `PAR`**: set all three on a shared host (`PAR=1`).
- **`RPC_BIND`** defaults to `172.17.0.1`, reachable from containers on the same machine only. Don't publish it on a
  public address.
- Changing the password: empty `RPC_PASSWORD`, run `setup.sh`, then `docker compose up -d --force-recreate`.

## Tests

`test/compat.sh` (docker, ~2 minutes, no mainnet data) syncs this node and Flare's unmodified v30.0 full node on one
private chain, prunes this one past the blocks whose outputs get spent, runs Flare's indexer image against each, and
requires the two databases to be identical row by row.

## Updating Bitcoin Core

Change the commit hash in `Dockerfile` and the image tag in `docker-compose.yaml`. Take the hash from the release tag,
after `git verify-tag` against the keys in [guix.sigs](https://github.com/bitcoin-core/guix.sigs). If
`trust-snapshot.patch` no longer applies, redo its three lines: no download of historical blocks, the cache for the
current chainstate, and the full prune budget for it. Then run `test/compat.sh`. Don't go below v30.3: earlier v30
releases keep rewriting the UTXO database on disk.

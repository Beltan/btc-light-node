#!/usr/bin/env bash
# Starts the node from a UTXO snapshot, so it is usable after the recent blocks instead of the whole chain.
# bitcoind only accepts a snapshot whose hash is compiled into the release, so the download host is not trusted.
# Official builds then download and validate all older blocks in the background; trust-snapshot.patch turns that off.
set -euo pipefail
cd "$(dirname "$0")/.."
set -a; . ./.env; set +a

case "$CHAIN" in
  main)     height=965000; file=mainnet-965000-utxos.dat ;;
  testnet4) height=150000; file=testnet4-150000-utxos.dat ;;
  *) echo "no snapshot known for CHAIN=$CHAIN" >&2; exit 1 ;;
esac
url=${SNAPSHOT_URL:-https://achow101.com/files/utxo-snapshots/$file}

cli() { docker compose exec -T node /opt/bitcoin/bin/bitcoin-cli -datadir=/opt/bitcoin/.bitcoin/db -chain="$CHAIN" -rpcport=8332 "$@"; }
field() { grep -oE "\"$1\": [0-9]+" | grep -oE '[0-9]+$' || true; }

blocks=$(cli -rpcwait getblockchaininfo | field blocks)
if [ "$blocks" -ge "$height" ]; then echo "the node is already at block $blocks, past the snapshot"; exit 0; fi

if [ ! -f "snapshot/$file" ]; then
  echo "downloading $url"
  curl -fL --retry 5 -C - -o "snapshot/$file.part" "$url"
  mv "snapshot/$file.part" "snapshot/$file"
fi
chmod 644 "snapshot/$file"

echo "waiting for the block headers up to $height (they are checked in two passes, so this shows 0 for some minutes)"
while headers=$(cli getblockchaininfo | field headers); [ "${headers:-0}" -lt "$height" ]; do
  echo "  headers: ${headers:-0}"; sleep 10
done

echo "loading the snapshot (mainnet: expect this to take a while)"
cli -rpcclienttimeout=0 loadtxoutset "/snapshot/$file"
echo "loaded. Delete snapshot/$file to free the space, and follow the sync with scripts/check.sh"

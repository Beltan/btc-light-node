#!/usr/bin/env bash
# Does the unmodified indexer store the same data from this pruned node as from Flare's full node?
# Both nodes follow one regtest chain (made by make_chain.py on Flare's node), ours is pruned past the blocks that
# created the spent outputs, then Flare's indexer image indexes each node into its own database and the two databases
# are compared row by row. Uses the repo's docker-compose.yaml, bitcoin.conf and setup.sh as they are.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd); repo=$(dirname "$here"); tmp=$here/tmp

FLARE_NODE=ghcr.io/flare-foundation/connected-chains-docker/bitcoind:v30.0@sha256:597de43e5354326449af50b2d60484344ad6208ed3f81be74373cdd7f83d3e6b
INDEXER=ghcr.io/flare-foundation/verifier-utxo-indexer:v1.1.2@sha256:87bf6348d24f1a673368f620a19460f59f0911430cffce860592cf12cfb978ff
POSTGRES=postgres:18@sha256:52e6ffd11fddd081ae63880b635b2a61c14008c17fc98cdc7ce5472265516dd0
HOST=172.17.0.1 OURS_PORT=28332 FLARE_PORT=28333 FLARE_P2P=28444
FIRST=1000   # the indexer starts after this block; make_chain.py spends outputs of blocks 1..30 above it

work=$tmp/repo
compose() { docker compose -p btc-light-test --project-directory "$work" -f "$work/docker-compose.yaml" "$@"; }
cleanup() {
  docker rm -fv btclt-flare btclt-ix-ours btclt-ix-flare btclt-db-ours btclt-db-flare >/dev/null 2>&1 || true
  [ -f "$work/docker-compose.yaml" ] && compose down -v >/dev/null 2>&1 || true
  docker network rm btclt >/dev/null 2>&1 || true
  rm -rf "$tmp"
}
finish() {
  local code=$?
  [ $code -eq 0 ] || { echo "== last lines of the pruned node's log"; compose logs --no-log-prefix --tail 15 2>/dev/null; } || true
  cleanup; exit $code
}
trap finish EXIT; cleanup
mkdir -p "$work"; cp -r "$repo"/{Dockerfile,.dockerignore,docker-compose.yaml,bitcoin.conf,.env.example,scripts} "$work"

echo "== nodes"
docker run -d --name btclt-flare -p $HOST:$FLARE_PORT:8332 -p $HOST:$FLARE_P2P:18444 --entrypoint /opt/bitcoin/bin/bitcoind \
  "$FLARE_NODE" -regtest -txindex=1 -server -datadir=/tmp -rpcbind=0.0.0.0 -rpcport=8332 -rpcallowip=0.0.0.0/0 \
  -rpcuser=test -rpcpassword=test >/dev/null
printf '\n[regtest]\nconnect=%s:%s\nfastprune=1\n' $HOST $FLARE_P2P >> "$work/bitcoin.conf"
sed -e 's/^CHAIN=.*/CHAIN=regtest/' -e 's/^PRUNE_MB=.*/PRUNE_MB=1/' -e "s/^RPC_PORT=.*/RPC_PORT=$OURS_PORT/" "$repo/.env.example" > "$work/.env"
"$work/scripts/setup.sh" >/dev/null
compose up -d   # builds the image only if it is missing: after editing the Dockerfile run `docker compose build` first
password=$(sed -n 's/^RPC_PASSWORD=//p' "$work/.env")

python3 "$here/make_chain.py" "http://test:test@$HOST:$FLARE_PORT" "http://indexer:$password@$HOST:$OURS_PORT" $FIRST

echo "== indexers"
docker network create btclt >/dev/null
index() { # name, node port, user, password
  docker run -d --name "btclt-db-$1" --network btclt -e POSTGRES_DB=db -e POSTGRES_USER=db -e POSTGRES_PASSWORD=db "$POSTGRES" >/dev/null
  until docker exec "btclt-db-$1" pg_isready -h 127.0.0.1 -U db -d db >/dev/null 2>&1; do sleep 1; done
  local env=(--network btclt -e DJANGO_SETTINGS_MODULE=project.settings.remote -e SECRET_KEY=unused -e ALLOWED_HOST='*' -e CORS_ALLOWED_ORIGINS=https://172.17.0.1
    -e DB_NAME=db -e DB_USER=db -e DB_PASSWORD=db -e DB_HOST="btclt-db-$1" -e DB_PORT=5432
    -e SOURCE_NAME=btc -e NODE_RPC_URL="http://$HOST:$2" -e AUTH_USERNAME="$3" -e AUTH_PASSWORD="$4"
    -e INITIAL_BLOCK_HEIGHT=$FIRST -e NUMBER_OF_BLOCK_CONFIRMATIONS=6 -e PRUNE_KEEP_DAYS=15 -e INDEXER_POLL_INTERVAL=2)
  docker run --rm "${env[@]}" "$INDEXER" django-management migrate >/dev/null
  docker run -d --name "btclt-ix-$1" "${env[@]}" "$INDEXER" django-management block_indexing >/dev/null
}
index ours $OURS_PORT indexer "$password" & a=$!; index flare $FLARE_PORT test test & b=$!
wait $a && wait $b || { echo "FAIL: an indexer did not start"; exit 1; }

sql() { docker exec "btclt-db-$1" psql -U db -d db -Atc "$2"; }
target=$(($(docker exec btclt-flare /opt/bitcoin/bin/bitcoin-cli -regtest -datadir=/tmp -rpcuser=test -rpcpassword=test -rpcport=8332 getblockcount) - 6))
for n in ours flare; do
  for _ in $(seq 90); do
    [ "$(sql $n 'select latest_indexed_height from utxo_indexer_tipsyncstate' 2>/dev/null)" = "$target" ] && continue 2
    sleep 1
  done
  echo "FAIL: the $n indexer did not reach block $target"; docker logs --tail 15 "btclt-ix-$n"; exit 1
done

echo "== databases (blocks $((FIRST + 1))..$target)"
for t in utxoblock utxotransaction transactioninput transactioninputcoinbase transactionoutput; do
  for n in ours flare; do sql $n "select to_jsonb(t) - 'id' from utxo_indexer_$t t order by 1" > "$tmp/$n.$t"; done
  rows=$(wc -l < "$tmp/flare.$t")
  [ "$rows" -gt 0 ] && cmp -s "$tmp/ours.$t" "$tmp/flare.$t" || { echo "FAIL: $t differs"; diff "$tmp/ours.$t" "$tmp/flare.$t" | head -5; exit 1; }
  echo "  $t: $rows rows, identical"
done
echo "  spent output types: $(sql ours "select string_agg(distinct script_key_type, ', ') from utxo_indexer_transactioninput")"
echo "  restarts of the indexer on our node: $(docker inspect -f '{{.RestartCount}}' btclt-ix-ours)"

echo "== scripts/check.sh"
"$work/scripts/check.sh"
echo "PASS"

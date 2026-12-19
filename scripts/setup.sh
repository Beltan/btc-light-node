#!/usr/bin/env bash
# Creates .env and the RPC login. Safe to run again: an existing .env and password are kept.
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077

[ -f .env ] || cp .env.example .env
set -a; . ./.env; set +a

if [ -z "${RPC_PASSWORD:-}" ]; then
  RPC_PASSWORD=$(openssl rand -hex 32)
  sed -i "s/^RPC_PASSWORD=.*/RPC_PASSWORD=$RPC_PASSWORD/" .env
fi

# Same format as Bitcoin Core's share/rpcauth/rpcauth.py: user:salt$HMAC-SHA256(salt, password)
salt=$(openssl rand -hex 16)
hash=$(printf %s "$RPC_PASSWORD" | openssl dgst -sha256 -hmac "$salt" | awk '{print $NF}')
[ -d rpcauth.conf ] && { echo "rpcauth.conf is a directory (docker created it before setup ran): remove it and run again" >&2; exit 1; }
printf 'rpcauth=%s:%s$%s\n' "$RPC_USER" "$salt" "$hash" > rpcauth.conf
mkdir -p snapshot
# The container runs as uid 65532. The file holds a salted hash, not the password.
chmod 644 rpcauth.conf; chmod 755 snapshot; chmod 600 .env

cat <<TXT
Ready. Restart the node if it was already running, because the login hash is new.

In fdc-suite-deployment/.env:
  BTC_NODE_URL=http://$RPC_BIND:$RPC_PORT
  BTC_NODE_USERNAME=$RPC_USER
  BTC_NODE_PASSWORD=<RPC_PASSWORD from $PWD/.env>
TXT

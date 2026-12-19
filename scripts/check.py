"""Runs inside the indexer's image (see check.sh)."""
import os
import sys

import django
from requests import Session
from requests.auth import HTTPBasicAuth

os.environ["DJANGO_SETTINGS_MODULE"] = "project.settings.common"
django.setup()

from client.btc_client import BtcClient
from configuration.config import config
from utxo_indexer.models.types import PrevoutResponse, VinResponse

CONFIRMATIONS = 6
FRESH_DB_BLOCKS = int(15 * 24 * 3600 * 1.5 / 600)  # indexer_client.py with PRUNE_KEEP_DAYS=15

session = Session()
session.auth = HTTPBasicAuth(config.AUTH_USERNAME, config.AUTH_PASSWORD)
client = BtcClient.default()

try:
    response = client._post(session, {"jsonrpc": "1.0", "id": "check", "method": "getblockchaininfo", "params": []})
except Exception as e:
    sys.exit(f"NOT READY: no answer from {config.NODE_RPC_URL}: {type(e).__name__}")
if response.status_code == 401:
    sys.exit("NOT READY: the node refused the login (restart it after setup.sh)")
info = response.json()
if info.get("error"):
    sys.exit(f"NOT READY: {info['error']['message']}")
info = info["result"]

tip = client.get_block_height(session)
lowest = info.get("pruneheight", 0)
print(f"{client.get_network_info(session)}")
print(f"chain {info['chain']}, block {tip} of {info['headers']}, {info['size_on_disk'] / 1e9:.1f} GB on disk")
if background := info.get("backgroundvalidation"):
    print(f"started from the snapshot at block {background['snapshotheight']}; the blocks below it are not validated")
if info["initialblockdownload"] or tip < info["headers"] - 2:
    sys.exit("NOT READY: still syncing. Keep the indexer on its current node: it crashes on one behind its database")


def read(height: int) -> bool:
    try:
        block = client.get_block_by_hash(session, client.get_block_hash_from_height(session, height))
    except (KeyError, TypeError):
        print(f"block {height}: not available")
        return False
    inputs = [vin for tx in block.tx for vin in tx.vin if isinstance(vin, VinResponse)]
    missing = sum(not isinstance(vin.prevout, PrevoutResponse) for vin in inputs)
    print(f"block {height}: {len(block.tx)} transactions, {len(inputs)} inputs, {missing} without the spent output")
    return missing == 0


newest = tip - CONFIRMATIONS
if not all([read(newest), read(max(newest - 100, lowest, 1))]):
    sys.exit("NOT READY")
print("READY for the indexer")

# Right after a snapshot the node has no blocks below it, whatever pruneheight says, so ask for the block itself.
fresh = max(tip - FRESH_DB_BLOCKS, 1)
if read(fresh):
    print(f"a new indexer database also works (it would start at block {fresh})")
else:
    print(f"a new indexer database does NOT work yet: it would start at block {fresh}")

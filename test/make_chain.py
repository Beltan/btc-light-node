"""Builds the test chain on the full node and waits for the pruned node to follow it (standard library only)."""
import json
import sys
import time
from base64 import b64encode
from urllib.error import HTTPError
from urllib.parse import urlsplit
from urllib.request import Request, urlopen

FULL, PRUNED, FIRST = sys.argv[1], sys.argv[2], int(sys.argv[3])
# Public regtest keys (private keys 1 and 2).
K1, K2 = "cMahea7zqjxrtgAbB7LSGbcQUr1uX1ojuat9jZodMN87JcbXMTcA", "cMahea7zqjxrtgAbB7LSGbcQUr1uX1ojuat9jZodMN87K7XCyj5v"


def rpc(url, method, *params):
    u = urlsplit(url)
    login = b64encode(f"{u.username}:{u.password}".encode()).decode()
    body = json.dumps({"id": 1, "method": method, "params": params}).encode()
    try:
        with urlopen(Request(f"http://{u.hostname}:{u.port}", body, {"Authorization": f"Basic {login}"}), timeout=60) as r:
            return json.load(r)["result"]
    except HTTPError as e:
        raise RuntimeError(f"{method}: {e.code} {e.read().decode()[:300]}") from None


def wait(what, ready, seconds=120):
    end = time.time() + seconds
    while time.time() < end:
        try:
            if ready():
                return
        except (OSError, RuntimeError):
            pass
        time.sleep(0.5)
    sys.exit(f"FAIL: timed out waiting for {what}")


def descriptor(d):
    return rpc(FULL, "getdescriptorinfo", d)


def mine(d, n=1):
    return rpc(FULL, "generatetodescriptor", n, d)


wait("the full node", lambda: rpc(FULL, "getblockcount") == 0)
wait("the pruned node", lambda: rpc(PRUNED, "getblockcount") == 0)

ANYONE = "raw(51)"
KINDS = [f"pk({K1})", f"pkh({K1})", f"wpkh({K1})", f"sh(wpkh({K1}))", f"multi(1,{K1},{K2})", f"wsh(multi(2,{K1},{K2}))",
         f"sh(multi(2,{K1},{K2}))", f"tr({K1})", ANYONE, "raw(51024e73)"]
checked = [f"{d}#{descriptor(d)['checksum']}" for d in KINDS]

# Blocks 1..30: three rounds of one block reward per output type. They are pruned later.
rewards = []
for _ in range(3):
    for kind, d in zip(KINDS, checked):
        block = rpc(FULL, "getblock", mine(d)[0], 2)
        rewards.append((kind, block["tx"][0]["txid"], block["tx"][0]["vout"][0]))
anyone = checked[KINDS.index(ANYONE)]
mine(anyone, FIRST + 20 - rpc(FULL, "getblockcount"))

ADDRESSES = [rpc(FULL, "deriveaddresses", f"{public}#{descriptor(public)['checksum']}")
             for public in (descriptor(d)["descriptor"].split("#")[0] for d in KINDS[1:4] + KINDS[5:8])]
ADDRESSES = [a[0] for a in ADDRESSES]


def redeem(kind, spk):
    """What signing a script-hash output needs besides the keys."""
    inner = kind.split("(", 1)[1][:-1]
    if kind.startswith("sh(wpkh"):
        return {"redeemScript": rpc(FULL, "validateaddress", rpc(FULL, "deriveaddresses", public_of(f"wpkh({K1})"))[0])["scriptPubKey"]}
    if kind.startswith(("sh(", "wsh(")):
        script = rpc(FULL, "createmultisig", 2, [KEY1, KEY2], "legacy")["redeemScript"]
        return {"redeemScript" if kind.startswith("sh(") else "witnessScript": script}
    return {}


def public_of(d):
    return descriptor(d)["descriptor"]


KEY1, KEY2 = (public_of(f"pk({k})").split("(")[1].split(")")[0] for k in (K1, K2))


def spend(coins, outputs):
    raw = rpc(FULL, "createrawtransaction", [{"txid": t, "vout": o["n"]} for _, t, o in coins], outputs)
    previous = [{"txid": t, "vout": o["n"], "scriptPubKey": o["scriptPubKey"]["hex"], "amount": o["value"], **redeem(k, o)}
                for k, t, o in coins]
    signed = rpc(FULL, "signrawtransactionwithkey", raw, [K1, K2], previous)
    unsigned = {e["txid"] for e in signed.get("errors", [])} - {t for k, t, _ in coins if k.startswith("raw(")}
    if unsigned:
        raise RuntimeError(f"not signed: {[k for k, t, _ in coins if t in unsigned]} {signed['errors'][0]['error']}")
    return signed["hex"]


reference = "464250526641000100000000000000000000000000000000000000000000abcd"  # a Flare payment reference
spendable = [r for r in rewards if not r[0].startswith("tr(")]
batch = len(KINDS) - 1
first, second, third = spendable[:batch], spendable[batch:2 * batch], spendable[2 * batch:]

# One transaction per type, with a payment reference.
rpc(FULL, "generateblock", anyone, [spend([c], [{ADDRESSES[i % 6]: 20}, {"data": reference}, {ADDRESSES[(i + 1) % 6]: 4.12345678}])
                                    for i, c in enumerate(first)])
# One transaction spending every type at once.
rpc(FULL, "generateblock", anyone, [spend(second, [{a: 1.5} for a in ADDRESSES] + [{"data": reference}])])
# An output created and spent in the same block.
parent = spend(third, [{ADDRESSES[1]: 30}, {ADDRESSES[0]: 0.00000001}])
made = rpc(FULL, "decoderawtransaction", parent)
child = spend([(KINDS[2], made["txid"], made["vout"][0])], [{ADDRESSES[5]: 29.99}])
rpc(FULL, "generateblock", anyone, [parent, child])
mine(anyone, 30)

tip = rpc(FULL, "getbestblockhash")
wait("the pruned node to sync", lambda: rpc(PRUNED, "getbestblockhash") == tip)
pruned_to = rpc(PRUNED, "pruneblockchain", 700)
try:
    rpc(PRUNED, "getblock", rpc(PRUNED, "getblockhash", 1), 3)
    sys.exit("FAIL: block 1 was not pruned")
except RuntimeError as e:
    assert "pruned data" in str(e), e
print(f"  chain of {rpc(FULL, 'getblockcount')} blocks; ours is pruned up to {pruned_to}, the spent rewards are in blocks 1-30")

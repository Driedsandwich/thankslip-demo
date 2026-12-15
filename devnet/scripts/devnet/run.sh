#!/usr/bin/env bash
set -Eeuo pipefail
shopt -s inherit_errexit
umask 077

files=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)
[[ $# == 2 ]] || { printf 'Usage: %s SCRATCH EVIDENCE\n' "$0" >&2; exit 2; }
scratch=$(realpath -m -- "$1")
evidence=$(realpath -m -- "$2")
case "$scratch/" in "$files/"*) echo "Use a scratch directory outside $files" >&2; exit 2;; esac
case "$evidence/" in "$scratch/"*) echo 'Use a separate evidence directory' >&2; exit 2;; esac
[[ $(uname -sm) == 'Linux x86_64' ]] || { echo 'These assets require Linux x86_64' >&2; exit 2; }
for tool in curl jq node npm python3 openssl sha256sum tar; do command -v "$tool" >/dev/null; done
mkdir -- "$scratch"
mkdir -p -- "$evidence"
[[ -z $(find "$evidence" -mindepth 1 -maxdepth 1 -print -quit) ]] ||
  { echo "Evidence directory must be empty: $evidence" >&2; exit 2; }

pids=()
names=()
cleanup() {
  local status=$? pid i j
  trap - EXIT
  for ((i=${#pids[@]}-1; i>=0; i--)); do
    kill -TERM "${pids[i]}" 2>/dev/null || true
  done
  for i in "${!pids[@]}"; do
    pid=${pids[i]}
    for ((j=0; j<50; j++)); do
      kill -0 "$pid" 2>/dev/null || break
      sleep 0.1
    done
    if kill -0 "$pid" 2>/dev/null; then
      printf '%s (PID %s) still alive after SIGTERM; sending SIGKILL\n' "${names[i]}" "$pid"
      kill -KILL "$pid" 2>/dev/null || true
    fi
    wait "$pid" 2>/dev/null || true
    if kill -0 "$pid" 2>/dev/null; then
      printf '%s (PID %s) still alive\n' "${names[i]}" "$pid"
      status=1
    else
      printf '%s (PID %s) stopped\n' "${names[i]}" "$pid"
    fi
  done
  exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'printf "Step failed at %s:%s (exit %s)\n" "${BASH_SOURCE[0]}" "$LINENO" "$?" >&2' ERR

section() { printf '\n[%s] %s\n' "$(date -u +%FT%TZ)" "$*"; }
fail() { printf '%s\n' "$*" >&2; exit 1; }
quote() { printf '+' >&2; printf ' %q' "$@" >&2; printf '\n' >&2; }

source "$files/scripts/devnet/http.sh"

section 'Tools and app checks'
node --version
npm --version
python3 --version
(
  cd "$files/app"
  export npm_config_cache="$scratch/npm-cache"
  quote npm ci --ignore-scripts
  npm ci --ignore-scripts
  quote npm test
  npm test
  quote npm run build
  npm run build
)

section 'T1: obtain and verify official release archives'
mkdir -p "$scratch"/{bin,node-a/ckb,node-b/ckb,ckb}
(
  cd "$scratch"
  ckb_archive=ckb_v0.210.0_x86_64-unknown-linux-gnu.tar.gz
  fnn_archive=fnn_v0.11.0-rc1-x86_64-linux-portable.tar.gz
  source_archive=fiber-v0.11.0-rc1-source.tar.gz
  fetch() {
    quote curl -fsSL -o "$1" "$2"
    curl -fsSL -o "$1" "$2"
  }
  fetch "$ckb_archive" "https://github.com/nervosnetwork/ckb/releases/download/v0.210.0/$ckb_archive"
  fetch "$fnn_archive" "https://github.com/nervosnetwork/fiber/releases/download/v0.11.0-rc1/$fnn_archive"
  fetch "$source_archive" https://api.github.com/repos/nervosnetwork/fiber/tarball/v0.11.0-rc1
  sha256sum "$ckb_archive" "$fnn_archive" "$source_archive"
  sha256sum -c <<EOF
68a94c191109bae172f8dcb71828dbdf0383e2c314e0658743db217472b27bdf  $ckb_archive
58cbd37ec4aaa802e59aa6443974e449ab81a361998fac8de878146cfc2d0bb9  $fnn_archive
f5cfb142fb4c4d4e996a82fa79ca2853a027115faf3b3ec153d7691236f5aba8  $source_archive
EOF
  tar -xzf "$ckb_archive" -C bin --strip-components=1 "${ckb_archive%.tar.gz}/ckb"
  tar -xzf "$fnn_archive" -C bin fnn
  release=nervosnetwork-fiber-7a61b74
  mkdir -p ckb/specs/contracts
  for contract in auth funding-lock commitment-lock simple_udt xudt_rce; do
    tar -xOzf "$source_archive" "$release/tests/deploy/contracts/$contract" > "ckb/specs/contracts/$contract"
  done
  tar -xOzf "$source_archive" "$release/tests/nodes/deployer/dev.toml" > fiber-dev.toml
  sha256sum bin/{ckb,fnn} ckb/specs/contracts/*
  bin/ckb --version
  bin/fnn --version
)
ckb="$scratch/bin/ckb"
fnn="$scratch/bin/fnn"
ckb_url=http://127.0.0.1:18114
a_url=http://127.0.0.1:18116
b_url=http://127.0.0.1:18117
admin=http://127.0.0.1:18123
public=http://127.0.0.1:18124
sqlite="$scratch/app.sqlite"

section 'Initialize devnet and generate local node wallet keys'
python3 - <<'PY_PORTS'
import socket
for port in (18114, 18115, 18116, 18117, 18123, 18124, 18126, 18127):
    with socket.socket() as listener:
        try:
            listener.bind(("127.0.0.1", port))
        except OSError as error:
            raise SystemExit(f"127.0.0.1:{port}: {error}") from error
PY_PORTS
node --input-type=module - "$scratch" <<'JS' | python3 -c '
import hashlib, sys
for pubkey in sys.stdin:
    digest = hashlib.blake2b(bytes.fromhex(pubkey.strip()), digest_size=32, person=b"ckb-default-hash")
    print("0x" + digest.digest()[:20].hex())
' > "$scratch/lock-args"
import { createECDH } from 'node:crypto';
import { writeFileSync } from 'node:fs';
for (const node of ['node-a', 'node-b']) {
  const key = createECDH('secp256k1');
  key.generateKeys();
  writeFileSync(`${process.argv[2]}/${node}/ckb/key`, key.getPrivateKey('hex').padStart(64, '0') + '\n', {
    mode: 0o600,
    flag: 'wx',
  });
  console.log(key.getPublicKey('hex', 'compressed'));
}
JS
mapfile -t locks < "$scratch/lock-args"
quote "$ckb" init -C "$scratch/ckb" --chain dev --rpc-port 18114 --p2p-port 18115 --ba-arg "${locks[0]}"
"$ckb" init -C "$scratch/ckb" --chain dev --rpc-port 18114 --p2p-port 18115 --ba-arg "${locks[0]}"
python3 - "$scratch" "${locks[@]}" <<'PY'
import re, sys
from pathlib import Path
root = Path(sys.argv[1])
spec = (root / "fiber-dev.toml").read_text().replace("../../deploy/contracts/", "contracts/")
for issued_lock, new_lock in zip(("0xc8328aabcd9b9e8e64fbc566c4385c3bdeb219d7",
                                  "0x470dcdc5e44064909650113a274b3b36aecb6dc7"), sys.argv[2:], strict=True):
    old = 'lock.args = "' + issued_lock + '"'
    assert spec.count(old) == 1
    spec = spec.replace(old, 'lock.args = "' + new_lock + '"')
(root / "ckb/specs/dev.toml").write_text(spec)
for name, pattern, replacement in (
    ("ckb.toml", "/ip4/0.0.0.0/tcp/18115", "/ip4/127.0.0.1/tcp/18115"),
    ("ckb-miner.toml", r"(?m)^value = \d+$", "value = 500"),
):
    path = root / "ckb" / name
    config, changed = re.subn(pattern, replacement, path.read_text())
    assert changed == 1, name
    path.write_text(config)
PY
openssl rand -hex 32 > "$scratch/fnn-key-password"

start() {
  local name=$1
  shift
  quote "$@"
  "$@" > "$scratch/$name.log" 2>&1 &
  pids+=("$!")
  names+=("$name")
}

start ckb env -i PATH="$PATH" "$ckb" run -C "$scratch/ckb" --indexer
wait_port 18114 ckb "${pids[-1]}"
start miner env -i PATH="$PATH" "$ckb" miner -C "$scratch/ckb"
chain=$(rpc "$ckb_url" get_block_hash '["0x0"]' | jq -er .)
printf '%s\n' "$chain" > "$evidence/genesis-hash.txt"
rpc "$ckb_url" get_blockchain_info | save blockchain-info.json
for idx in 0 1; do
  lock_params=$(jq -cn --arg args "${locks[idx]}" '[{script:{code_hash:"0x9bd7e06f3ecf4be0f2fcd2188b23f1b9fcc88e5d4b65a8637b17723bbda3cce8",hash_type:"type",$args},script_type:"lock",script_search_mode:"exact"},"asc","0x1"]')
  indexed=$(poll "$ckb_url" get_cells "$lock_params" 'any(.objects[]; .block_number == "0x0")')
  printf '%s\n' "$indexed" | save "genesis-wallet-$idx.json"
done

for role in a b; do
  if [[ $role == a ]]; then rpc_port=18116; p2p_port=18126; else rpc_port=18117; p2p_port=18127; fi
  cat > "$scratch/node-$role/config.yml" <<EOF
fiber:
  chain: "$scratch/ckb/specs/dev.toml"
  listening_addr: "/ip4/127.0.0.1/tcp/$p2p_port"
  announce_listening_addr: true
  announce_private_addr: true
  announced_node_name: "devnet-$role"
  bootnode_addrs: []
  sync_network_graph: false
  min_outbound_peers: 0
  gossip_store_maintenance_interval_ms: 1000
  gossip_network_maintenance_interval_ms: 1000
rpc:
  listening_addr: 127.0.0.1:$rpc_port
  enabled_modules: [channel, payment, info, invoice, peer]
ckb:
  rpc_url: "$ckb_url"
  tx_tracing_polling_interval_ms: 300
services: [fiber, rpc, ckb]
EOF
  start "fnn-$role" env -i PATH="$PATH" RUST_LOG=info bash -c '
    export FIBER_SECRET_KEY_PASSWORD="$(cat "$1")"
    shift
    exec "$@"
  ' fnn "$scratch/fnn-key-password" "$fnn" -c "$scratch/node-$role/config.yml" -d "$scratch/node-$role"
  wait_port "$rpc_port" "fnn-$role" "${pids[-1]}"
done

rpc "$a_url" node_info | save a-info.json
rpc "$b_url" node_info | save b-info.json
for role in a b; do jq -e --arg chain "$chain" '.chain_hash == $chain' "$evidence/$role-info.json" >/dev/null; done
b_pubkey=$(jq -er .pubkey "$evidence/b-info.json")
b_addr=$(jq -er '.addresses[] | select(startswith("/ip4/127.0.0.1/tcp/18127/p2p/"))' "$evidence/b-info.json")
rpc "$a_url" connect_peer "$(jq -cn --arg address "$b_addr" '[{$address}]')" | save connect-peer.json
poll "$a_url" list_peers '[]' '(.peers | length) == 1' | save a-peers.json
poll "$b_url" list_peers '[]' '(.peers | length) == 1' | save b-peers.json
rpc "$a_url" open_channel "$(jq -cn --arg pubkey "$b_pubkey" '[{$pubkey, public:false, funding_amount:"0x4a817c800"}]')" | save open-channel.json
poll "$a_url" list_channels '[{}]' 'any(.channels[]; .state.state_name == "ChannelReady")' | save a-channel.json
poll "$b_url" list_channels '[{}]' 'any(.channels[]; .state.state_name == "ChannelReady")' | save b-channel.json
jq -es '.[0].channels[0].channel_id == .[1].channels[0].channel_id' "$evidence/"{a,b}-channel.json >/dev/null
outpoint=$(jq -er '.channels[0].channel_outpoint' "$evidence/a-channel.json")
rpc "$ckb_url" get_transaction "$(jq -cn --arg tx "${outpoint:0:66}" '[$tx,"0x1"]')" | save funding-transaction.json
jq -e '.tx_status.status == "committed"' "$evidence/funding-transaction.json" >/dev/null
rpc "$ckb_url" get_tip_block_number | save ckb-tip.json

section 'T2: direct Fiber RPC payment (0.01 CKB)'
new_invoice 0xf4240 'Direct devnet smoke payment' | save direct-invoice.json
direct_hash=$(jq -er .invoice.data.payment_hash "$evidence/direct-invoice.json")
direct_invoice=$(jq -er .invoice_address "$evidence/direct-invoice.json")
rpc "$a_url" send_payment "$(jq -cn --arg invoice "$direct_invoice" '[{$invoice}]')" | save direct-dispatch.json
verify_payment direct "$direct_hash"

section 'T3: app payout through FiberRpcAdapter (0.02 CKB)'
pushd "$files/app" >/dev/null
start app env -i PATH="$PATH" FIBER_MODE=rpc FIBER_NETWORK=devnet FIBER_RPC_URL="$a_url" \
  FIBER_DEVNET_CHAIN_HASH="$chain" SQLITE_PATH="$sqlite" ADMIN_PORT=18123 PUBLIC_PORT=18124 \
  ADMIN_ORIGIN="$admin" PUBLIC_ORIGIN="$public" node dist/server/main.js
popd >/dev/null
wait_port 18123 app "${pids[-1]}"
wait_port 18124 app "${pids[-1]}"
cat "$scratch/app.log"
app_json "$admin/api/meta" | save app-meta.json
jq -e '.mode == "rpc" and .simulated == false and .paymentLabel == "FIBER RPC"' "$evidence/app-meta.json" >/dev/null
app_json "$admin/api/campaigns" '{"title":"Fiber devnet survey","question":"Did your reward arrive?","reward":"0.02","budget":"0.02","asset":"CKB","approval":"manual"}' | save campaign.json
campaign=$(jq -er .data.id "$evidence/campaign.json")
admin_campaign="$admin/api/campaigns/$campaign"
invite=$(app_json "$admin_campaign/invitations" '{}')
printf '%s\n' "$invite" | jq 'del(.data.code) | .data.url |= split("#")[0]' | save invitation.json
code=$(jq -er .data.code <<< "$invite")

new_invoice 0x1e8480 'Campaign payout from the survey app' | save app-invoice.json
app_hash=$(jq -er .invoice.data.payment_hash "$evidence/app-invoice.json")
invoice=$(jq -er .invoice_address "$evidence/app-invoice.json")
[[ "$app_hash" != "$direct_hash" ]]
app_json "$public/api/surveys/$campaign/submit" "$(jq -cn --arg code "$code" --arg invoice "$invoice" \
  '{method:"invoice",answer:"Submitted a devnet reward invoice.",$code,$invoice}')" | save submission.json
jq -e '.data.status == "awaiting_review"' "$evidence/submission.json" >/dev/null
response=$(jq -er .data.id "$evidence/submission.json")
app_json "$admin_campaign/responses/$response/approve" '{}' | save approval.json
verify_payment app "$app_hash"
for ((i=0; i<30; i++)); do
  detail=$(app_json "$admin_campaign")
  status=$(jq -er '.data.responses[0].status' <<< "$detail")
  [[ $status != failed ]] || fail "App payment failed: $detail"
  [[ $status != paid ]] || break
  sleep 1
done
printf '%s\n' "$detail" | save final-campaign.json
updated=$(jq -er .last_updated_at "$evidence/app-payment.json")
paid_at=$(node -p 'new Date(Number(process.argv[1])).toISOString()' "$updated")
jq -e --arg hash "$app_hash" --arg time "$paid_at" \
  '.simulated == false and (.data.responses | length) == 1 and
   (.data.responses[0] | .status == "paid" and .paymentHash == $hash and .paidAt == $time)' \
  "$evidence/final-campaign.json" >/dev/null
quote curl --noproxy '*' -fsS "$admin_campaign/ledger.csv"
curl --noproxy '*' -fsS -D "$evidence/ledger-headers.txt" "$admin_campaign/ledger.csv" | tee "$evidence/ledger.csv"
python3 - "$evidence/ledger.csv" "$app_hash" "$paid_at" <<'PY'
import csv, sys
with open(sys.argv[1], newline="") as source:
    rows = list(csv.reader(source))
assert len(rows) == 2, rows
assert all(token in rows[1] for token in ("FIBER RPC", "0.02", "CKB", *sys.argv[2:])), rows
PY
node --input-type=module - "$sqlite" "$app_hash" "$paid_at" <<'JS' | save sqlite-proof.json
import assert from 'node:assert/strict';
import { DatabaseSync } from 'node:sqlite';
const db = new DatabaseSync(process.argv[2], { readOnly: true });
const scope = db.prepare("SELECT value FROM metadata WHERE key = 'scope'").get().value;
const rows = db.prepare('SELECT id, campaignId, status, paymentHash, paidAt FROM responses').all();
const mockPayments = db.prepare('SELECT count(*) AS count FROM mock_payments').get().count;
assert.ok(scope.startsWith('rpc:Fibd:'));
assert.equal(rows.length, 1);
assert.equal(rows[0].status, 'paid');
assert.equal(rows[0].paymentHash, process.argv[3]);
assert.equal(rows[0].paidAt, process.argv[4]);
assert.equal(mockPayments, 0);
console.log(JSON.stringify({ scope, rows, mockPayments }));
db.close();
JS
rpc "$a_url" list_channels '[{}]' | save final-a-channel.json
rpc "$b_url" list_channels '[{}]' | save final-b-channel.json
section 'T1–T3 verified; shutting down'

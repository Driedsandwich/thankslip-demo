# Fiber payment proof on a local CKB devnet

On 2026-12-12 UTC, the survey app paid **0.02 devnet CKB** through its existing `FiberRpcAdapter`. Node A returned `Success`, node B's invoice returned `Paid`, and the app's SQLite row and exported CSV recorded the same payment hash and settlement time. A separate 0.01 CKB direct RPC payment established that the channel could pay before the app ran. [Execution transcript](evidence/session.log) · [Ledger CSV](evidence/ledger.csv)

## Reproduce

Use Linux x86_64 with Bash 4.3+, Node.js 24+, npm, Python 3.10+, OpenSSL, curl, jq, GNU tar and coreutils. The script uses loopback ports 18114, 18115, 18116, 18117, 18123, 18124, 18126 and 18127. It creates fresh local wallets, checks the official release archives, builds and tests the app, and stops the processes it started even if a step fails. Run from the delivered `files/` directory. The first argument must be a new scratch path outside `files/`. The second must be a new or empty evidence directory.

```bash
set -o pipefail
run_parent="$(mktemp -d "${TMPDIR:-/tmp}/fiber-devnet.XXXXXXXX")"
./scripts/devnet/run.sh "$run_parent/runtime" "$run_parent/evidence" 2>&1 | tee "$run_parent/session.log"
```

The [run script](scripts/devnet/run.sh) contains the exact initialization, node configuration, launch commands and assertions. Its [RPC and HTTP helpers](scripts/devnet/http.sh) print request payloads and stop the current run on errors. The transcript omits invoice preimages and masks the one-time survey invitation code. Fresh runs create different keys, chain and payment hashes, and timestamps.

## Versions and SHA-256

```text
$ node --version
v26.13.0
$ npm --version
11.20.0
$ python3 --version
Python 3.14.4
$ ckb --version
ckb 0.210.0 (2592ddf 2026-09-17)
$ fnn --version
fnn Fiber v0.11.0-rc1 (7a61b74 2026-11-28)
```

These are the actual download commands and archive hashes. The two executable archive hashes matched the SHA-256 values published in the corresponding GitHub releases. The release source archive supplied the official E2E devnet chain specification and the five contract blobs it references. The script extracted those files and ran project-owned commands. [CKB v0.210.0 release](https://github.com/nervosnetwork/ckb/releases/tag/v0.210.0) · [Fiber v0.11.0-rc1 release](https://github.com/nervosnetwork/fiber/releases/tag/v0.11.0-rc1) · [Fiber devnet contract provenance](https://github.com/nervosnetwork/fiber/blob/v0.11.0-rc1/tests/deploy/contracts/README.md)

```bash
curl -fsSL -o ckb_v0.210.0_x86_64-unknown-linux-gnu.tar.gz https://github.com/nervosnetwork/ckb/releases/download/v0.210.0/ckb_v0.210.0_x86_64-unknown-linux-gnu.tar.gz
curl -fsSL -o fnn_v0.11.0-rc1-x86_64-linux-portable.tar.gz https://github.com/nervosnetwork/fiber/releases/download/v0.11.0-rc1/fnn_v0.11.0-rc1-x86_64-linux-portable.tar.gz
curl -fsSL -o fiber-v0.11.0-rc1-source.tar.gz https://api.github.com/repos/nervosnetwork/fiber/tarball/v0.11.0-rc1
sha256sum ckb_v0.210.0_x86_64-unknown-linux-gnu.tar.gz fnn_v0.11.0-rc1-x86_64-linux-portable.tar.gz fiber-v0.11.0-rc1-source.tar.gz
```

```text
68a94c191109bae172f8dcb71828dbdf0383e2c314e0658743db217472b27bdf  ckb_v0.210.0_x86_64-unknown-linux-gnu.tar.gz
58cbd37ec4aaa802e59aa6443974e449ab81a361998fac8de878146cfc2d0bb9  fnn_v0.11.0-rc1-x86_64-linux-portable.tar.gz
f5cfb142fb4c4d4e996a82fa79ca2853a027115faf3b3ec153d7691236f5aba8  fiber-v0.11.0-rc1-source.tar.gz
```

Executable and contract blob hashes are also recorded in the [transcript](evidence/session.log). The bundled `ckb-cli` reported `ckb-cli 2.0.0 (80efc21 2025-12-03)` during preparation. The run used CKB and fnn directly.

## T1 · Devnet and confirmed Fiber channel

The following commands show the run's arguments. Here `scratch` denotes the runtime path in [Cleanup](#cleanup).

```bash
"$scratch/bin/ckb" init -C "$scratch/ckb" --chain dev --rpc-port 18114 --p2p-port 18115 --ba-arg 0x7680a5b154969394f9ee8058da3f329a9c7ae9c2
"$scratch/bin/ckb" run -C "$scratch/ckb" --indexer
"$scratch/bin/ckb" miner -C "$scratch/ckb"
"$scratch/bin/fnn" -c "$scratch/node-a/config.yml" -d "$scratch/node-a"
"$scratch/bin/fnn" -c "$scratch/node-b/config.yml" -d "$scratch/node-b"
```

Between initialization and startup, the script installed Fiber's E2E dev spec, relocated its contract references, and assigned its two spendable genesis allocations to freshly generated wallet lock hashes. It kept the devnet Dummy PoW and set the miner delay to 500 ms. The fnn configurations followed the E2E template with loopback listeners and the CKB, Fiber and RPC services. The Genesis Hash printed by `ckb init` was for the stock dev spec. The running chain's genesis hash below came from `get_block_hash` after installing the Fiber spec. [Fiber E2E initialization](https://github.com/nervosnetwork/fiber/blob/v0.11.0-rc1/tests/deploy/init-dev-chain.sh) · [E2E node configuration](https://github.com/nervosnetwork/fiber/blob/v0.11.0-rc1/tests/nodes/deployer/config.yml) · [CKB dev miner](https://github.com/nervosnetwork/ckb/blob/v0.210.0/docs/dev-miner.md)

| Endpoint | JSON-RPC method and `params` | Observed result |
| --- | --- | --- |
| CKB :18114 | `get_blockchain_info []` and `get_block_hash ["0x0"]` | Chain `ckb_dev`. Genesis hash `0x9ccb5d2ae995cf0a7667c40c38b00ef509c213407914e07063f02ea3a71af623`. |
| CKB :18114 | `get_cells [search_key,"asc","0x1"]` for each wallet's full lock script | Both wallets had a spendable cell at block `0x0`. A's outpoint index was `0xc`, B's was `0xd`. [A result](evidence/genesis-wallet-0.json) · [B result](evidence/genesis-wallet-1.json) |
| A :18116 and B :18117 | `node_info []` | Both reported the running CKB genesis hash. [A result](evidence/a-info.json) · [B result](evidence/b-info.json) |
| A :18116 | `connect_peer [{"address":"/ip4/127.0.0.1/tcp/18127/p2p/QmS6EnQTPwUdWXNSfR2iB81djDXyny4pckop7YReu72cbL"}]` | `null`. Both subsequent `list_peers []` results showed the other node. [A result](evidence/a-peers.json) · [B result](evidence/b-peers.json) |
| A :18116 | `open_channel [{"pubkey":"0255d2dfeb7236e6a4ce272a33821eb856cf2d43922f27b794775f8c687e68e786","public":false,"funding_amount":"0x4a817c800"}]` | A proposed 200 devnet CKB. B auto-accepted with its configured 100 CKB. Temporary ID `0x3f0b6b72c93e4d0aaa36ba4a0a90470f178e0c15dcfd3b08aaf795812771e872`. |
| A :18116 and B :18117 | `list_channels [{}]` | Both reported `ChannelReady`, `enabled: true` and channel ID `0xe67040315c7ff40b5ae8832338331061b73b5eb80b8269aac6a6d9fc8e8d11be`. [A result](evidence/a-channel.json) · [B result](evidence/b-channel.json) |
| CKB :18114 | `get_transaction ["0x8e8c40c7d3c9f1083512885fa5ea5ade6e5b86b5364ba1d83cb1f5275bcbcbae","0x1"]` and `get_tip_block_number []` | Funding transaction `committed` at block `0xb`, with chain tip `0x10` at lookup. [Transaction result](evidence/funding-transaction.json) · [Miner's block 11 log](evidence/miner-block-11.txt) |

The published RPC definitions are pinned to the tested release. [Fiber RPC reference](https://github.com/nervosnetwork/fiber/blob/v0.11.0-rc1/crates/fiber-lib/src/rpc/README.md)

## T2 · Direct RPC payment

B's `new_invoice [{"amount":"0xf4240","description":"Direct devnet smoke payment","currency":"Fibd","expiry":"0xe10"}]` created the invoice for **1,000,000 shannons (0.01 CKB)**. A's `send_payment [{"invoice":"<invoice_address from B>"}]` returned `Created`. A's `get_payment [{"payment_hash":"0xa5ef08bd3428163cd84442c736ca9e12cd3b3f03d39b86001fbbc9538a7287e2"}]` later returned `Success` and fee `0x0`. B's `get_invoice` with the same hash returned `Paid`. [Invoice](evidence/direct-invoice.json) · [Dispatch](evidence/direct-dispatch.json) · [Payer result](evidence/direct-payment.json) · [Recipient result](evidence/direct-received.json)

| Event | Fiber timestamp | UTC |
| --- | --- | --- |
| B issued invoice | `0x1a26ac47f71` | 2026-12-12 14:59:52.305 |
| A created payment | `0x1a26ac47fa0` | 2026-12-12 14:59:52.352 |
| A last updated the successful payment | `0x1a26ac47fdf` | 2026-12-12 14:59:52.415 |

## T3 · App campaign payout

The script built the copied app and started the compiled Express entry point from `files/app`. It passed this configuration with an empty inherited environment except for `PATH`.

```bash
FIBER_MODE=rpc FIBER_NETWORK=devnet FIBER_RPC_URL=http://127.0.0.1:18116 \
FIBER_DEVNET_CHAIN_HASH=0x9ccb5d2ae995cf0a7667c40c38b00ef509c213407914e07063f02ea3a71af623 \
SQLITE_PATH="$scratch/app.sqlite" ADMIN_PORT=18123 PUBLIC_PORT=18124 \
ADMIN_ORIGIN=http://127.0.0.1:18123 PUBLIC_ORIGIN=http://127.0.0.1:18124 \
node dist/server/main.js
```

1. `GET /api/meta` reported `mode: "rpc"`, `simulated: false` and `paymentLabel: "FIBER RPC"`. `POST /api/campaigns` created **Fiber devnet survey** with manual approval, a 0.02 CKB reward and a 0.02 CKB budget. `POST /api/campaigns/<id>/invitations` issued one invitation. [App metadata](evidence/app-meta.json) · [Campaign](evidence/campaign.json)
2. B's `new_invoice [{"amount":"0x1e8480","description":"Campaign payout from the survey app","currency":"Fibd","expiry":"0xe10"}]` returned the invoice for **2,000,000 shannons (0.02 CKB)**. `POST /api/surveys/<id>/submit` sent the invitation code and invoice through the respondent API, which returned HTTP 201 and `awaiting_review`. The app verified the invoice with `parse_invoice` on A through the adapter. [Invoice](evidence/app-invoice.json) · [Submitted response](evidence/submission.json)
3. `POST /api/campaigns/<id>/responses/<responseId>/approve` returned HTTP 200 and `pending` after the adapter dispatched payment to A. A's `get_payment` returned `Success` and fee `0x0`. B's `get_invoice` returned `Paid`. The app reconciled the payment and returned `paid` with a remaining budget of `0`. [Approval](evidence/approval.json) · [Payer result](evidence/app-payment.json) · [Recipient result](evidence/app-received.json) · [Final campaign](evidence/final-campaign.json)
4. The SQLite `responses` table contained one `paid` row and the `mock_payments` table contained zero rows. The CSV returned HTTP 200 with `X-Payment-Mode: FIBER RPC`. The CSV, SQLite, A and B all agreed on the hash below. [SQLite query output](evidence/sqlite-proof.json) · [HTTP headers](evidence/ledger-headers.txt)

| Event | Fiber timestamp | UTC |
| --- | --- | --- |
| B issued invoice | `0x1a26ac485c3` | 2026-12-12 14:59:53.923 |
| A created payment | `0x1a26ac4860e` | 2026-12-12 14:59:53.998 |
| A last updated the successful payment | `0x1a26ac48650` | 2026-12-12 14:59:54.064 |

```csv
campaign,respondent_id,amount,asset,payment_hash,timestamp,payment_mode
"Fiber devnet survey","a3a9bdb6-7b2a-465f-b17a-06f5a96d76b7","0.02","CKB","0xa9a039ec87a4d4a49f08938679c9cc39cd4af0d8897901d19073cc1534f53b6e","2026-12-12T14:59:54.064Z","FIBER RPC"
```

B's channel balance increased from `0x0` to `0x2dc6c0` (3,000,000 shannons). A's available channel balance fell from 100 CKB to 99.97 CKB. This accounts for both genuine off-chain Fiber transfers on the same channel. The funding transaction was on-chain, and both invoices used local devnet currency `Fibd`. The app's separate mock mode produces `SIMULATED` records. [Final A channel](evidence/final-a-channel.json) · [Final B channel](evidence/final-b-channel.json)

### App checks

```text
$ npm ci --ignore-scripts
added 176 packages, and audited 177 packages in 2s
3 vulnerabilities (1 moderate, 2 critical)

$ npm test
✓ tests/http.test.ts (7 tests) 210ms
✓ tests/payments.test.ts (5 tests) 637ms
Test Files  2 passed (2)
     Tests  12 passed (12)

$ npm run build
vite v7.3.8 building client environment for production...
✓ 34 modules transformed.
✓ built in 799ms
```

T1–T3 completed on their first scripted run. The existing adapter worked for the pasted standalone `Fibd` invoice. The app copy matches the original source and lockfile. The npm audit findings above accompanied a successful install. Dependency remediation was outside this run. [Full command output](evidence/session.log)

## Hosted LSP v0.11.0-rc1

A provisioned Hosted LSP tenant could replace standalone node B for respondents. The release documents operator registration and a tenant-scoped Biscuit token, a private channel to the LSP with inbound liquidity, and a respondent wallet that owns the channel signer. The tenant creates a hold invoice carrying the LSP's trampoline hint and releases the wallet-held preimage when the downstream payment can settle. The payer needs compatible trampoline routing and a route to the LSP. This run used a standalone invoice and stopped at documentation review for the Hosted LSP path, which requires tenant provisioning. [Tenant registration](https://github.com/nervosnetwork/fiber/blob/v0.11.0-rc1/docs/lsp.md#registering-and-accessing-a-tenant) · [Hosted receiving and buffering](https://github.com/nervosnetwork/fiber/blob/v0.11.0-rc1/docs/lsp.md#receiving-and-buffering-a-payment)

## Cleanup

All five processes stopped. The script signalled and waited for them, and the subsequent `ps` and `ss` checks returned zero process rows and zero listening sockets on the run's ports. [Shutdown check](evidence/shutdown-check.txt)

```text
ckb (PID 346) stopped
miner (PID 787) stopped
fnn-a (PID 858) stopped
fnn-b (PID 1247) stopped
app (PID 4099) stopped
```

Key and password file paths from this run

```text
$RUN_ROOT/fiber-devnet-run-01/ckb/data/network/secret_key
$RUN_ROOT/fiber-devnet-run-01/node-a/ckb/key
$RUN_ROOT/fiber-devnet-run-01/node-a/fiber/sk
$RUN_ROOT/fiber-devnet-run-01/node-b/ckb/key
$RUN_ROOT/fiber-devnet-run-01/node-b/fiber/sk
$RUN_ROOT/fiber-devnet-run-01/fnn-key-password
```

Delete these scratch locations to remove the keys, node state, SQLite database, downloaded archives and intermediate logs. The delivered evidence lives alongside this report.

```text
$RUN_ROOT/fiber-devnet-run-01/
$RUN_ROOT/fiber-devnet-run-01.log
$RUN_ROOT/fiber-prepare/
$RUN_ROOT/fiber-npm-cache/
```

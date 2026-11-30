# TusdEscrow — escrow bounties in tUSD8 on QDay Aevum

**Track: Decentralized Payments (with a Confirmation-of-Payee registry).**
Built for the **Aevum Builder Challenge #1** (PQA Labs / QDay) on the QDay
Aevum testnet (chain ID 44005).

A poster locks **tUSD8** in a smart-contract escrow for a task. A worker
claims the task, delivers, and gets paid in full when the poster approves —
with two safety valves so money can never be trapped: the poster can reclaim
after the work deadline if nothing was submitted, and the worker can release
the escrow themselves if the poster stays silent for 3 days after delivery.

## The problem

Paying a stranger — a freelancer, a bounty hunter, an AI agent — for work
delivered over the internet forces a bad choice: pay upfront and risk
non-delivery, or demand delivery first and risk non-payment. Existing escrow
services solve this with a trusted middleman, accounts, and fees. On a
stablecoin-native chain, the escrow itself can be the middleman: transparent,
programmable, and free.

## Architecture

```
Poster ──approve + postBounty──▶ TusdEscrow (this repo) ──release──▶ Worker
                                      │  holds tUSD8 in escrow
                                      ├─ payee registry: name ─▶ address
                                      └─ events for every transition
tUSD8 (ERC-20, 6 dp) 0x456569838f1d43009A91ebA4263147Afd7233483 · QDay Aevum testnet 44005
```

One contract, `src/TusdEscrow.sol`, no external dependencies, no owner, no
admin functions, no fees. Bounty state machine:

```
Open ──claim──▶ Claimed ──submit──▶ Submitted ──approve──▶ Released
 ▲                 │                     │
 │                 │ deadline passed     ├─reject──▶ back to Claimed
 └─cancel/reclaim──┘ (refund to poster)  └─3 days of silence──▶ Released (by worker)
```

### Core workflows

| Flow | Who | What happens |
|---|---|---|
| `postBounty` | Poster | Approves + locks tUSD8 with a title, detail URI, and work deadline (min 0.10 tUSD8). |
| `postBountyTo` | Poster | Same, but addressed to a **registered payee name**; only that address may claim (Confirmation of Payee). The address is pinned at posting time. |
| `claimBounty` | Worker | Takes an open bounty. Posters cannot claim their own bounties. |
| `submitWork` | Worker | Attaches a proof URI; starts the poster's 3-day review window. |
| `rejectWork` | Poster | Sends the bounty back to Claimed so the worker can improve and resubmit. |
| `approveAndRelease` | Poster | Pays the full escrow to the worker. |
| `releaseAfterReviewWindow` | Worker | After 3 days of poster silence post-submission, the worker releases the escrow themselves. |
| `cancelBounty` / `reclaimExpired` / `reclaimUnclaimed` | Poster | Refund paths for unclaimed bounties and for deadlines that pass with no submission. |
| `registerPayee` / `resolvePayee` | Anyone | Claims a unique human-readable payee name (1–32 bytes) pointing at your address; renaming frees the old name. |

### Safety, trust & controls

- **No owner, no admin, no pause, no fee switch.** The deployer has exactly
  the same rights as any other address. Escrowed funds can only ever go to a
  bounty's worker (release) or its poster (refund).
- **Checks-effects-interactions + a reentrancy guard** on every fund-moving
  path; the escrowed amount is zeroed before any external call, so an amount
  can never be paid twice.
- **Escrow is pulled before the bounty is recorded** — a failed transfer can
  never create an unfunded bounty.
- **Full event trail** (`BountyPosted/Claimed/Submitted/Rejected/Released/
  Refunded`, `PayeeRegistered`) plus on-chain reputation counters
  (`completedCount`, `totalEarned`, `uniqueWorkers`).
- The payee registry is the pragmatic ERC-8004 angle for this challenge: the
  starter-kit docs state QDay's ERC-8004 registry is still in internal
  testing and not open to builders, and advise keeping the name-to-address
  mapping in your own contract — which is exactly what this does, ready to
  graduate to the official registry when it opens.

## Tech

Solidity 0.8.24 (EVM **Shanghai** — Aevum reverts on Cancun opcodes) ·
Foundry (forge / cast / anvil) · vanilla HTML+JS demo page (raw JSON-RPC,
zero dependencies) · Docker (official Foundry image) · tUSD8 ERC-20.

## Run it

### Tests — 23 local + 1 fork test, all passing

```bash
forge test --match-contract TusdEscrowTest        # local, mock tUSD8, no network
```

The fork test runs the whole lifecycle against the **real tUSD8** on Aevum
(funding is impersonated from a public testnet holder, on the fork only).
The Aevum RPC is slow (~5 s/call), so give forge a generous RPC timeout:

```bash
forge test --match-contract TusdEscrowForkTest \
  --rpc-url https://rpc-test.qday.info --rpc-timeout 120 \
  --fork-retries 5 --fork-retry-backoff 3000
```

### Scripted end-to-end demo (no wallet, no hosting)

```bash
docker build -t tusdescrow .
docker run --rm tusdescrow
```

—or without Docker: `sh demo/run-e2e.sh` (needs Foundry installed). It
starts a local anvil (Shanghai), runs post → claim → submit → release with
on-chain balance checks enforced in the script, and prints the final state:
worker paid 5.00 tUSD8, escrow emptied.

### Demo page

`demo/index.html` is a single static file: it explains the flow and reads
the live board (bounty list, totals) straight from the Aevum RPC with raw
JSON-RPC calls — no build step, no wallet, no login. After deployment the
contract address is filled in (see DEPLOY.md step 6) and the board loads
automatically; anyone can also paste an address to inspect a deployment.

## Deployment (QDay Aevum testnet, chain 44005)

> Filled in during the deploy phase (see [DEPLOY.md](DEPLOY.md)) — deployed
> and exercised live on 2026-11-30.

| Item | Value |
|---|---|
| TusdEscrow | [`0xba07192c73bed9294e4fe1b94c15956fa6beb953`](https://explorer-test.qday.info/address/0xba07192c73bed9294e4fe1b94c15956fa6beb953) |
| Deploy tx | [`0x57ab02e4bf1d2595ce82c0425dbf52f6a764ad1d39c7e2b17e5a0486f03ff7b1`](https://explorer-test.qday.info/tx/0x57ab02e4bf1d2595ce82c0425dbf52f6a764ad1d39c7e2b17e5a0486f03ff7b1) |
| Deployed commit | `7d29916866b9c0c23593ad2e8d2aca1acd45c9bd` — the deployment was broadcast from this exact source tree on 2026-11-30; this is the public-repo commit that carries the full source tree the deployment was made from. |
| Sample flow txs | post: [`0x5307396d…f152b`](https://explorer-test.qday.info/tx/0x5307396df619894ac6ea9ac38f26add0e8d863d39bc6bfde4a9974da5a4f152b) · claim: [`0x8fd42f32…2d98e`](https://explorer-test.qday.info/tx/0x8fd42f329c1d2ca2048d95ca78668d3c9a5d45c27c93ee79c83b91ec2212d98e) · submit: [`0xf9509012…a0782`](https://explorer-test.qday.info/tx/0xf950901251d80b69432cd6e7b42b533c227bb0011a4379a99b9dfdbd800a0782) · release: [`0x719db376…d879d`](https://explorer-test.qday.info/tx/0x719db3760a08bbca1ff379dc4d6027f8784d5c44c9505d7bde0f7285b77d879d) |
| tUSD8 | `0x456569838f1d43009A91ebA4263147Afd7233483` |
| Deployer | `0x2faf587d74b5BaA203BF4C376E47A0e6e8B1FF07` (testnet-only account) |
| Explorer | https://explorer-test.qday.info |

## Repo layout

```
src/TusdEscrow.sol        the escrow contract (single file, no dependencies)
test/TusdEscrow.t.sol     23 local lifecycle + registry tests (mock tUSD8)
test/TusdEscrowFork.t.sol fork test against the real tUSD8
test/MockERC20.sol        6-decimal mock used by tests and the e2e demo
test/TestBase.sol         minimal cheatcode/assert helpers (no external libs)
script/Deploy.s.sol       testnet deployment
script/E2E.s.sol          scripted end-to-end demo flow
demo/index.html           static explainer + live board (raw JSON-RPC)
demo/run-e2e.sh           anvil + E2E runner (Docker entrypoint)
Dockerfile                packaged demo
DEPLOY.md                 exact deployment procedure
```

## Credits & license

Design and documentation were informed by the official
[Aevum Starter Kit](https://github.com/qday-io/aevum-starter-kit)
(MIT, PQA Labs) — its chain parameters, Shanghai-EVM warning, ERC-8004
guidance, and pre-submit checklist. No starter-kit code is copied; the
contract, tests, and demo in this repo are original work written for this
challenge. The escrow state machine adapts the pattern of the author's
earlier AgentBounty board (BNB Chain), rewritten from scratch for ERC-20
escrow on Aevum.

MIT — see [LICENSE](LICENSE). Testnet only: tUSD8 and tQDAY are test tokens
with no real-world value.

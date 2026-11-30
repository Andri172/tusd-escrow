# DEPLOY.md — TusdEscrow deployment procedure (QDay Aevum testnet)

Exact steps for the deploy phase. Everything runs from this repo with
Foundry (`~/.foundry/bin`). The Aevum RPC is slow through this network
(~5 s per call) — every command below carries `--rpc-timeout 120`; if a
command still times out, rerun it (deployments are idempotent to retry:
check the explorer/broadcast folder before assuming a deploy went through).

Chain facts: RPC `https://rpc-test.qday.info` (alias `aevum` in
foundry.toml), chain ID **44005**, explorer https://explorer-test.qday.info,
gas token tQDAY (~1 gwei; this deploy costs well under 0.01 tQDAY),
tUSD8 `0x456569838f1d43009A91ebA4263147Afd7233483` (6 decimals).

Deployer: `0x2faf587d74b5BaA203BF4C376E47A0e6e8B1FF07` — a testnet-only
account created for this challenge. **Its key lives outside this repo** in
`~/workspace/aevum/testnet-wallet.txt` (mode 0600). Never copy the key into
this repo, a commit, a chat message, or a shell command line that gets
logged. Never use any mainnet wallet for this project.

## Step 0 — Confirm the faucet funds landed

The deployer is funded via the QDay **Discord faucet** (user's own Discord:
join discord.gg/bYPhjmrSfK, verify, `/faucet 0x2faf587d74b5BaA203BF4C376E47A0e6e8B1FF07`
→ 1 tQDAY + 5 tUSD8). The web faucet will not pay this address (it requires
mainnet holdings). Check:

```bash
cast balance 0x2faf587d74b5BaA203BF4C376E47A0e6e8B1FF07 --rpc-url aevum --rpc-timeout 120
cast call 0x456569838f1d43009A91ebA4263147Afd7233483 \
  "balanceOf(address)(uint256)" 0x2faf587d74b5BaA203BF4C376E47A0e6e8B1FF07 \
  --rpc-url aevum --rpc-timeout 120
```

Expect > 0 tQDAY and 5,000,000 tUSD8 base units. Stop here if either is 0.

## Step 1 — Import the key into an encrypted keystore (parent operator)

Read the private key from `~/workspace/aevum/testnet-wallet.txt` **without
printing it** and import it once:

```bash
cast wallet import aevum-deployer --interactive   # paste the key, set a password
cast wallet list                                  # confirm "aevum-deployer" exists
```

The keystore lives in `~/.foundry/keystores/` (encrypted). All later
commands use `--account aevum-deployer` and prompt for the password —
the raw key is never used again.

## Step 2 — Dry-run the deployment (simulation, no broadcast)

```bash
forge script script/Deploy.s.sol --rpc-url aevum --rpc-timeout 120 \
  --account aevum-deployer
```

Must complete without reverting. (The script deploys `TusdEscrow` wired to
the real tUSD8 address.)

## Step 3 — Broadcast the deployment

```bash
forge script script/Deploy.s.sol --rpc-url aevum --rpc-timeout 120 \
  --account aevum-deployer --broadcast
```

Record from `broadcast/Deploy.s.sol/44005/run-latest.json`:
the `"contractAddress"` (the TusdEscrow deployment) and its `"hash"`
(the deploy transaction). Sanity-check on-chain:

```bash
cast call <ESCROW_ADDRESS> "token()(address)" --rpc-url aevum --rpc-timeout 120
# must return 0x456569838f1d43009A91ebA4263147Afd7233483
```

## Step 4 — Second actor for the live evidence flow

A poster cannot claim their own bounty, so the sample flow needs a second
address. Create it the same way as the deployer (fresh testnet-only key,
stored outside the repo), then fund it from the deployer with a normal
transfer: 0.05 tQDAY for gas. It needs no tUSD8 (it earns it in the flow).

## Step 5 — Run one full lifecycle on testnet (evidence txs)

Using `cast send` with `--account aevum-deployer` for poster actions and
the second account for worker actions (amounts in base units; 0.50 tUSD8
= `500000`):

```bash
# worker: register a payee name
cast send <ESCROW> "registerPayee(string)" "demo-worker" \
  --rpc-url aevum --rpc-timeout 120 --account <WORKER_ACCOUNT>

# poster: approve + post a directed bounty to that name
cast send 0x456569838f1d43009A91ebA4263147Afd7233483 \
  "approve(address,uint256)" <ESCROW> 500000 \
  --rpc-url aevum --rpc-timeout 120 --account aevum-deployer
cast send <ESCROW> \
  "postBountyTo(string,string,string,uint256,uint64)" \
  "demo-worker" "Sample: translate the landing page" "ipfs://demo-task" \
  500000 <UNIX_DEADLINE_+7D> \
  --rpc-url aevum --rpc-timeout 120 --account aevum-deployer

# worker: claim + submit
cast send <ESCROW> "claimBounty(uint256)" 0 \
  --rpc-url aevum --rpc-timeout 120 --account <WORKER_ACCOUNT>
cast send <ESCROW> "submitWork(uint256,string)" 0 "ipfs://demo-proof" \
  --rpc-url aevum --rpc-timeout 120 --account <WORKER_ACCOUNT>

# poster: approve and release
cast send <ESCROW> "approveAndRelease(uint256)" 0 \
  --rpc-url aevum --rpc-timeout 120 --account aevum-deployer
```

Save every transaction hash. Verify the worker's tUSD8 balance is 500000
afterwards (`balanceOf` call as in step 0).

## Step 6 — Publish the deployment facts

1. Fill the README "Deployment" table: escrow address, deploy tx hash +
   explorer link, the exact git commit being deployed, and the four sample
   flow tx hashes (post / claim / submit / release).
2. In `demo/index.html`, set `DEPLOYED_ESCROW_ADDRESS` to the escrow
   address (the constant is marked "DEPLOY PHASE" at the top of the script).
3. Commit both changes — this commit is the "deployed commit" cited in the
   submission. Confirm the repo still contains no keys or `.env` files
   (`git status`, and `grep -r "PRIVATE" --include="*.sol" .` should show
   nothing but this sentence's topic in docs).

## Step 7 — DoraHacks submission fields (for the operator)

Project name, track (Decentralized Payments), GitHub repo URL, demo
(`demo/index.html` hosted via GitHub Pages, or the Docker image), contract
address + explorer link, deployed commit, sample tx hashes, team members
(all registered). Video pitch is only needed if invited to the top 5 —
Demo Day is a **live** call on 15 Dec 13:00 WIB; a team member must attend
in person.

#!/bin/sh
# Runs the scripted end-to-end demo: starts a local anvil node (Shanghai
# hardfork, like QDay Aevum), then executes script/E2E.s.sol against it,
# which performs post -> claim -> submit -> release. The Solidity script
# itself enforces the outcome with require() checks (worker paid in full,
# escrow emptied); this wrapper then prints the resulting on-chain state.
# This is also the Docker image entrypoint.
set -e

RPC="http://127.0.0.1:8547"
WORKER="0x70997970C51812dc3A010C7d01b50e0d17dc79C8"

anvil --hardfork shanghai --port 8547 --silent &
ANVIL_PID=$!
trap 'kill $ANVIL_PID 2>/dev/null || true' EXIT

# Wait for the node to answer (up to ~30 s).
i=0
while [ $i -lt 30 ]; do
  if cast block-number --rpc-url "$RPC" >/dev/null 2>&1; then
    break
  fi
  i=$((i + 1))
  sleep 1
done

echo "== Running the full bounty lifecycle: post -> claim -> submit -> release =="
forge script script/E2E.s.sol --rpc-url "$RPC" --broadcast --unlocked

JSON="broadcast/E2E.s.sol/31337/run-latest.json"
TOKEN=$(grep -o '"contractAddress": *"0x[0-9a-fA-F]*"' "$JSON" | sed -n '1p' | grep -o '0x[0-9a-fA-F]*')
ESCROW=$(grep -o '"contractAddress": *"0x[0-9a-fA-F]*"' "$JSON" | sed -n '2p' | grep -o '0x[0-9a-fA-F]*')

echo ""
echo "== Resulting on-chain state =="
echo "Mock tUSD8:        $TOKEN"
echo "TusdEscrow:        $ESCROW"
echo "Bounties posted:   $(cast call "$ESCROW" 'bountyCount()(uint256)' --rpc-url "$RPC")"
echo "Released volume:   $(cast call "$ESCROW" 'totalReleasedVolume()(uint256)' --rpc-url "$RPC") base units (5.00 tUSD8)"
echo "Worker balance:    $(cast call "$TOKEN" 'balanceOf(address)(uint256)' "$WORKER" --rpc-url "$RPC") base units (5.00 tUSD8)"
echo "Escrow balance:    $(cast call "$TOKEN" 'balanceOf(address)(uint256)' "$ESCROW" --rpc-url "$RPC") base units"
echo "E2E demo complete."

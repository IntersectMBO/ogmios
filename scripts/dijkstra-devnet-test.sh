#!/usr/bin/env bash

# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at http://mozilla.org/MPL/2.0/.

# dijkstra-devnet-test.sh
#
#   Start a local devnet in the Dijkstra era, with Ogmios on it. Build a
#   transaction with a sub-transaction, but do not submit it. Lock funds at a
#   PlutusV4 script, and build a transaction that spends them, with the budget
#   that Ogmios evaluates for it, but do not submit it either. Build a third
#   transaction, which proposes an info action, and a fourth one, which spends
#   the output of the sub-transaction and the funds locked at the script, and
#   do not submit them either. Then run COMMAND, with DIJKSTRA_TX_CBOR set to
#   the first transaction (in base16), and DIJKSTRA_TX_ID and
#   DIJKSTRA_SUB_TX_ID set to the ids of both, and DIJKSTRA_PLUTUS_TX_CBOR and
#   DIJKSTRA_PLUTUS_TX_ID set to the second transaction and its id, and
#   DIJKSTRA_PLUTUS_BUDGET set to its budget (in JSON), and
#   DIJKSTRA_PROPOSAL_TX_CBOR and DIJKSTRA_PROPOSAL_TX_ID set to the third
#   transaction and its id, and DIJKSTRA_SUB_OUTPUT_SPEND_CBOR set to the
#   fourth transaction. Two more transactions run PlutusV4 scripts in
#   sub-transactions, with the budgets that Ogmios evaluates for them:
#   DIJKSTRA_SUB_SCRIPT_TX_CBOR and DIJKSTRA_SUB_SCRIPT_TX_ID have a script only
#   in the second of two sub-transactions, with ids DIJKSTRA_SUB_SCRIPT_SUB_TX_IDS
#   and budget DIJKSTRA_SUB_SCRIPT_BUDGET. DIJKSTRA_BOTH_SCRIPTS_TX_CBOR and
#   DIJKSTRA_BOTH_SCRIPTS_TX_ID have a script at the top level, with budget
#   DIJKSTRA_BOTH_SCRIPTS_BUDGET, and one in a sub-transaction, with id
#   DIJKSTRA_BOTH_SCRIPTS_SUB_TX_ID and budget DIJKSTRA_BOTH_SCRIPTS_SUB_BUDGET.
#   Also, DIJKSTRA_PRODUCER_PID is set to the process id of the
#   node that makes the blocks, and DIJKSTRA_PROTOCOL_PARAMETERS set to a file
#   with the protocol parameters from cardano-cli, and DIJKSTRA_GENESIS and
#   DIJKSTRA_ALONZO_GENESIS set to the Dijkstra and Alonzo genesis files of the
#   devnet. Ogmios is connected to the other node, a relay.
#   Everything started here stops when the script ends. The files of the
#   devnet are removed, unless the script fails.
#
#   Needs cardano-testnet, cardano-node (11.3.0 or later), cardano-cli, jq and
#   curl on the PATH. Ogmios listens on port 1337.
#
# Usage: ./dijkstra-devnet-test.sh OGMIOS_BIN COMMAND [ARGS...]

set -euo pipefail

if [ "$#" -lt 2 ]; then
  echo "Usage: $0 OGMIOS_BIN COMMAND [ARGS...]"
  exit 1
fi
OGMIOS_BIN=$(realpath "$1")
shift

MAGIC=42
FEE=1000000
# A short path: the node socket path must stay short.
WORK=$(mktemp -d /tmp/devnet.XXXXXX)
# node1 makes the blocks, node2 is a relay.
SOCKET="$WORK/env/socket/node2/sock"
PIDS=()

# Whether the processes started here have all exited.
none_running() {
  local pid
  for pid in "${PIDS[@]}" "$(cat "$WORK/env/logs/node1/node.pid" 2>/dev/null)" "$(cat "$WORK/env/logs/node2/node.pid" 2>/dev/null)"; do
    if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
      return 1
    fi
  done
}

stop() {
  local status=$?
  for pid in "${PIDS[@]}"; do
    kill "$pid" 2>/dev/null || true
  done
  for node in node1 node2; do
    if [ -f "$WORK/env/logs/$node/node.pid" ]; then
      # A paused node only stops once it is resumed.
      kill -CONT "$(cat "$WORK/env/logs/$node/node.pid")" 2>/dev/null || true
      kill "$(cat "$WORK/env/logs/$node/node.pid")" 2>/dev/null || true
    fi
  done
  if [ "$status" -eq 0 ]; then
    # Wait for them to exit, or files they still write could stay behind.
    wait_for 30 none_running || true
    rm -rf "$WORK" 2>/dev/null || true
  else
    echo "The devnet files are in $WORK."
  fi
}
trap stop EXIT

fail() {
  echo "error: $1"
  tail -n 20 "$WORK"/*.log
  exit 1
}

# wait_for SECONDS COMMAND...: run COMMAND every 2 seconds until it succeeds.
wait_for() {
  local deadline=$((SECONDS + $1))
  shift
  until "$@" > /dev/null 2>&1; do
    [ "$SECONDS" -lt "$deadline" ] || return 1
    sleep 2
  done
}

cli() {
  cardano-cli "$@" --testnet-magic "$MAGIC" --socket-path "$SOCKET"
}

in_dijkstra() {
  [ "$(cli query tip | jq -r .era)" = "Dijkstra" ]
}

ogmios_connected() {
  curl -sSf http://127.0.0.1:1337/health | grep -q '"connectionStatus":"connected"'
}

# The UTxO with the most lovelace at the given address.
largest_utxo() {
  cli query utxo --address "$1" --output-json | jq -r 'to_entries | max_by(.value.value.lovelace) | .key'
}

lovelace_of() {
  cli query utxo --tx-in "$1" --output-json | jq -r '.[].value.lovelace'
}

utxo_exists() {
  [ "$(cli query utxo --tx-in "$1" --output-json | jq length)" -gt 0 ]
}

echo "Starting the devnet in $WORK."
cardano-testnet create-env --nodes spo,relay --testnet-magic "$MAGIC" --output "$WORK/env" \
  > "$WORK/create-env.log" 2>&1 || fail "cardano-testnet create-env failed"
# Conway from the start, Dijkstra from epoch 1. Dijkstra at epoch 0 stops the node.
jq '.Configuration.Testing.TestDijkstraHardForkAtEpoch = 1' "$WORK/env/configuration.yaml" > "$WORK/config.json"
mv "$WORK/config.json" "$WORK/env/configuration.yaml"
# The test pauses the block producer, so the chain-stall watchdog is turned off.
(cd "$WORK" && exec cardano-testnet cardano --node-env "$WORK/env" --disable-chain-stall-watchdog > "$WORK/testnet.log" 2>&1) &
PIDS+=($!)

wait_for 300 cli query tip || fail "the node does not answer"
echo "Waiting for the Dijkstra era."
wait_for 600 in_dijkstra || fail "the chain did not reach the Dijkstra era"

"$OGMIOS_BIN" --node-socket "$SOCKET" --node-config "$WORK/env/configuration.yaml" \
  --host 127.0.0.1 --port 1337 > "$WORK/ogmios.log" 2>&1 &
PIDS+=($!)
wait_for 120 ogmios_connected || fail "Ogmios did not connect to the node"

# The sub-transaction moves a UTxO of utxo1. utxo1 signs it and is its guard.
# The top-level transaction needs utxo1 too, as a required signer. It moves a
# UTxO of utxo2, which pays the fee.
KEYS="$WORK/env/utxo-keys"
ADDR1=$(cat "$KEYS/utxo1/utxo.addr")
ADDR2=$(cat "$KEYS/utxo2/utxo.addr")
KEY_HASH1=$(cardano-cli address key-hash --payment-verification-key-file "$KEYS/utxo1/utxo.vkey")
SUB_IN=$(largest_utxo "$ADDR1")
TOP_IN=$(largest_utxo "$ADDR2")

cardano-cli dijkstra sub-transaction build-raw \
  --tx-in "$SUB_IN" \
  --tx-out "$ADDR1+$(lovelace_of "$SUB_IN")" \
  --guard-key-hash "$KEY_HASH1" \
  --top-level-guard-key-hash "$KEY_HASH1" \
  --out-file "$WORK/sub.body.json"
cardano-cli dijkstra sub-transaction sign \
  --sub-tx-file "$WORK/sub.body.json" \
  --signing-key-file "$KEYS/utxo1/utxo.skey" \
  --out-file "$WORK/sub.signed.json"
cardano-cli dijkstra transaction build-raw \
  --tx-in "$TOP_IN" \
  --tx-out "$ADDR2+$(($(lovelace_of "$TOP_IN") - FEE))" \
  --required-signer-hash "$KEY_HASH1" \
  --fee "$FEE" \
  --signed-sub-tx-file "$WORK/sub.signed.json" \
  --out-file "$WORK/body.json"
cardano-cli dijkstra transaction sign \
  --tx-body-file "$WORK/body.json" \
  --signing-key-file "$KEYS/utxo2/utxo.skey" \
  --signing-key-file "$KEYS/utxo1/utxo.skey" \
  --testnet-magic "$MAGIC" \
  --out-file "$WORK/signed.json"

# utxo3 locks funds at two PlutusV4 scripts that always succeed, one costlier than
# the other, and gives the collateral of the transactions that spend them.
ADDR3=$(cat "$KEYS/utxo3/utxo.addr")
SCRIPT="$WORK/always-succeeds.plutus"
echo '{ "type": "PlutusScriptV4", "description": "", "cborHex": "46450101002499" }' > "$SCRIPT"
SCRIPT_ADDR=$(cardano-cli address build --payment-script-file "$SCRIPT" --testnet-magic "$MAGIC")
# Like the first one, after five pairs of force and delay.
COSTLY_SCRIPT="$WORK/costly-succeeds.plutus"
echo '{ "type": "PlutusScriptV4", "description": "", "cborHex": "4b4a01010025151515151499" }' > "$COSTLY_SCRIPT"
COSTLY_SCRIPT_ADDR=$(cardano-cli address build --payment-script-file "$COSTLY_SCRIPT" --testnet-magic "$MAGIC")
cli dijkstra transaction build \
  --tx-in "$(largest_utxo "$ADDR3")" \
  --tx-out "$SCRIPT_ADDR+10000000" \
  --tx-out-inline-datum-value 42 \
  --tx-out "$COSTLY_SCRIPT_ADDR+10000000" \
  --tx-out-inline-datum-value 42 \
  --tx-out "$COSTLY_SCRIPT_ADDR+10000000" \
  --tx-out-inline-datum-value 42 \
  --tx-out "$SCRIPT_ADDR+10000000" \
  --tx-out-inline-datum-value 42 \
  --tx-out "$ADDR3+10000000" \
  --tx-out "$ADDR3+10000000" \
  --change-address "$ADDR3" \
  --out-file "$WORK/lock.body.json"
cardano-cli dijkstra transaction sign \
  --tx-body-file "$WORK/lock.body.json" \
  --signing-key-file "$KEYS/utxo3/utxo.skey" \
  --testnet-magic "$MAGIC" \
  --out-file "$WORK/lock.signed.json"
cli dijkstra transaction submit --tx-file "$WORK/lock.signed.json"
LOCK_TX_ID=$(cardano-cli dijkstra transaction txid --tx-file "$WORK/lock.signed.json" --output-text)
LOCKED="$LOCK_TX_ID#0"
wait_for 120 utxo_exists "$LOCKED" || fail "the funds are not locked at the script"
COLLATERAL=$(largest_utxo "$ADDR3")
DIJKSTRA_PROTOCOL_PARAMETERS="$WORK/protocol-parameters.json"
cli dijkstra query protocol-parameters --out-file "$DIJKSTRA_PROTOCOL_PARAMETERS"

# sign_utxo3 NAME: sign $WORK/NAME.body.json with utxo3, in $WORK/NAME.signed.json.
sign_utxo3() {
  cardano-cli dijkstra transaction sign \
    --tx-body-file "$WORK/$1.body.json" \
    --signing-key-file "$KEYS/utxo3/utxo.skey" \
    --testnet-magic "$MAGIC" \
    --out-file "$WORK/$1.signed.json"
}

# spend_locked NAME INPUT CPU MEMORY [ARGS...]: build the transaction that spends
# INPUT, locked at the script, with this budget, in $WORK/NAME.signed.json.
spend_locked() {
  cardano-cli dijkstra transaction build-raw \
    --tx-in "$2" \
    --tx-in-script-file "$SCRIPT" \
    --tx-in-inline-datum-present \
    --tx-in-redeemer-value 0 \
    --tx-in-execution-units "($3, $4)" \
    --tx-in-collateral "$COLLATERAL" \
    --tx-out "$ADDR3+$((10000000 - FEE))" \
    --fee "$FEE" \
    --protocol-params-file "$DIJKSTRA_PROTOCOL_PARAMETERS" \
    "${@:5}" \
    --out-file "$WORK/$1.body.json"
  sign_utxo3 "$1"
}

# sub_transaction NAME [ARGS...]: build a sub-transaction signed by utxo3, in
# $WORK/NAME.signed.json.
sub_transaction() {
  cardano-cli dijkstra sub-transaction build-raw "${@:2}" --out-file "$WORK/$1.body.json"
  cardano-cli dijkstra sub-transaction sign \
    --sub-tx-file "$WORK/$1.body.json" \
    --signing-key-file "$KEYS/utxo3/utxo.skey" \
    --out-file "$WORK/$1.signed.json"
}

# sub_spend_costly NAME INPUT CPU MEMORY: a sub-transaction that spends INPUT,
# locked at the costly script, with this budget.
sub_spend_costly() {
  sub_transaction "$1" \
    --tx-in "$2" \
    --tx-in-script-file "$COSTLY_SCRIPT" \
    --tx-in-inline-datum-present \
    --tx-in-redeemer-value 0 \
    --tx-in-execution-units "($3, $4)" \
    --tx-out "$ADDR3+10000000" \
    --protocol-params-file "$DIJKSTRA_PROTOCOL_PARAMETERS"
}

# sub_script CPU MEMORY: a transaction where only the second sub-transaction has a script.
sub_script() {
  sub_transaction key-sub --tx-in "$LOCK_TX_ID#4" --tx-out "$ADDR3+10000000"
  sub_spend_costly script-sub "$LOCK_TX_ID#1" "$1" "$2"
  cardano-cli dijkstra transaction build-raw \
    --tx-in "$LOCK_TX_ID#5" \
    --tx-in-collateral "$COLLATERAL" \
    --tx-out "$ADDR3+$((10000000 - FEE))" \
    --fee "$FEE" \
    --signed-sub-tx-file "$WORK/key-sub.signed.json" \
    --signed-sub-tx-file "$WORK/script-sub.signed.json" \
    --out-file "$WORK/sub-script.body.json"
  sign_utxo3 sub-script
}

# both_scripts CPU MEMORY SUB_CPU SUB_MEMORY: a transaction with a script at the
# top level, and one in its sub-transaction.
both_scripts() {
  sub_spend_costly both-sub "$LOCK_TX_ID#2" "$3" "$4"
  spend_locked both-scripts "$LOCK_TX_ID#3" "$1" "$2" --signed-sub-tx-file "$WORK/both-sub.signed.json"
}

# evaluate NAME: the result of evaluateTransaction for $WORK/NAME.signed.json.
evaluate() {
  jq -n --arg cbor "$(jq -r .cborHex "$WORK/$1.signed.json")" \
      '{ jsonrpc: "2.0", method: "evaluateTransaction", params: { transaction: { cbor: $cbor } } }' \
    | curl -sSf -H 'Content-Type: application/json' -d @- http://127.0.0.1:1337 \
    | jq -ce '.result'
}

# budget_of RESULT INDEX: the budget in RESULT for sub-transaction INDEX, or for
# the top level if INDEX is null. Zero if missing, so that the tests report it.
budget_of() {
  jq -c --argjson index "$2" 'map(select(.subTransaction.index == $index))[0].budget // { memory: 0, cpu: 0 }' <<< "$1"
}

# Ogmios evaluates the scripts whatever budget the transaction gives them.
spend_locked plutus "$LOCKED" 0 0
DIJKSTRA_PLUTUS_BUDGET=$(evaluate plutus | jq -ce '.[0].budget') || fail "Ogmios did not evaluate the PlutusV4 script"
spend_locked plutus "$LOCKED" "$(jq .cpu <<< "$DIJKSTRA_PLUTUS_BUDGET")" "$(jq .memory <<< "$DIJKSTRA_PLUTUS_BUDGET")"

sub_script 0 0
EVALUATION=$(evaluate sub-script) || fail "Ogmios did not evaluate the script of a sub-transaction"
DIJKSTRA_SUB_SCRIPT_BUDGET=$(budget_of "$EVALUATION" 1)
sub_script "$(jq .cpu <<< "$DIJKSTRA_SUB_SCRIPT_BUDGET")" "$(jq .memory <<< "$DIJKSTRA_SUB_SCRIPT_BUDGET")"

both_scripts 0 0 0 0
EVALUATION=$(evaluate both-scripts) || fail "Ogmios did not evaluate the scripts of both levels"
DIJKSTRA_BOTH_SCRIPTS_BUDGET=$(budget_of "$EVALUATION" null)
DIJKSTRA_BOTH_SCRIPTS_SUB_BUDGET=$(budget_of "$EVALUATION" 0)
both_scripts "$(jq .cpu <<< "$DIJKSTRA_BOTH_SCRIPTS_BUDGET")" "$(jq .memory <<< "$DIJKSTRA_BOTH_SCRIPTS_BUDGET")" \
  "$(jq .cpu <<< "$DIJKSTRA_BOTH_SCRIPTS_SUB_BUDGET")" "$(jq .memory <<< "$DIJKSTRA_BOTH_SCRIPTS_SUB_BUDGET")"

# delegator1 proposes an info action. The deposit goes back to its stake
# address. Nothing is published at the anchor URL: build-raw does not fetch it.
DELEGATOR="$WORK/env/stake-delegators/delegator1"
DELEGATOR_ADDR=$(cardano-cli address build \
  --payment-verification-key-file "$DELEGATOR/payment.vkey" \
  --stake-verification-key-file "$DELEGATOR/staking.vkey" \
  --testnet-magic "$MAGIC")
PROPOSAL_IN=$(largest_utxo "$DELEGATOR_ADDR")
DEPOSIT=$(jq .govActionDeposit "$DIJKSTRA_PROTOCOL_PARAMETERS")
cardano-cli dijkstra governance action create-info \
  --testnet \
  --governance-action-deposit "$DEPOSIT" \
  --deposit-return-stake-verification-key-file "$DELEGATOR/staking.vkey" \
  --anchor-url https://example.com/info.txt \
  --anchor-data-hash "$(cardano-cli hash anchor-data --text "An info action from the devnet test")" \
  --out-file "$WORK/info.action"
cardano-cli dijkstra transaction build-raw \
  --tx-in "$PROPOSAL_IN" \
  --tx-out "$DELEGATOR_ADDR+$(($(lovelace_of "$PROPOSAL_IN") - FEE - DEPOSIT))" \
  --fee "$FEE" \
  --proposal-file "$WORK/info.action" \
  --protocol-params-file "$DIJKSTRA_PROTOCOL_PARAMETERS" \
  --out-file "$WORK/proposal.body.json"
cardano-cli dijkstra transaction sign \
  --tx-body-file "$WORK/proposal.body.json" \
  --signing-key-file "$DELEGATOR/payment.skey" \
  --testnet-magic "$MAGIC" \
  --out-file "$WORK/proposal.signed.json"

# A spend of the output of the sub-transaction, and of the funds locked at the
# PlutusV4 script: evaluating the script needs every input of the transaction.
# While the first transaction is only in the mempool, so is that output.
SUB_OUTPUT="$(cardano-cli dijkstra sub-transaction txid --signed-sub-tx-file "$WORK/sub.signed.json" --output-text)#0"
cardano-cli dijkstra transaction build-raw \
  --tx-in "$SUB_OUTPUT" \
  --tx-in "$LOCKED" \
  --tx-in-script-file "$SCRIPT" \
  --tx-in-inline-datum-present \
  --tx-in-redeemer-value 0 \
  --tx-in-execution-units "(0, 0)" \
  --tx-in-collateral "$COLLATERAL" \
  --tx-out "$ADDR1+$(($(lovelace_of "$SUB_IN") + 10000000 - FEE))" \
  --fee "$FEE" \
  --protocol-params-file "$DIJKSTRA_PROTOCOL_PARAMETERS" \
  --out-file "$WORK/sub-output-spend.body.json"
cardano-cli dijkstra transaction sign \
  --tx-body-file "$WORK/sub-output-spend.body.json" \
  --signing-key-file "$KEYS/utxo1/utxo.skey" \
  --signing-key-file "$KEYS/utxo3/utxo.skey" \
  --testnet-magic "$MAGIC" \
  --out-file "$WORK/sub-output-spend.signed.json"

DIJKSTRA_SUB_TX_ID=$(cardano-cli dijkstra sub-transaction txid --signed-sub-tx-file "$WORK/sub.signed.json" --output-text)
DIJKSTRA_TX_ID=$(cardano-cli dijkstra transaction txid --tx-file "$WORK/signed.json" --output-text)
DIJKSTRA_TX_CBOR=$(jq -r .cborHex "$WORK/signed.json")
DIJKSTRA_PLUTUS_TX_ID=$(cardano-cli dijkstra transaction txid --tx-file "$WORK/plutus.signed.json" --output-text)
DIJKSTRA_PLUTUS_TX_CBOR=$(jq -r .cborHex "$WORK/plutus.signed.json")
DIJKSTRA_PROPOSAL_TX_ID=$(cardano-cli dijkstra transaction txid --tx-file "$WORK/proposal.signed.json" --output-text)
DIJKSTRA_PROPOSAL_TX_CBOR=$(jq -r .cborHex "$WORK/proposal.signed.json")
DIJKSTRA_SUB_OUTPUT_SPEND_CBOR=$(jq -r .cborHex "$WORK/sub-output-spend.signed.json")
DIJKSTRA_SUB_SCRIPT_TX_ID=$(cardano-cli dijkstra transaction txid --tx-file "$WORK/sub-script.signed.json" --output-text)
DIJKSTRA_SUB_SCRIPT_TX_CBOR=$(jq -r .cborHex "$WORK/sub-script.signed.json")
DIJKSTRA_SUB_SCRIPT_SUB_TX_IDS="$(cardano-cli dijkstra sub-transaction txid --signed-sub-tx-file "$WORK/key-sub.signed.json" --output-text) $(cardano-cli dijkstra sub-transaction txid --signed-sub-tx-file "$WORK/script-sub.signed.json" --output-text)"
DIJKSTRA_BOTH_SCRIPTS_TX_ID=$(cardano-cli dijkstra transaction txid --tx-file "$WORK/both-scripts.signed.json" --output-text)
DIJKSTRA_BOTH_SCRIPTS_TX_CBOR=$(jq -r .cborHex "$WORK/both-scripts.signed.json")
DIJKSTRA_BOTH_SCRIPTS_SUB_TX_ID=$(cardano-cli dijkstra sub-transaction txid --signed-sub-tx-file "$WORK/both-sub.signed.json" --output-text)
DIJKSTRA_PRODUCER_PID=$(cat "$WORK/env/logs/node1/node.pid")
DIJKSTRA_GENESIS="$WORK/env/dijkstra-genesis.json"
DIJKSTRA_ALONZO_GENESIS="$WORK/env/alonzo-genesis.json"
export DIJKSTRA_SUB_TX_ID DIJKSTRA_TX_ID DIJKSTRA_TX_CBOR DIJKSTRA_PLUTUS_TX_ID DIJKSTRA_PLUTUS_TX_CBOR DIJKSTRA_PLUTUS_BUDGET DIJKSTRA_PROPOSAL_TX_ID DIJKSTRA_PROPOSAL_TX_CBOR DIJKSTRA_SUB_OUTPUT_SPEND_CBOR DIJKSTRA_PRODUCER_PID DIJKSTRA_PROTOCOL_PARAMETERS DIJKSTRA_GENESIS DIJKSTRA_ALONZO_GENESIS
export DIJKSTRA_SUB_SCRIPT_TX_ID DIJKSTRA_SUB_SCRIPT_TX_CBOR DIJKSTRA_SUB_SCRIPT_SUB_TX_IDS DIJKSTRA_SUB_SCRIPT_BUDGET
export DIJKSTRA_BOTH_SCRIPTS_TX_ID DIJKSTRA_BOTH_SCRIPTS_TX_CBOR DIJKSTRA_BOTH_SCRIPTS_SUB_TX_ID DIJKSTRA_BOTH_SCRIPTS_BUDGET DIJKSTRA_BOTH_SCRIPTS_SUB_BUDGET
echo "Built transaction $DIJKSTRA_TX_ID with sub-transaction $DIJKSTRA_SUB_TX_ID, and transactions $DIJKSTRA_PLUTUS_TX_ID and $DIJKSTRA_PROPOSAL_TX_ID."

"$@"

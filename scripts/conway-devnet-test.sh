#!/usr/bin/env bash

# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at http://mozilla.org/MPL/2.0/.

# conway-devnet-test.sh
#
#   Start a local devnet in the Conway era, at protocol version 11, with
#   Ogmios on it. Lock funds at a PlutusV3 script, and build a transaction
#   that spends them, but do not submit it. Then run COMMAND, with
#   CONWAY_TX_CBOR set to the transaction (in base16), and CONWAY_TX_ID set to
#   its id, and CONWAY_PRODUCER_PID set to the process id of the node that
#   makes the blocks, and CONWAY_DUMP_FILE set to a path where Ogmios can
#   write the ledger state. Ogmios is connected to the other node, a relay.
#   Everything started here stops when the script ends. The files of the
#   devnet are removed, unless the script fails.
#
#   Needs cardano-testnet, cardano-node (11.2.0 or later), cardano-cli, jq and
#   curl on the PATH. Ogmios listens on port 1337.
#
# Usage: ./conway-devnet-test.sh OGMIOS_BIN COMMAND [ARGS...]

set -euo pipefail

if [ "$#" -lt 2 ]; then
  echo "Usage: $0 OGMIOS_BIN COMMAND [ARGS...]"
  exit 1
fi
OGMIOS_BIN=$(realpath "$1")
shift

MAGIC=42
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

ogmios_connected() {
  curl -sSf http://127.0.0.1:1337/health | grep -q '"connectionStatus":"connected"'
}

# The UTxO with the most lovelace at the given address.
largest_utxo() {
  cli query utxo --address "$1" --output-json | jq -r 'to_entries | max_by(.value.value.lovelace) | .key'
}

utxo_exists() {
  [ "$(cli query utxo --tx-in "$1" --output-json | jq length)" -gt 0 ]
}

echo "Starting the devnet in $WORK."
cardano-testnet create-env --nodes spo,relay --testnet-magic "$MAGIC" --output "$WORK/env" \
  > "$WORK/create-env.log" 2>&1 || fail "cardano-testnet create-env failed"
# On cardano-node 11.2.3, create-env makes a devnet in the Dijkstra era, at
# protocol version 12. Take Dijkstra out, and start at protocol version 11, so
# the devnet stays in Conway. cardano-testnet updates the hash of the changed
# genesis file when it starts.
jq 'del(.Configuration.Testing.TestDijkstraHardForkAtEpoch, .Configuration.Testing.DijkstraGenesisFile, .Configuration.Testing.DijkstraGenesisHash)
  | .Configuration.Testing.ExperimentalHardForksEnabled = false' "$WORK/env/configuration.yaml" > "$WORK/config.json"
mv "$WORK/config.json" "$WORK/env/configuration.yaml"
jq '.protocolParams.protocolVersion = { major: 11, minor: 0 }' "$WORK/env/shelley-genesis.json" > "$WORK/shelley-genesis.json"
mv "$WORK/shelley-genesis.json" "$WORK/env/shelley-genesis.json"
# The test pauses the block producer, so the chain-stall watchdog is turned off.
(cd "$WORK" && exec cardano-testnet cardano --node-env "$WORK/env" --disable-chain-stall-watchdog > "$WORK/testnet.log" 2>&1) &
PIDS+=($!)

wait_for 300 cli query tip || fail "the node does not answer"
[ "$(cli query tip | jq -r .era)" = "Conway" ] || fail "the devnet is not in the Conway era"
[ "$(cli conway query protocol-parameters | jq .protocolVersion.major)" = "11" ] || fail "the devnet is not at protocol version 11"

"$OGMIOS_BIN" --node-socket "$SOCKET" --node-config "$WORK/env/configuration.yaml" \
  --host 127.0.0.1 --port 1337 > "$WORK/ogmios.log" 2>&1 &
PIDS+=($!)
wait_for 120 ogmios_connected || fail "Ogmios did not connect to the node"

# utxo1 locks 10 ada at a PlutusV3 script that always succeeds. The transaction
# that spends them gives the change to utxo2, which gives the collateral.
KEYS="$WORK/env/utxo-keys"
ADDR1=$(cat "$KEYS/utxo1/utxo.addr")
ADDR2=$(cat "$KEYS/utxo2/utxo.addr")
SCRIPT="$WORK/always-succeeds.plutus"
echo '{ "type": "PlutusScriptV3", "description": "", "cborHex": "46450101002499" }' > "$SCRIPT"
SCRIPT_ADDR=$(cardano-cli address build --payment-script-file "$SCRIPT" --testnet-magic "$MAGIC")

cli conway transaction build \
  --tx-in "$(largest_utxo "$ADDR1")" \
  --tx-out "$SCRIPT_ADDR+10000000" \
  --tx-out-inline-datum-value 42 \
  --change-address "$ADDR1" \
  --out-file "$WORK/lock.body.json"
cardano-cli conway transaction sign \
  --tx-body-file "$WORK/lock.body.json" \
  --signing-key-file "$KEYS/utxo1/utxo.skey" \
  --testnet-magic "$MAGIC" \
  --out-file "$WORK/lock.signed.json"
cli conway transaction submit --tx-file "$WORK/lock.signed.json"
LOCKED="$(cardano-cli conway transaction txid --tx-file "$WORK/lock.signed.json" --output-text)#0"
wait_for 120 utxo_exists "$LOCKED" || fail "the funds are not locked at the script"

cli conway transaction build \
  --tx-in "$LOCKED" \
  --tx-in-script-file "$SCRIPT" \
  --tx-in-inline-datum-present \
  --tx-in-redeemer-value 0 \
  --tx-in-collateral "$(largest_utxo "$ADDR2")" \
  --change-address "$ADDR2" \
  --out-file "$WORK/body.json"
cardano-cli conway transaction sign \
  --tx-body-file "$WORK/body.json" \
  --signing-key-file "$KEYS/utxo2/utxo.skey" \
  --testnet-magic "$MAGIC" \
  --out-file "$WORK/signed.json"

CONWAY_TX_ID=$(cardano-cli conway transaction txid --tx-file "$WORK/signed.json" --output-text)
CONWAY_TX_CBOR=$(jq -r .cborHex "$WORK/signed.json")
CONWAY_PRODUCER_PID=$(cat "$WORK/env/logs/node1/node.pid")
CONWAY_DUMP_FILE="$WORK/ledger-state.cbor"
export CONWAY_TX_ID CONWAY_TX_CBOR CONWAY_PRODUCER_PID CONWAY_DUMP_FILE
echo "Built transaction $CONWAY_TX_ID."

"$@"

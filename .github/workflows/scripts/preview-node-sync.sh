#!/usr/bin/env bash

# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at http://mozilla.org/MPL/2.0/.

# Run the preview node and query its progress until the requested fraction is met.
# CONFDIR, RUNNER_TEMP and CARDANO_NODE_VERSION are provided by the workflow.
# Leave room for cleanup before the workflow step's 300-minute timeout.
set -euo pipefail
SYNC_LEVEL="${1:-1}"
if ! jq -en --arg level "$SYNC_LEVEL" '$level | tonumber | . >= 0 and . <= 1' >/dev/null; then
  echo "::error::Synchronization level must be between 0 and 1." >&2
  exit 1
fi

SYNC_TIMEOUT_SECONDS="${SYNC_TIMEOUT_SECONDS:-17400}"
if [[ ! "$SYNC_TIMEOUT_SECONDS" =~ ^[1-9][0-9]*$ ]]; then
  echo "::error::SYNC_TIMEOUT_SECONDS must be a positive integer." >&2
  exit 1
fi
sync_deadline=$((SECONDS + SYNC_TIMEOUT_SECONDS))

# First slot of the Dijkstra era on preview (epoch 1525).
DIJKSTRA_START_SLOT=131760000
SNAPSHOT_TIMEOUT_SECONDS="${SNAPSHOT_TIMEOUT_SECONDS:-5400}"

docker run -d --name cardano-node \
  -v "$RUNNER_TEMP/db-preview:/db" \
  -v "$RUNNER_TEMP/ipc:/ipc" \
  -v "$CONFDIR:/config" \
  "ghcr.io/intersectmbo/cardano-node:$CARDANO_NODE_VERSION" run --config /config/config.json --database-path /db --socket-path /ipc/node.socket --topology /config/topology.json

check_deadline() {
  if [ "$SECONDS" -ge "$sync_deadline" ]; then
    echo "::error::Timed out waiting for node to sync." >&2
    docker logs --tail 100 cardano-node >&2 || true
    exit 1
  fi
}

check_running() {
  if [ "$(docker inspect --format '{{.State.Running}}' cardano-node)" != true ]; then
    echo "::error::cardano-node stopped before reaching the sync target." >&2
    docker logs --tail 100 cardano-node >&2 || true
    exit 1
  fi
}

# The socket opens only after the ledger replay, which can start from genesis.
echo "Waiting for node socket..."
while [ ! -S "$RUNNER_TEMP/ipc/node.socket" ]; do
  check_running
  check_deadline
  sleep 5
done

echo "Waiting for sync to reach $SYNC_LEVEL..."
query_failures=0
while true; do
  check_running
  check_deadline
  # docker exec bypasses the image's CLI wrapper, so supply the socket explicitly.
  if ! tip=$(docker exec cardano-node cardano-cli query tip --testnet-magic 2 --socket-path /ipc/node.socket); then
    query_failures=$((query_failures + 1))
    if [ "$query_failures" -ge 12 ]; then
      echo "::error::Twelve consecutive tip queries failed." >&2
      docker logs --tail 100 cardano-node >&2 || true
      exit 1
    fi
    sleep 5
    continue
  fi
  query_failures=0
  # A successful query can omit progress while the node is initializing.
  # Missing progress is not zero, even when the requested target is zero.
  if ! progress=$(jq -er '.syncProgress // empty | tonumber | select(. >= 0 and . <= 100)' <<< "$tip"); then
    echo "Waiting for node to report sync progress..." >&2
    sleep 5
    continue
  fi
  echo "Sync progress: ${progress}%"
  if jq -en --argjson progress "$progress" --argjson level "$SYNC_LEVEL" \
      '$progress >= ($level * 100)' >/dev/null; then
    echo "Reached target sync level"
    break
  fi
  sleep 30
done

# A partial sync need not reach the Dijkstra era.
if jq -en --argjson level "$SYNC_LEVEL" '$level < 1' >/dev/null; then
  exit 0
fi

# The node writes `meta` last, so a snapshot without it is incomplete.
dijkstra_snapshot() {
  local meta slot
  for meta in "$RUNNER_TEMP"/db-preview/ledger/*/meta; do
    [ -f "$meta" ] || continue
    slot=$(basename "$(dirname "$meta")")
    slot="${slot%%_*}"
    if [[ "$slot" =~ ^[0-9]+$ ]] && [ "$slot" -ge "$DIJKSTRA_START_SLOT" ]; then
      return 0
    fi
  done
  return 1
}

echo "Waiting for a ledger snapshot from the Dijkstra era..."
deadline=$((SECONDS + SNAPSHOT_TIMEOUT_SECONDS))
until dijkstra_snapshot; do
  check_running
  check_deadline
  if [ "$SECONDS" -ge "$deadline" ]; then
    echo "::error::No ledger snapshot at or after slot $DIJKSTRA_START_SLOT; the saved database would replay on every run." >&2
    docker logs --tail 100 cardano-node >&2 || true
    exit 1
  fi
  sleep 30
done
ls "$RUNNER_TEMP/db-preview/ledger"

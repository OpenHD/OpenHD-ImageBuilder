#!/usr/bin/env bash
set -euo pipefail

: "${FLEETCONTROL_DEV_IMAGE_TOKEN:?FLEETCONTROL_DEV_IMAGE_TOKEN is required}"
: "${GITHUB_RUN_ID:?GITHUB_RUN_ID is required}"
: "${1:?At least one platform is required}"
payload=$(jq -nc '$ARGS.positional | {platforms: .}' --args "$@")
curl --fail-with-body --retry 5 --retry-all-errors \
  --request POST --header "Authorization: Bearer $FLEETCONTROL_DEV_IMAGE_TOKEN" \
  --header 'Content-Type: application/json' --data "$payload" \
  "https://openhd.tech/api/internal/dev-images/$GITHUB_RUN_ID/promote" |
  jq -e --arg run "$GITHUB_RUN_ID" --argjson requested "$payload" '
    . as $result | .ok and all($requested.platforms[];
      . as $platform |
      ([$result.release.images[] | select(.platform == $platform)] |
        length == 1 and .[0].run_id == $run))'
printf 'Verified active run %s for %s\n' "$GITHUB_RUN_ID" "$*"

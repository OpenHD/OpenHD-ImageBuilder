#!/bin/bash
# Uploads images to Igor and publishes them. Needs curl, jq and, depending on the files, xz/gzip/unzip.
set -euo pipefail

usage() {
  cat >&2 <<'U'
Usage: IGOR_URL=https://… IGOR_TOKEN=igor_ci_… igor-publish.sh OPTIONS FILE...
  --channel nightly|testing|release   required
  --version VERSION                   required, e.g. 2.7.0 or 2.7.0-nightly.20261208
  --device SLUG                       device of the files that follow, see $IGOR_URL/api/devices (e.g. x20, raspberry-pi-5);
                                      may be given again between files: --device x20 a.img.xz --device raspberry-pi-5 b.img.xz
  --kind image|update                 image for a card (default) or update package, for the files that follow
  --category NAME                     group in older ImageWriters (default: the name of the device); required without --device
  --name NAME                         shown in the ImageWriter (default: file name)
  --description TEXT, --icon URL, --init-format FORMAT
  --build ID                          build the files come from (default on GitHub: run id and attempt); a new build of a
                                      published testing or nightly version replaces the files of the older build
  --branch NAME                       git branch of the build (default on GitHub: the branch of the run)
  --draft                             upload only, publish later
With files: publishes just these files, so parallel build jobs do not wait for each other and a failed job holds back nothing.
Without files: publishes everything that has been uploaded with --draft.
U
  exit 2
}

channel='' version='' category='' name='' description='' icon='' init=systemd publish=true device='' kind=IMAGE
build='' branch=''
[ -z "${GITHUB_RUN_ID:-}" ] || build="$GITHUB_RUN_ID-${GITHUB_RUN_ATTEMPT:-1}"
[ "${GITHUB_REF_TYPE:-}" != branch ] || branch=${GITHUB_REF_NAME:-}
files=() devices=() kinds=() own=()
while [ $# -gt 0 ]; do
  case "$1" in
    --draft) publish=false; shift ;;
    --channel|--version|--category|--name|--description|--icon|--init-format|--device|--kind|--build|--branch)
      [ $# -ge 2 ] || usage
      case "$1" in
        --channel) channel=${2^^} ;; --version) version=$2 ;; --category) category=$2 ;; --name) name=$2 ;;
        --description) description=$2 ;; --icon) icon=$2 ;; --init-format) init=$2 ;;
        --device) device=$2 ;; --build) build=$2 ;; --branch) branch=$2 ;; --kind) kind=${2^^}; [[ $kind =~ ^(IMAGE|UPDATE)$ ]] || usage ;;
      esac
      shift 2 ;;
    --) shift; for f in "$@"; do files+=("$f") devices+=("$device") kinds+=("$kind"); done; break ;;
    -*) usage ;;
    *) files+=("$1") devices+=("$device") kinds+=("$kind"); shift ;;
  esac
done
[[ ${IGOR_PARALLEL:-4} =~ ^[1-9][0-9]?$ ]] || { echo "IGOR_PARALLEL must be a number from 1 to 99" >&2; exit 2; }
: "${IGOR_URL:?}" "${IGOR_TOKEN:?}"
[ -n "$channel" ] && [ -n "$version" ] || usage
for d in "${devices[@]}"; do [ -n "$d" ] || [ -n "$category" ] || usage; done
for f in "${files[@]}"; do [ -f "$f" ] || { echo "Not a file: $f" >&2; exit 1; }; done

# The token only travels encrypted; plain http only to this machine (local test setups)
case "${IGOR_URL,,}" in
  https://*|http://localhost[:/]*|http://localhost|http://127.0.0.1[:/]*|http://127.0.0.1|http://igor.localhost[:/]*|http://igor.localhost) ;;
  *) echo "IGOR_URL must use https: the token must not travel unencrypted" >&2; exit 1 ;;
esac

# The token goes through a file descriptor, so it does not show up in the process list
api() { # path json [seconds]: an answer that never comes ends the attempt. Checking a large file takes minutes.
  curl -sS --fail-with-body --connect-timeout 30 --max-time "${3:-900}" --retry 3 -K <(printf 'header = "Authorization: Bearer %s"\n' "$IGOR_TOKEN") \
    -H 'Content-Type: application/json' -d "$2" "${IGOR_URL%/}/api/ci/releases$1" || { echo >&2; return 1; }
}

unpack() {
  case "$1" in
    *.xz) xz -dc -- "$1" ;;
    *.gz) gzip -dc -- "$1" ;;
    *.zip) unzip -p "$1" ;;
    *) cat -- "$1" ;;
  esac
}

# One part: cut out, checked and sent; storage refuses it if the checksum does not fit. A part that fails or stalls
# is sent again with a new permission, the others are not affected.
send_part() ( # path file size number dir
  set -euo pipefail
  part="$5/$4"
  trap 'rm -f "$part"' EXIT
  # Called with ||, so bash does not stop at an error by itself
  dd if="$2" of="$part" bs="$3" skip=$(($4 - 1)) count=1 iflag=fullblock status=none || { echo "Part $4 could not be read" >&2; exit 1; }
  sha=$(sha256sum <"$part" | cut -d' ' -f1) || exit 1
  for try in 1 2 3 4 5; do
    if permission=$(api "$1/parts/$4" "{\"sha256\":\"$sha\"}" 60); then
      headers=()
      while IFS= read -r h; do headers+=(-H "$h"); done < <(jq -r '.headers | to_entries[] | "\(.key): \(.value)"' <<<"$permission")
      if curl -sS --fail-with-body --connect-timeout 30 --speed-limit 1024 --speed-time 60 -H 'Content-Type:' "${headers[@]}" \
          -D "$part.headers" -o "$part.answer" -T "$part" "$(jq -er .url <<<"$permission")"; then
        etag=$(tr -d '\r' <"$part.headers" | sed -n 's/^[Ee][Tt][Aa][Gg]: *//p' | tail -1)
        [ -n "$etag" ] || { echo "Storage did not confirm part $4" >&2; exit 1; }
        jq -n --arg etag "$etag" --arg sha256 "$sha" '{$etag, $sha256}' >"$part.done" && mv "$part.done" "$5/$4.json" || exit 1
        exit 0
      fi
      [ ! -s "$part.answer" ] || { head -c 500 "$part.answer"; echo; } >&2
    fi
    [ "$try" = 5 ] || { echo "Part $4 failed, trying again ($try)" >&2; sleep $((try * 5)); }
  done
  echo "Part $4 could not be uploaded" >&2
  exit 1
)

in_parts() ( # path file size count sha256
  set -euo pipefail
  dir=$(mktemp -d) n=0 finished=0 said=0 began=$SECONDS name=$(basename "$2")
  trap 'rm -rf "$dir"' EXIT
  while [ "$finished" -lt "$4" ]; do
    while [ "$n" -lt "$4" ] && [ "$(jobs -rp | wc -l)" -lt "${IGOR_PARALLEL:-4}" ]; do
      n=$((n + 1))
      { send_part "$1" "$2" "$3" "$n" "$dir" || touch "$dir/failed"; } &
    done
    wait -n || true
    running=$(jobs -rp | wc -l)
    # What counts are the parts storage confirmed, not which job ended
    finished=$(find "$dir" -name '*.json' | wc -l)
    if [ -e "$dir/failed" ] || { [ "$running" = 0 ] && [ "$n" = "$4" ] && [ "$finished" -lt "$4" ]; }; then
      wait
      echo "$name: upload failed" >&2
      exit 1
    fi
    percent=$((finished * 100 / $4))
    if [ $((percent / 10)) -gt "$said" ]; then
      said=$((percent / 10))
      echo "$name: $percent % after $((SECONDS - began)) s" >&2
    fi
  done
  # Igor does not read the whole file again, so what was sent has to be what was announced
  [ "$(sha256sum <"$2" | cut -d' ' -f1)" = "$5" ] || { echo "$name changed during the upload" >&2; exit 1; }
  api "$1/finish" "$(for ((n = 1; n <= $4; n++)); do cat "$dir/$n.json"; done | jq -sc '{parts: .}')"
)

build_url=''
[ -z "${GITHUB_RUN_ID:-}" ] || [ -z "${GITHUB_REPOSITORY:-}" ] || build_url="${GITHUB_SERVER_URL:-https://github.com}/${GITHUB_REPOSITORY:-unknown}/actions/runs/$GITHUB_RUN_ID"
answer=$(api '' "$(jq -n --arg v "$version" --arg c "$channel" --arg s "${GITHUB_SHA:-}" --arg b "$build_url" --arg build "$build" --arg branch "$branch" \
  '{version:$v, channel:$c, commit:$s} + (if $b == "" then {} else {buildUrl:$b} end)
   + (if $build == "" then {} else {build:$build} end) + (if $branch == "" then {} else {branch:$branch} end)')") || { echo "$answer" >&2; exit 1; }
id=$(jq -er .id <<<"$answer")

for i in "${!files[@]}"; do
  f=${files[$i]} file=$(basename "${files[$i]}")
  echo "$file: checking" >&2
  sha=$(sha256sum <"$f" | cut -d' ' -f1)
  tmp=$(mktemp -d)
  unpack "$f" | tee >(wc -c >"$tmp/size") | sha256sum | cut -d' ' -f1 >"$tmp/sha"
  until [ -s "$tmp/size" ]; do sleep 0.1; done
  answer=$(api "/$id/files" "$(jq -n --arg filename "$file" --argjson size "$(stat -c %s "$f")" --arg sha256 "$sha" \
    --argjson extractSize "$(tr -d ' ' <"$tmp/size")" --arg extractSha256 "$(cat "$tmp/sha")" --arg name "${name:-$file}" \
    --arg description "$description" --arg icon "$icon" --arg category "$category" --arg initFormat "$init" \
    --arg device "${devices[$i]}" --arg kind "${kinds[$i]}" --arg build "$build" \
    '$ARGS.named + {parts: true} | if .device == "" then del(.device) else . end | if .build == "" then del(.build) else . end')") || { echo "$answer" >&2; exit 1; }
  own+=("$(jq -er .file.id <<<"$answer")")
  rm -r "$tmp"
  if [ "$(jq -r '.partSize // 0' <<<"$answer")" -gt 0 ]; then
    in_parts "/$id/files/${own[-1]}" "$f" "$(jq -r .partSize <<<"$answer")" "$(jq -r .parts <<<"$answer")" "$sha"
    continue
  fi
  headers=()
  while IFS= read -r h; do headers+=(-H "$h"); done < <(jq -r '.upload.headers | to_entries[] | "\(.key): \(.value)"' <<<"$answer")
  echo "$file: uploading" >&2
  curl -sS --fail-with-body --retry 3 -H 'Content-Type:' "${headers[@]}" -T "$f" "$(jq -er .upload.url <<<"$answer")" >&2
done

if $publish; then
  answer=$(api "/$id/publish" "$(printf '%s\n' "${own[@]}" | jq -R . | jq -sc '{files: map(select(. != ""))}')") || { echo "$answer" >&2; exit 1; }
  if [ "$(jq -r '.status // "PUBLISHED"' <<<"$answer")" = DRAFT ]; then
    # A stage started from Igor: it goes out once the whole build is through, the final version when a person says so
    echo "Uploaded $version; Igor holds it back until the build is complete" >&2
  else
    echo "Published $version to ${channel,,}" >&2
  fi
else
  echo "Uploaded to draft $version" >&2
fi

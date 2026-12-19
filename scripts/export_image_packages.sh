#!/usr/bin/env bash
# Writes the package list of the finished image and checks it against the pins.
#   export_image_packages.sh MOUNTED_ROOT OUTPUT [PINS]
# install-current-components.sh leaves /openhd_image_packages.txt in the image: the OpenHD feed packages at install
# time. Later steps may still change packages, so the versions are read again from the image's dpkg status; packages
# removed since then drop out. The final list replaces the copies inside the image and goes to OUTPUT. With PINS (a
# pinned stage build), the final list must equal the pins exactly, or the build fails.
set -euo pipefail
root="${1:?mounted image root}"
output="${2:?output file}"
pins="${3:-}"
names="${root}/openhd_image_packages.txt"
rm -f "$output"
if [[ ! -e $names ]]; then
  [[ -z $pins ]] || { echo "Pinned build, but the image has no package list" >&2; exit 1; }
  exit 0
fi
final="$(mktemp)"
trap 'rm -f "$final"' EXIT
# Installed version of every listed package (dpkg status: blank-line separated records)
awk 'NR == FNR { split($0, p, "="); want[p[1]] = 1; next }
     /^Package: / { pkg = $2 } /^Status: / { st = substr($0, 9) } /^Version: / { ver = $2 }
     /^$/ { if (pkg in want && st == "install ok installed") print pkg "=" ver; pkg = st = ver = "" }
     END { if (pkg in want && st == "install ok installed") print pkg "=" ver }' \
  "$names" "${root}/var/lib/dpkg/status" | sort -u > "$final"
rm -f "$names"
for copy in "${root}/usr/share/openhd/image-packages.txt" "${root}/boot/openhd/image-packages.txt"; do
  [[ -d $(dirname "$copy") ]] && install -m 0644 "$final" "$copy"
done
install -m 0644 "$final" "$output"
if [[ -n $pins ]]; then
  if ! difference="$(diff <(grep -v '^\s*\(#\|$\)' "$pins" | sort -u) "$final")"; then
    echo "The finished image does not hold exactly the pinned packages (< pinned, > in the image):" >&2
    echo "$difference" >&2
    rm -f "$output"
    exit 1
  fi
  echo "The finished image holds exactly the $(wc -l < "$final") pinned packages"
fi

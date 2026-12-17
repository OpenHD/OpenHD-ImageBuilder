#!/usr/bin/env bash
set -euo pipefail

firmware="${1:?X21 USB firmware ZIP is required}"
basename="${firmware##*/}"
stem="${basename%.zip}"
# Older ImageWriter versions accept hyphens but reject dots in X21 ZIP names.
catalog_file="$(dirname "$firmware")/${stem//./-}.zip"
if [[ "$firmware" != "$catalog_file" ]]; then
  ln -- "$firmware" "$catalog_file"
fi
bash "$(dirname "$0")/publish_dev_image.sh" x21b "$catalog_file" none

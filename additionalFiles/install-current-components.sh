#!/usr/bin/env bash
# Install the newest indexed component versions from the selected OpenHD feed.
set -euo pipefail
channel="${OPENHD_COMPONENT_CHANNEL:-release}"
[[ -e /opt/additionalFiles/dev-build ]] && channel=dev-release
packages=("${OPENHD_PACKAGE:-openhd}" openhd-sys-utils open-hd-web-ui)
if [[ "${OPENHD_LITE_IMAGE:-false}" != true && "${RPI5:-false}" != true && "${OS:-}" != debian-X20 ]]; then
  qopenhd_package="${QOPENHD_PACKAGE:-qopenhd}"
  case "${OS:-}" in
    radxa-debian-rock5*) qopenhd_package=qopenhd-native-rk3588 ;;
    radxa-debian-rock-cm3*|radxa-debian-rock3*) qopenhd_package=qopenhd-native-rk3566 ;;
  esac
  packages+=("$qopenhd_package")
fi
# The Pi 4 and CM4 FKMS decoder lives in openhd-userland. Some newer
# epoch-numbered builds only ship fpv_video0.bin (H.264).
if [[ $channel == dev-release && ${OS:-} == raspbian && ${RPI5:-false} != true && ${OPENHD_LITE_IMAGE:-false} != true ]]; then
  packages+=(openhd-userland)
fi
userland_has_pi_player() (
  set -e
  local tmp
  tmp=$(mktemp -d)
  trap 'rm -rf -- "$tmp"' EXIT
  cd "$tmp"
  apt-get -qq download "openhd-userland=$1" >&2 || return 1
  dpkg-deb --fsys-tarfile ./*.deb | tar -tf - | grep -Fx './usr/local/bin/openhd_pi_vid' >/dev/null
)
specs=()
rk356x_camera_image=false
case "${OS:-}" in
  radxa-debian-rock3a|radxa-debian-rock3b|radxa-debian-rock-cm3)
    [[ -n ${OPENHD_OCHIN_CARRIER:-} ]] || rk356x_camera_image=true
    ;;
esac
for package in "${packages[@]}"; do
  newest=""
  current_generation=""
  while read -r version; do
    if [[ -z "$newest" ]] || dpkg --compare-versions "$version" gt "$newest"; then
      if [[ $package == openhd-userland ]] && ! userland_has_pi_player "$version"; then
        continue
      fi
      newest="$version"
    fi
    # The old epoch-1 packages sort above the current dated CI packages.
    if [[ $channel == dev-release ]]; then
      case "$package:${version#*:}" in
        openhd:3.0-rc*|openhd-x20:3.0-rc*|openhd:3.0-beta*|openhd-x20:3.0-beta*) ;;
        qopenhd:3.0-rc*|qopenhd-native-rk3566:3.0-rc*|qopenhd-native-rk3588:3.0-rc*) ;;
        qopenhd-native-rk3566:3.0-alpha*) [[ $rk356x_camera_image == true ]] || continue ;;
        *) continue ;;
      esac
      if [[ -z $current_generation ]] || dpkg --compare-versions "$version" gt "$current_generation"; then
        current_generation=$version
      fi
    fi
  done < <(apt-cache madison "$package" | awk -F '|' -v feed="/openhd/$channel/" 'index($3, feed) {gsub(/^[ \t]+|[ \t]+$/, "", $2); print $2}')
  newest=${current_generation:-$newest}
  if [[ -z "$newest" ]]; then
    echo "No $channel package indexed for $package on $(dpkg --print-architecture)" >&2
    exit 1
  fi
  echo "Selected $channel component: $package=$newest"
  specs+=("$package=$newest")
  apt-mark unhold "$package" >/dev/null
done
apt-get -y --allow-downgrades --reinstall --no-install-recommends \
  -o Acquire::Retries=5 -o Dpkg::Options::=--force-confnew install "${specs[@]}"
mkdir -p /usr/share/openhd /boot/openhd
# Updated base images may still contain the retired source pins.
rm -f /usr/share/openhd/release-components.json
manifest=/usr/share/openhd/image-components.txt
: > "$manifest"
for spec in "${specs[@]}"; do
  package="${spec%%=*}"
  expected="${spec#*=}"
  installed="$(dpkg-query -W -f='${Version}' "$package")"
  [[ "$installed" == "$expected" ]] || { echo "Component mismatch: $spec, installed $installed" >&2; exit 1; }
  if [[ $package == openhd-userland ]]; then
    # Older Pi SysUtils silently starts its H.264 pipeline for HEVC requests.
    pi_sysutils=$(dpkg-query -W -f='${Version}' openhd-sys-utils)
    dpkg --compare-versions "$pi_sysutils" ge '1:4.2.170' || {
      echo "Pi HEVC requires openhd-sys-utils >= 1:4.2.170, found $pi_sysutils" >&2
      exit 1
    }
    /usr/local/bin/openhd_pi_vid --supports-hevc
  fi
  printf '%s=%s\n' "$package" "$installed" >> "$manifest"
done
cat "$manifest"
cp "$manifest" /boot/openhd/image-components.txt
if [[ -f /opt/additionalFiles/image-release ]]; then
  install -m 0644 /opt/additionalFiles/image-release /usr/share/openhd/image-release
  cp /usr/share/openhd/image-release /boot/openhd/image-release
fi

bash "$(dirname "$0")/install-rockchip-iq-files.sh"
bash "$(dirname "$0")/install-rock3-hdmi-csi.sh"
if [[ -n "${OPENHD_OCHIN_CARRIER:-}" ]] &&
   ! grep -Fq '"id": "ochin-cm3"' /usr/share/openhd/settings/imagewriter-settings.json; then
  echo 'The selected OpenHD package does not include the OCHIN Air camera profiles.' >&2
  exit 1
fi
bash "$(dirname "$0")/install-ochin-cameras.sh"
if [[ "${OPENHD_ZERO3W_IMX708:-false}" == true ]]; then
  apt-get -y --no-install-recommends -o Acquire::Retries=5 install \
    build-essential cmake pkg-config patch device-tree-compiler v4l-utils git
  if ! python3 -c 'import numpy; from rknnlite.api import RKNNLite'; then
    apt-get -y --no-install-recommends -o Acquire::Retries=5 install \
      python3-numpy python3-rknnlite2 rknpu2-rk356x
    python3 -c 'import numpy; from rknnlite.api import RKNNLite'
  fi
  bash "$(dirname "$0")/configure-zero3w-imx708.sh"
  bash "$(dirname "$0")/configure-zero3w-uart.sh"
fi
bash "$(dirname "$0")/install-rk356x-imx477.sh" --require-camera-profile
bash "$(dirname "$0")/configure-rockchip-native.sh"

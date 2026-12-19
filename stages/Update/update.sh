#!/usr/bin/env bash
set -euo pipefail

trap 'echo "ERROR: failed at line $LINENO"; exit 1' ERR

# Require root
if [[ ${EUID:-$(id -u)} -ne 0 ]]; then
  echo "Please run as root (e.g. sudo $0)"
  exit 1
fi

export DEBIAN_FRONTEND=noninteractive APT_LISTCHANGES_FRONTEND=none
apt_with_retries() {
  local attempt
  local status=1

  for attempt in 1 2 3; do
    echo "Running apt operation (attempt ${attempt}/3): $*"
    if apt -o Dpkg::Options::=--force-confnew \
      -o APT::Install-Recommends=false \
      -o Acquire::Retries=5 \
      -o Acquire::http::Timeout=30 \
      -o Acquire::https::Timeout=30 \
      -y --allow-downgrades "$@"; then
      return 0
    else
      status=$?
    fi
    sleep $((attempt * 2))
  done

  return "${status}"
}
APT="apt_with_retries"
OPENHD_MEDIA_RUNTIME_PACKAGES="libsodium23 libgstreamer1.0-0 libgstreamer-plugins-base1.0-0 gstreamer1.0-tools gstreamer1.0-plugins-base gstreamer1.0-plugins-good gstreamer1.0-plugins-bad gstreamer1.0-plugins-ugly libsdl2-2.0-0"
if [[ "${RPI5:-false}" == "true" ]]; then
  OPENHD_MEDIA_RUNTIME_PACKAGES+=" gstreamer1.0-libcamera"
fi

ensure_rtlsdr_runtime() {
  if dpkg-query -W -f='${db:Status-Abbrev}' librtlsdr0 2>/dev/null | grep -q '^ii'; then
    return 0
  fi

  if apt-cache show librtlsdr0 >/dev/null 2>&1; then
    if $APT install librtlsdr0; then
      return 0
    fi
    echo "Repository librtlsdr0 install failed; trying the pinned amd64 package." >&2
  fi

  if [[ "$(dpkg --print-architecture)" != "amd64" ]]; then
    echo "librtlsdr0 is unavailable for $(dpkg --print-architecture)." >&2
    return 1
  fi

  # Ubuntu Noble replaced librtlsdr0 with an ABI-incompatible librtlsdr2,
  # while the current OpenHD amd64 package still links librtlsdr.so.0.
  local package=/tmp/librtlsdr0_0.6.0-4_amd64.deb
  curl -fsSL --retry 4 --retry-all-errors \
    https://archive.ubuntu.com/ubuntu/pool/universe/r/rtl-sdr/librtlsdr0_0.6.0-4_amd64.deb \
    -o "${package}"
  echo '55fae12bca5dd27c4a5dca2937b018b134a7c6fa37261f3113822ab6e36d050f  /tmp/librtlsdr0_0.6.0-4_amd64.deb' \
    | sha256sum -c -
  apt -o Dpkg::Options::=--force-confnew -y install "${package}"
  rm -f "${package}"
}
if [[ "${OS:-}" == "radxa-debian-rock5a" ||
      "${OS:-}" == "radxa-debian-rock5b" ]]; then
  OPENHD_MEDIA_RUNTIME_PACKAGES+=" gstreamer1.0-rockchip1"
fi

run_depmod_for_installed_kernels() {
  local modules_root
  local kernel_version
  local ran_depmod=false

  for modules_root in /lib/modules /usr/lib/modules; do
    [[ -d "${modules_root}" ]] || continue

    while IFS= read -r kernel_version; do
      echo "Running depmod for target kernel ${kernel_version}"
      depmod -a "${kernel_version}"
      ran_depmod=true
    done < <(find "${modules_root}" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' | sort -u)
  done

  if [[ "${ran_depmod}" != "true" ]]; then
    echo "No target kernel module directories found for depmod."
  fi
}

print_linux_package_metadata() {
  local package_regex="${LINUX_METADATA_PACKAGE_REGEX:-^linux-(headers|image|libc-dev)}"

  echo "#######################################################"
  echo "#######################################################"
  echo "#######################################################"
  echo "#######################################################"
  echo "#######################################################"
  echo "Metadata for installed Linux kernel-related packages:"
  echo "Package regex: ${package_regex}"

  while read -r package; do
    echo
    echo "#######################################################"
    echo "### ${package}"
    echo "#######################################################"

    echo
    echo "### dpkg status"
    dpkg-query -s "${package}" || true

    echo
    echo "### apt policy"
    apt-cache policy "${package}" || true

    echo
    echo "### apt show"
    apt-cache show --no-all-versions "${package}" || true

    echo
    echo "### apt source metadata"
    apt-cache showsrc "${package}" || true

    echo
    echo "### apt madison"
    apt-cache madison "${package}" || true

    echo
    echo "### dpkg info files"
    find /var/lib/dpkg/info -maxdepth 1 -type f -name "${package}.*" -print || true

    if [[ -d "/usr/share/doc/${package}" ]]; then
      echo
      echo "### doc metadata files"
      find "/usr/share/doc/${package}" -maxdepth 1 -type f \
        \( -name 'copyright' -o -name 'changelog*' -o -name 'NEWS*' -o -name 'README*' \) \
        -print || true
    fi
  done < <(
    dpkg-query -W -f='${db:Status-Abbrev}\t${binary:Package}\n' \
      | awk -v regex="${package_regex}" '$1 ~ /^ii/ && $2 ~ regex { print $2 }'
  )
}

remove_dead_bullseye_sources() {
  echo "Disabling retired Bullseye backports and security APT sources..."

  local files=(/etc/apt/sources.list)
  if compgen -G "/etc/apt/sources.list.d/*.list" > /dev/null; then
    files+=(/etc/apt/sources.list.d/*.list)
  fi

  for f in "${files[@]}"; do
    [[ -f "$f" ]] || continue
    # Match the suite, including security mirrors served by deb.debian.org.
    # Keep base Bullseye and supported releases' security sources enabled.
    sed -i -E '/[[:space:]]bullseye-(backports|security)([[:space:]]|$)/s/^[[:space:]]*deb/# &/' "$f"
  done
}

remove_unindexed_openhd_any_distribution_repos() {
  rm -f /etc/apt/sources.list.d/openhd-release-any.list \
    /etc/apt/sources.list.d/openhd-dev-release-any.list
}

setup_openhd_repository() {
  local channel="$1"
  local source_file="/etc/apt/sources.list.d/openhd-${channel}.list"
  local attempt

  if [[ "${OS:-}" == "radxa-debian-cubie" && "${channel}" == "dev-release" ]]; then
    # Cubie ships gpg/gpgv from a newer security revision than the base
    # gnupg metapackage. Use the existing tools to install the same signed
    # Cloudsmith feed without downgrading the image's cryptographic tools.
    local key_file
    local distro codename version
    command -v gpg >/dev/null
    distro="$(. /etc/os-release; echo "$ID")"
    codename="$(. /etc/os-release; echo "$VERSION_CODENAME")"
    version="$(. /etc/os-release; echo "$VERSION_ID")"
    key_file="$(mktemp)"
    curl -fsSL --retry 4 --retry-all-errors \
      https://dl.cloudsmith.io/public/openhd/dev-release/gpg.F0CA89D23AE83112.key \
      -o "${key_file}"
    mkdir -p /usr/share/keyrings /etc/apt/sources.list.d
    gpg --batch --yes --dearmor \
      -o /usr/share/keyrings/openhd-dev-release-archive-keyring.gpg "${key_file}"
    rm -f "${key_file}"
    chmod 644 /usr/share/keyrings/openhd-dev-release-archive-keyring.gpg
    curl -fsSL --retry 4 --retry-all-errors \
      "https://dl.cloudsmith.io/public/openhd/dev-release/config.deb.txt?distro=${distro}&codename=${codename}&version=${version}&arch=$(dpkg --print-architecture)" \
      -o "${source_file}"
    chmod 644 "${source_file}"
    return 0
  fi

  rm -f "${source_file}"
  for attempt in 1 2 3; do
    echo "Configuring OpenHD ${channel} repository (attempt ${attempt}/3)"
    if curl -1fsSL --retry 4 --retry-all-errors \
      "https://dl.cloudsmith.io/public/openhd/${channel}/setup.deb.sh" \
      | bash; then
      if [[ -s "${source_file}" ]]; then
        return 0
      fi
      echo "Cloudsmith setup completed without creating ${source_file}." >&2
    fi
    sleep $((attempt * 2))
  done

  echo "Failed to configure the OpenHD ${channel} repository." >&2
  return 1
}

refresh_apt_indices() {
  local attempt
  for attempt in 1 2 3; do
    echo "Refreshing APT indices (attempt ${attempt}/3)"
    if apt-get update; then
      return 0
    fi
    sleep $((attempt * 2))
  done
  echo "Failed to refresh APT indices after 3 attempts." >&2
  return 1
}

# Run before any repository bootstrap or APT operation, in both update modes.
remove_dead_bullseye_sources

if [[ "${OS:-}" == "radxa-debian-cubie" ]]; then
  # Cubie's base image already contains security-updated libc and libsodium.
  # Preserve matching development packages using the signed pre-retirement
  # snapshot. Only this frozen source bypasses its expired Valid-Until date.
  echo 'deb [check-valid-until=no] https://snapshot.debian.org/archive/debian-security/20260901T000000Z/ bullseye-security main' \
    > /etc/apt/sources.list.d/openhd-cubie-bullseye-security-snapshot.list
fi

if [[ "${UPDATE_LINUX_PACKAGES_ONLY:-false}" == "true" && "${OPENHD_LITE_IMAGE:-false}" != "true" ]]; then
  remove_unindexed_openhd_any_distribution_repos
  setup_openhd_repository dev-release
  refresh_apt_indices
  if [[ -n "${OPENHD_RUNTIME_PACKAGES:-}" ]]; then
    $APT install ${OPENHD_RUNTIME_PACKAGES}
  fi
  if [[ -n "${KERNEL_PACKAGES:-}" ]]; then
    $APT install ${KERNEL_PACKAGES}
  fi
  bash /opt/additionalFiles/prepare-devourer-image.sh
  print_linux_package_metadata
  echo "Done. UPDATE_LINUX_PACKAGES_ONLY is set, skipping OpenHD/QOpenHD package changes."
  exit 0
fi

fix_apt_sources() {
  echo "Sanitizing APT sources for CI…"

  local files=(/etc/apt/sources.list)
  if compgen -G "/etc/apt/sources.list.d/*.list" > /dev/null; then
    files+=(/etc/apt/sources.list.d/*.list)
  fi

  for f in "${files[@]}"; do
    [[ -f "$f" ]] || continue

    # Disable bullseye-backports (no Release file anymore)
    sed -i '/bullseye-backports/s/^/#/' "$f" || true

    # Disable Radxa repos for full images (broken GPG in some CI chroots).
    # Lite images need Radxa kernel packages, so they repair the keyring below.
    if [[ "${OPENHD_LITE_IMAGE:-false}" != "true" ]]; then
      sed -i '/radxa-repo.github.io/s/^/#/' "$f" || true
    fi
  done

  echo "APT source cleanup done."
}

fix_apt_sources

refresh_radxa_apt_for_lite() {
  if [[ "${OPENHD_LITE_IMAGE:-false}" != "true" ]]; then
    return 0
  fi

  if [[ "${OS:-}" != radxa-* ]]; then
    return 0
  fi

  echo "Refreshing Radxa APT keyring for OpenHD Lite image"
  if compgen -G "/etc/apt/sources.list.d/*.list" > /dev/null; then
    sed -i '/radxa-repo.github.io/s/^#//' /etc/apt/sources.list.d/*.list || true
  fi
  if [[ -f /etc/apt/sources.list ]]; then
    sed -i '/radxa-repo.github.io/s/^#//' /etc/apt/sources.list || true
  fi

  local keyring
  local version
  keyring="$(mktemp)"
  version="$(curl -Ls https://github.com/radxa-pkg/radxa-archive-keyring/releases/latest/download/VERSION || true)"
  if [[ -n "${version}" ]]; then
    curl -L --output "${keyring}" "https://github.com/radxa-pkg/radxa-archive-keyring/releases/latest/download/radxa-archive-keyring_${version}_all.deb" \
      && dpkg -i "${keyring}" || true
  fi
  rm -f "${keyring}"
}

# Remove old OpenHD repo if exists
  remove_unindexed_openhd_any_distribution_repos
  if [[ -f /etc/apt/sources.list.d/openhd-dev-release.list ]]; then
    echo "Removing old OpenHD APT sources…"
    rm /etc/apt/sources.list.d/openhd-dev-release.list
  fi
  if [[ -f /etc/apt/sources.list.d/openhd-release.list ]]; then
    echo "Removing old OpenHD APT sources…"
    rm /etc/apt/sources.list.d/openhd-release.list
  fi
  apt-get clean
  rm -rf /var/lib/apt/lists/*

# Add and verify the OpenHD development repository.
setup_openhd_repository dev-release

# The Bullseye Pi camera package is published to release, while OpenHD itself
# comes from dev-release. Keep both signed feeds available for APT selection.
if [[ "${OS:-}" == "raspbian" && "${RPI5:-false}" != "true" ]]; then
  setup_openhd_repository release
fi

# Determine OS (board)
if [[ -z "${OS:-}" ]]; then
  os_id="$(. /etc/os-release; echo "${ID}-${VERSION_CODENAME}")"
  export OS="${os_id}"
fi

if [[ "${OPENHD_PACKAGE:-openhd}" == "openhd" ]]; then
  case "${OS}" in
    debian-X20)
      OPENHD_PACKAGE="openhd-x20"
      ;;
  esac
fi

# Best-effort update
refresh_radxa_apt_for_lite
refresh_apt_indices
ensure_rtlsdr_runtime

print_linux_package_metadata

if [[ "${OPENHD_LITE_IMAGE:-false}" == "true" ]]; then
  echo "OpenHD Lite image detected, skipping full OpenHD/QOpenHD package set."
else
  # Remove conflicting packages
  $APT remove openhd openhd-arm64 openhd-armhf openhd-amd64 openhd-x20 openhd-sys-utils 'qopenhd*' || true

  # Install base packages
  $APT install "${OPENHD_PACKAGE}" open-hd-web-ui openhd-sys-utils ${OPENHD_MEDIA_RUNTIME_PACKAGES}
fi

# Install qopenhd or fallback
qopenhd_package="${QOPENHD_PACKAGE:-qopenhd}"

install_packages_from_list() {
  local label="$1"
  local package_string="${2:-}"
  local -a packages=()
  local -a resolved_packages=()
  local package
  local match

  if [[ -z "${package_string//[[:space:]]/}" ]]; then
    echo "No ${label} configured, skipping."
    return 0
  fi

  read -r -a packages <<< "${package_string}"
  for package in "${packages[@]}"; do
    if [[ "${package}" == *"*"* || "${package}" == *"?"* ]]; then
      mapfile -t matches < <(
        apt-cache pkgnames \
          | while read -r match; do
              [[ "${match}" == ${package} ]] && printf '%s\n' "${match}"
            done \
          | sort
      )
      if [[ "${#matches[@]}" -eq 0 ]]; then
        echo "No package matched optional ${label} pattern '${package}', skipping."
        continue
      fi
      for match in "${matches[@]}"; do
        resolved_packages+=("${match}")
      done
    else
      resolved_packages+=("${package}")
    fi
  done

  if [[ "${#resolved_packages[@]}" -eq 0 ]]; then
    echo "No ${label} packages resolved, skipping."
    return 0
  fi

  echo "Installing ${label}: ${resolved_packages[*]}"
  $APT install "${resolved_packages[@]}"
}

install_packages_with_disabled_dkms_prerm() {
  local label="$1"
  local package_string="${2:-}"
  local dkms_prerm="/etc/kernel/prerm.d/dkms"
  local disabled_dkms_prerm="${dkms_prerm}.openhd-disabled"
  local rc

  if [[ -z "${package_string//[[:space:]]/}" ]]; then
    echo "No ${label} configured, skipping."
    return 0
  fi

  if [[ -e "${dkms_prerm}" ]]; then
    echo "Temporarily disabling DKMS kernel pre-remove hook for kernel replacement"
    mv "${dkms_prerm}" "${disabled_dkms_prerm}"
  fi

  set +e
  install_packages_from_list "${label}" "${package_string}"
  rc=$?
  set -e

  if [[ -e "${disabled_dkms_prerm}" ]]; then
    mv "${disabled_dkms_prerm}" "${dkms_prerm}"
    echo "Restored DKMS kernel pre-remove hook"
  fi

  return "${rc}"
}

install_local_lite_debs() {
  local deb_root="${OPENHD_LITE_LOCAL_DEB_DIR:-/opt/additionalFiles/openhd-lite-debs}"
  local image_type="${IMAGE_TYPE:-}"
  local deb_dir="${deb_root}"
  local board_deb_dir="${deb_root}/${image_type}"
  local -a debs=()

  OPENHD_LITE_LOCAL_DEBS_INSTALLED=false

  if [[ -n "${image_type}" && -d "${board_deb_dir}" ]]; then
    deb_dir="${board_deb_dir}"
  fi

  if [[ ! -d "${deb_dir}" ]]; then
    echo "No local OpenHD Lite deb directory found at ${deb_dir}, skipping."
    return 0
  fi

  mapfile -t debs < <(find "${deb_dir}" -maxdepth 1 -type f -name '*.deb' | sort)
  if [[ "${#debs[@]}" -eq 0 ]]; then
    echo "No local OpenHD Lite debs found in ${deb_dir}, skipping."
    return 0
  fi

  echo "Installing local OpenHD Lite debs from ${deb_dir}"
  OPENHD_LITE_LOCAL_DEBS_INSTALLED=true
  dpkg -i "${debs[@]}" || apt -o Dpkg::Options::=--force-confnew -y -f install
  run_depmod_for_installed_kernels
}

install_lite_kernel_packages() {
  local kernel_packages="${KERNEL_PACKAGES:-}"

  install_local_lite_debs
  if [[ "${OPENHD_LITE_LOCAL_DEBS_INSTALLED:-false}" == "true" ]]; then
    echo "Local OpenHD Lite kernel debs installed; skipping repository kernel package install."
    return 0
  fi

  if [[ "${OS}" == "radxa-debian-cubie" ]]; then
    install_packages_with_disabled_dkms_prerm "custom kernel packages" "${kernel_packages}"
  else
    install_packages_from_list "custom kernel packages" "${kernel_packages}"
  fi
}

install_openhd_lite_packages() {
  local glide_package="${GLIDE_PACKAGE:-openhd-glide}"
  local core_packages="${OPENHD_LITE_PACKAGES:-${OPENHD_PACKAGE} openhd-sys-utils}"
  local runtime_packages="${OPENHD_RUNTIME_PACKAGES:-} ${OPENHD_MEDIA_RUNTIME_PACKAGES}"

  echo "Installing OpenHD Lite package set"
  apt purge -y 'qopenhd*' || true
  install_lite_kernel_packages
  install_packages_from_list "OpenHD Lite core packages" "${core_packages}"
  install_packages_from_list "OpenHD runtime packages" "${runtime_packages}"
  install_packages_from_list "OpenHD Glide package" "${glide_package}"
  if [[ -n "${GLIDE_MIN_VERSION:-}" ]]; then
    local installed_glide_version=""
    installed_glide_version="$(dpkg-query -W -f='${Version}' "${glide_package}" 2>/dev/null || true)"
    echo "Installed ${glide_package} version: ${installed_glide_version:-missing}; required minimum: ${GLIDE_MIN_VERSION}"
    apt-cache policy "${glide_package}" || true
    if [[ -z "${installed_glide_version}" ]] || ! dpkg --compare-versions "${installed_glide_version}" ge "${GLIDE_MIN_VERSION}"; then
      echo "OpenHD Glide validation failed: ${glide_package} ${installed_glide_version:-missing} is older than required ${GLIDE_MIN_VERSION}." >&2
      return 1
    fi
  fi
  run_depmod_for_installed_kernels
}

validate_openhd_runtime() {
  local openhd_binary=""
  openhd_binary="$(command -v openhd || true)"
  if [[ -z "${openhd_binary}" ]]; then
    echo "OpenHD runtime validation failed: openhd binary is missing." >&2
    return 1
  fi

  ldconfig
  local ldd_output=""
  ldd_output="$(ldd "${openhd_binary}")"
  echo "${ldd_output}"
  if grep -q "not found" <<<"${ldd_output}"; then
    echo "OpenHD runtime validation failed: unresolved shared libraries." >&2
    return 1
  fi

  rm -f /root/.cache/gstreamer-1.0/registry.* \
        /home/openhd/.cache/gstreamer-1.0/registry.* 2>/dev/null || true
  local elements=(h264parse rtph264pay perf)
  if [[ "${RPI5:-false}" == "true" ]]; then
    elements+=(libcamerasrc x264enc)
  elif [[ "${OS:-}" == "raspbian" ]]; then
    if systemd-detect-virt --chroot >/dev/null 2>&1; then
      # Loading this plugin initializes MMAL and opens /dev/vchiq.
      # A build chroot cannot do that, even with every library installed.
      local rpicamsrc_plugin=""
      local rpicamsrc_ldd=""
      rpicamsrc_plugin="$(find /usr/lib -path "*/gstreamer-1.0/libgstrpicamsrc.so" \
        -type f -print -quit 2>/dev/null)"
      if [[ -z "${rpicamsrc_plugin}" ]]; then
        echo "OpenHD runtime validation failed: rpicamsrc plugin file is missing." >&2
        return 1
      fi
      rpicamsrc_ldd="$(ldd "${rpicamsrc_plugin}")"
      echo "${rpicamsrc_ldd}"
      if grep -q "not found" <<<"${rpicamsrc_ldd}"; then
        echo "OpenHD runtime validation failed: rpicamsrc plugin has unresolved libraries." >&2
        return 1
      fi
      echo "Verified rpicamsrc plugin libraries in chroot; hardware load check requires a running Pi."
    else
      elements+=(rpicamsrc)
    fi
  fi
  if [[ "${OS:-}" == "radxa-debian-rock5a" ||
        "${OS:-}" == "radxa-debian-rock5b" ]]; then
    if ! systemd-detect-virt --chroot >/dev/null 2>&1; then
      elements+=(mpph264enc)
    else
      local rockchip_plugin=""
      rockchip_plugin="$(find /usr/lib -path "*/gstreamer-1.0/libgstrockchipmpp.so" \
        -type f -print -quit 2>/dev/null)"
      if [[ -z "${rockchip_plugin}" ]]; then
        echo "OpenHD runtime validation failed: Rockchip GStreamer plugin is missing." >&2
        return 1
      fi
      local rockchip_ldd=""
      rockchip_ldd="$(ldd "${rockchip_plugin}")"
      echo "${rockchip_ldd}"
      if grep -q "not found" <<<"${rockchip_ldd}"; then
        echo "OpenHD runtime validation failed: Rockchip GStreamer plugin has unresolved libraries." >&2
        return 1
      fi
      echo "Verified Rockchip GStreamer plugin runtime: ${rockchip_plugin}"
    fi
  fi
  local element=""
  for element in "${elements[@]}"; do
    if ! gst-inspect-1.0 "${element}" >/dev/null 2>&1; then
      echo "OpenHD runtime validation failed: GStreamer element ${element} is missing." >&2
      GST_DEBUG=2 gst-inspect-1.0 "${element}" || true
      return 1
    fi
    echo "Verified GStreamer element: ${element}"
  done
  # The scanner may blacklist hardware plugins while checking other elements
  # in the chroot. Do not ship that registry to the real Pi.
  rm -f /root/.cache/gstreamer-1.0/registry.* \
        /home/openhd/.cache/gstreamer-1.0/registry.* 2>/dev/null || true
}

ensure_openhd_user() {
  if ! id openhd >/dev/null 2>&1; then
    adduser --shell /bin/bash --disabled-password --gecos "" openhd
  fi

  echo "openhd:openhd" | chpasswd
  usermod -s /bin/bash openhd || true
  if getent group sudo >/dev/null 2>&1; then
    usermod -aG sudo openhd || true
  fi
  for group in video render input dialout plugdev netdev; do
    if getent group "${group}" >/dev/null 2>&1; then
      usermod -aG "${group}" openhd || true
    fi
  done
}

remove_radxa_desktop_stack() {
  echo "Removing desktop/display-manager packages for headless Radxa image"
  $APT purge \
    'kde*' 'plasma*' 'sddm*' 'lightdm*' task-kde-desktop task-xfce-desktop \
    konsole yakuake xfce4-terminal thunar-volman xfce4-clipman \
    xfce4-notifyd xfce4-power-manager xfce4-screenshooter \
    xdg-desktop-portal xdg-desktop-portal-gtk xdg-user-dirs xdg-user-dirs-gtk \
    gvfs gvfs-backends gvfs-fuse firefox-esr chromium || true
  $APT autoremove --purge || true
}

install_headless_openhd_login() {
  mkdir -p /etc/systemd/system/getty@tty1.service.d
  cat >/etc/systemd/system/getty@tty1.service.d/openhd-autologin.conf <<'EOF'
[Service]
ExecStart=
ExecStart=-/sbin/agetty --autologin openhd --noclear %I $TERM
EOF

  systemctl unmask getty@tty1.service >/dev/null 2>&1 || true
  systemctl enable getty@tty1.service >/dev/null 2>&1 || true
}

install_openhd_glide_autostart() {
  local service
  local glide_service_found=false

  cat >/usr/local/sbin/openhd-start-glide.sh <<'EOF'
#!/bin/sh
set -eu

for binary in /usr/bin/openhd-glide-rock5a /usr/local/bin/openhd-glide-rock5a /usr/bin/openhd-glide-rock5b /usr/local/bin/openhd-glide-rock5b /usr/bin/openhd-glide-radxa-zero3w /usr/local/bin/openhd-glide-radxa-zero3w /usr/bin/openhd-glide /usr/local/bin/openhd-glide /usr/bin/OpenHDGlide /usr/local/bin/OpenHDGlide /usr/bin/glide /usr/local/bin/glide /usr/bin/FPVue /usr/local/bin/FPVue /usr/bin/fpvue /usr/local/bin/fpvue; do
  if [ -x "${binary}" ]; then
    exec "${binary}"
  fi
done

echo "No OpenHD Glide executable or service found" >&2
exit 0
EOF
  chmod 0755 /usr/local/sbin/openhd-start-glide.sh

  cat >/etc/systemd/system/openhd-glide-autostart.service <<'EOF'
[Unit]
Description=OpenHD Glide autostart
Wants=openhd.service openhd-sys-utils.service network-online.target
After=openhd.service openhd-sys-utils.service network-online.target

[Service]
Type=simple
User=openhd
Group=openhd
Environment=HOME=/home/openhd
WorkingDirectory=/home/openhd
ExecStart=/usr/local/sbin/openhd-start-glide.sh
Restart=on-failure
RestartSec=2

[Install]
WantedBy=multi-user.target
EOF

  for service in openhd-glide.service openhd-glide-radxa-zero3w.service glide.service fpvue.service; do
    if systemctl list-unit-files --no-legend "${service}" 2>/dev/null | grep -q "^${service}[[:space:]]"; then
      systemctl enable "${service}" || true
      glide_service_found=true
    fi
  done

  if [[ "${glide_service_found}" != "true" ]]; then
    systemctl enable openhd-glide-autostart.service || true
  else
    systemctl disable openhd-glide-autostart.service >/dev/null 2>&1 || true
  fi

  systemctl daemon-reload || true
}

finalize_openhd_glide_service() {
  local glide_service_run="/usr/lib/openhd-glide/openhd-glide-service-run"
  local legacy_glide_service_run="/usr/local/lib/openhd-glide/openhd-glide-service-run"
  local glide_override="/etc/systemd/system/openhd-glide.service"

  if [[ ! -x "${glide_service_run}" ]]; then
    return 0
  fi

  mkdir -p "$(dirname "${legacy_glide_service_run}")"
  ln -sfn "${glide_service_run}" "${legacy_glide_service_run}"

  cat >"${glide_override}" <<EOF
[Unit]
Description=OpenHD Glide KMS rendering stack
Documentation=https://github.com/OpenHD
DefaultDependencies=no
# Glide must show the UI while the rest of OpenHD is still booting.
# Do not wait for network-online/openhd/udev-settle; those can take
# minutes on RK3566 and are not needed for the KMS connecting screen.
After=systemd-udev-trigger.service
Wants=systemd-udev-trigger.service
Before=basic.target multi-user.target
StartLimitIntervalSec=30
StartLimitBurst=5

[Service]
Type=simple
ExecStart=${glide_service_run}
Restart=on-failure
RestartSec=1
KillMode=control-group
RuntimeDirectory=openhd-glide
RuntimeDirectoryMode=0755
TimeoutStopSec=10

[Install]
WantedBy=multi-user.target
EOF

  systemctl daemon-reload || true
  systemctl enable openhd-glide.service || true
}

configure_headless_runtime() {
  echo "Configuring headless OpenHD runtime"

  systemctl set-default multi-user.target || true
  systemctl disable display-manager.service sddm.service lightdm.service gdm.service gdm3.service >/dev/null 2>&1 || true
  systemctl mask display-manager.service sddm.service lightdm.service gdm.service gdm3.service >/dev/null 2>&1 || true

  install_headless_openhd_login
  install_openhd_glide_autostart
}

install_radxa_ssh_boot_fix() {
  cat >/usr/local/sbin/openhd-radxa-ssh-boot.sh <<'EOF'
#!/bin/sh
set -eu

if ! id openhd >/dev/null 2>&1; then
  adduser --shell /bin/bash --disabled-password --gecos "" openhd
fi

echo "openhd:openhd" | chpasswd
usermod -s /bin/bash openhd || true
if getent group sudo >/dev/null 2>&1; then
  usermod -aG sudo openhd || true
fi
for group in video render input dialout plugdev netdev; do
  if getent group "${group}" >/dev/null 2>&1; then
    usermod -aG "${group}" openhd || true
  fi
done

mkdir -p /etc/ssh/sshd_config.d
cat >/etc/ssh/sshd_config.d/99-openhd-enable-password-login.conf <<'SSHEOF'
PasswordAuthentication yes
KbdInteractiveAuthentication yes
UsePAM yes
SSHEOF

systemctl unmask ssh.service ssh.socket sshd.service sshd.socket >/dev/null 2>&1 || true
systemctl enable ssh.service >/dev/null 2>&1 || true
systemctl restart ssh.service >/dev/null 2>&1 || systemctl start ssh.service >/dev/null 2>&1 || true
systemctl set-default multi-user.target >/dev/null 2>&1 || true
systemctl disable display-manager.service sddm.service lightdm.service gdm.service gdm3.service >/dev/null 2>&1 || true
systemctl mask display-manager.service sddm.service lightdm.service gdm.service gdm3.service >/dev/null 2>&1 || true
EOF

  chmod 0755 /usr/local/sbin/openhd-radxa-ssh-boot.sh

  cat >/etc/systemd/system/openhd-radxa-ssh-boot.service <<'EOF'
[Unit]
Description=Keep SSH enabled for OpenHD on Radxa images
After=local-fs.target network.target rsetup-config-first-boot.service

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/openhd-radxa-ssh-boot.sh
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF

  systemctl enable openhd-radxa-ssh-boot.service || true
  /usr/local/sbin/openhd-radxa-ssh-boot.sh || true

  if [[ -d /conf ]]; then
    mkdir -p /conf/openhd
    touch /conf/config.txt
    cat >/conf/before.txt <<'EOF'
remove_packages rsetup-config-first-boot
EOF
  fi
}

install_cubie_kernel_image_without_dkms_prerm() {
  local package_string="${1:-linux-image-5.15.147-21-a733}"
  local dkms_prerm="/etc/kernel/prerm.d/dkms"
  local disabled_dkms_prerm="${dkms_prerm}.openhd-disabled"
  local -a packages=()
  local rc

  if [[ -e "${dkms_prerm}" ]]; then
    echo "Temporarily disabling DKMS kernel pre-remove hook for Cubie kernel replacement"
    mv "${dkms_prerm}" "${disabled_dkms_prerm}"
  fi

  set +e
  read -r -a packages <<< "${package_string}"
  apt -o Dpkg::Options::=--force-confnew -y install "${packages[@]}"
  rc=$?
  set -e

  if [[ -e "${disabled_dkms_prerm}" ]]; then
    mv "${disabled_dkms_prerm}" "${dkms_prerm}"
    echo "Restored DKMS kernel pre-remove hook"
  fi

  return "${rc}"
}

if [[ "${OS}" == "raspbian" ]]; then
  if [[ "${RPI5:-false}" == "true" ]]; then
    echo "Keeping the Raspberry Pi 5 Bookworm kernel and PiSP libcamera stack"
    $APT install gstreamer1.0-libcamera gstreamer1.0-libav
    mkdir -p /boot/openhd
    touch /boot/openhd/rpi.txt /boot/openhd/rpi5.txt
  else
    $APT remove openhd-linux-pi
    echo "Installing custom Kernel package"
    $APT install openhd-linux-pi
    $APT install openhd-linux-pi-headers
    # Fix Arducam Pivariety driver + imx662
    curl -s --compressed "https://arducam.github.io/arducam_ppa/KEY.gpg" | sudo apt-key add -
    sudo curl -s --compressed -o /etc/apt/sources.list.d/arducam_list_files.list "https://arducam.github.io/arducam_ppa/arducam_list_files.list"
    sudo apt update
    apt-cache madison arducam-pivariety-sdk-dev
    sudo apt install -y \
      -o Dpkg::Options::=--force-overwrite \
      arducam-pivariety-sdk-dev=1.0.5
    # Select the newest indexed version and refresh republished packages even
    # when the base image already contains the same libcamera-openhd version.
    apt-cache policy libcamera-openhd
    $APT install --reinstall \
      -o Dpkg::Options::=--force-overwrite \
      libcamera-openhd
    dpkg-query -W -f='${Package} ${Version}\n' libcamera-openhd
    # The plugin package does not declare its MMAL runtime dependency.
    $APT install libraspberrypi0 gst-openhd-plugins
    wget https://raw.githubusercontent.com/OpenHD/libcamera/refs/heads/openhd/src/ipa/rpi/vc4/data/imx662.json
    mv imx662.json /usr/share/libcamera/ipa/rpi/vc4/imx662.json
  fi
fi

if [[ "${OS}" == "radxa-debian-rock5a" ]] ||
   [[ "${OS}" == "radxa-debian-rock5b" ]]; then
  echo "Ensuring NetworkManager manages Rock 5 Ethernet"
  $APT install network-manager
  systemctl unmask NetworkManager.service >/dev/null 2>&1 || true
  systemctl enable NetworkManager.service || true
fi

if [[ "${OS}" == "radxa-debian-cubie" ]]; then
  echo "Removing KDE desktop packages for Radxa Cubie shell image"
  remove_radxa_desktop_stack
  $APT install openssh-server sudo v4l-utils
  if [[ "${OPENHD_LITE_IMAGE:-false}" == "true" ]]; then
    install_openhd_lite_packages
  else
    $APT install linux-libc-dev
    $APT install linux-headers-5.15.147-21-a733
    install_cubie_kernel_image_without_dkms_prerm
  fi
  ensure_openhd_user
  install_radxa_ssh_boot_fix
  configure_headless_runtime
elif [[ "${OS}" == "radxa-debian-rock3a" ]]; then
  $APT install openssh-server sudo v4l-utils
  ensure_openhd_user
  install_radxa_ssh_boot_fix
elif [[ "${OPENHD_LITE_IMAGE:-false}" == "true" ]]; then
  if [[ "${OS:-}" == radxa-* ]]; then
    remove_radxa_desktop_stack
    $APT install openssh-server sudo v4l-utils
  fi
  install_openhd_lite_packages
  ensure_openhd_user
  if [[ "${OS:-}" == radxa-* ]]; then
    install_radxa_ssh_boot_fix
    configure_headless_runtime
  fi
elif [[ "${RPI5:-false}" == "true" ]]; then
  echo "Skipping QOpenHD on the Raspberry Pi 5 image"
  ensure_openhd_user
else
  ensure_openhd_user
fi

if [[ "$OS" == radxa-debian-rock3a && "${DISTRO:-}" == bullseye && "${OPENHD_LITE_IMAGE:-false}" != true ]]; then
  bash /opt/additionalFiles/setup-rock3a-b25.sh
fi
bash /opt/additionalFiles/install-current-components.sh

bash /opt/additionalFiles/prepare-devourer-image.sh

if [[ "${OS}" == "raspbian" ]]; then
  # Update-mode images can come from a cached base and skip 03-Preconfiguration.
  bash /opt/additionalFiles/retire-rpi-firstboot.sh
fi

OS="${OS}" RPI5="${RPI5:-false}" bash /opt/additionalFiles/configure-rpi-splash.sh

if [[ "${OS}" != "radxa-debian-rock3a" ]]; then
  # Enable service
  systemctl enable openhd || true

  systemctl restart openhd || true
  systemctl enable openhd-sys-utils || true
fi

finalize_openhd_glide_service

# Cached images skip 03-Preconfiguration; refresh the offline contract here too.
if [[ -f /usr/share/openhd/settings/imagewriter-settings.json ]]; then
  install -D -m 0644 /usr/share/openhd/settings/imagewriter-settings.json /boot/openhd/settings-manifest.json
  if [[ -d /conf ]]; then
    install -D -m 0644 /usr/share/openhd/settings/imagewriter-settings.json /conf/openhd/settings-manifest.json
  fi
  echo "Installed shared ImageWriter settings manifest"
fi

validate_openhd_runtime

echo "Done. Detected board: ${OS}"

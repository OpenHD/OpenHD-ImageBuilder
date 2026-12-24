log (){
    date +"[%T] $*" | tee -a "${LOG_FILE}"
}
export -f log

mount_image () {
    IMG_FILE="${STAGE_WORK_DIR}/IMAGE.img"

    log "Mounting image file: ${IMG_FILE}"
    PARTED_OUT=$(parted -s "${IMG_FILE}" unit b print)

    if [[ "${HAVE_BOOT_PART}" == "true" ]]; then
        log "Mounting boot partition: ${BOOT_PART}"
        echo "Mounting boot partition: ${BOOT_PART}"

        BOOT_OFFSET=$(echo "$PARTED_OUT" | grep -e "^ ${BOOT_PART}" | xargs echo -n | cut -d" " -f 2 | tr -d B)
        BOOT_LENGTH=$(echo "$PARTED_OUT" | grep -e "^ ${BOOT_PART}" | xargs echo -n | cut -d" " -f 4 | tr -d B)
        BOOT_DEV=$(losetup --show -f -o "${BOOT_OFFSET}" --sizelimit "${BOOT_LENGTH}" "${IMG_FILE}")
        log "/boot: offset $BOOT_OFFSET, length $BOOT_LENGTH"
        echo "/boot: offset $BOOT_OFFSET, length $BOOT_LENGTH"
    fi

    if [[ "${HAVE_CONF_PART}" == "true" ]]; then
        log "Mounting conf partition: ${CONF_PART}"
        echo "Mounting conf partition: ${CONF_PART}"

        CONF_OFFSET=$(echo "$PARTED_OUT" | grep -e "^ ${CONF_PART}" | xargs echo -n | cut -d" " -f 2 | tr -d B)
        CONF_LENGTH=$(echo "$PARTED_OUT" | grep -e "^ ${CONF_PART}" | xargs echo -n | cut -d" " -f 4 | tr -d B)
        CONF_DEV=$(losetup --show -f -o "${CONF_OFFSET}" --sizelimit "${CONF_LENGTH}" "${IMG_FILE}")
        log "/conf: offset $CONF_OFFSET, length $CONF_LENGTH"
        echo "/conf: offset $CONF_OFFSET, length $CONF_LENGTH"
    fi

    log "Mounting root partition: ${ROOT_PART}"
    echo "Mounting root partition: ${ROOT_PART}"

    ROOT_OFFSET=$(echo "$PARTED_OUT" | grep -e "^ ${ROOT_PART}" | xargs echo -n | cut -d" " -f 2 | tr -d B)
    ROOT_LENGTH=$(echo "$PARTED_OUT" | grep -e "^ ${ROOT_PART}" | xargs echo -n | cut -d" " -f 4 | tr -d B)
    ROOT_DEV=$(losetup --show -f -o "${ROOT_OFFSET}" --sizelimit "${ROOT_LENGTH}" "${IMG_FILE}")


    log "/:     offset $ROOT_OFFSET, length $ROOT_LENGTH"
    echo "/:     offset $ROOT_OFFSET, length $ROOT_LENGTH"

    # Make sure the mount point is there
    MNT_DIR="${STAGE_WORK_DIR}/mnt"
    mkdir -p "${MNT_DIR}"

    # mount the ROOTFS partition
    mountpoint -q "${MNT_DIR}" || mount "$IMG_FILE" -o loop,offset=${ROOT_OFFSET},rw,sizelimit=${ROOT_LENGTH} "${MNT_DIR}"

    # give it some time
    sleep 5

    log "Resizing root to fill partition"
    echo "Resizing root to fill partition"

    # Resize to full size
    LOOP_DEV="$(findmnt -nr -o source $MNT_DIR)"
    log "loop_dev: ${LOOP_DEV}"
    resize2fs -f "$LOOP_DEV"

    # disable dir_index due to a weird bug when running qemu in a 32-bit chroot on 64-bit x86 hardware, readdir() fails in strange ways
    if [[ "${BIT}" == "32" ]]; then
        echo "Disabling dir_index on ${LOOP_DEV}"
        tune2fs -O ^dir_index ${LOOP_DEV} || true
    fi

    if [[ "${HAVE_BOOT_PART}" == "true" ]]; then
        echo "mount the BOOT partition"
        mkdir -p ${MNT_DIR}/boot
        mountpoint -q "${MNT_DIR}/boot" || mount "$IMG_FILE" -o loop,offset=${BOOT_OFFSET},rw,sizelimit=${BOOT_LENGTH} "${MNT_DIR}/boot"
    fi

    if [[ "${HAVE_CONF_PART}" == "true" ]]; then
        echo "mount the conf partition"
        
        if [ -d "$MNT_DIR/conf" ]; then
            echo "conf DIR exists already..."
        else
            mkdir $MNT_DIR/conf
            echo "Created conf DIR..."
        fi
        
        mountpoint -q "${MNT_DIR}/conf" || mount "$IMG_FILE" -o loop,offset=${CONF_OFFSET},rw,sizelimit=${CONF_LENGTH} "${MNT_DIR}/conf"
    fi

    log "Finished mounting"
    echo "Finished mounting"
}
export -f mount_image

unmount_image(){
    sync
    sleep 1
    
    MNT_DIR="${STAGE_WORK_DIR}/mnt"
    #LOOP_DEV="$(findmnt -nr -o source $MNT_DIR)"
    
    if mount | grep -q "$MNT_DIR/boot"; then
        umount -l "$MNT_DIR/boot" || true
    else
        echo "no boot partition needed"
    fi

    if mount | grep -q "$MNT_DIR/boot/openhd"; then
        umount -l "$MNT_DIR/boot/openhd"
    fi

    if mount | grep -q "$MNT_DIR/conf"; then
        umount -l "$MNT_DIR/conf" || true
    fi

    if mount | grep -q "$MNT_DIR"; then
        umount -l "$MNT_DIR/"
    fi

    #log "Re-enabling dir_index on ${LOOP_DEV}"
    #tune2fs -O dir_index ${LOOP_DEV} || true
    #e2fsck -D ${LOOP_DEV} || true
}
export -f unmount_image

on_chroot() {
    MNT_DIR="${STAGE_WORK_DIR}/mnt"

    echo "Binding host partitions on ${MNT_DIR}"

    if ! mount | grep -q "${MNT_DIR}/proc)"; then
        mount -t proc proc "${MNT_DIR}/proc"
    fi

    if ! mount | grep -q "${MNT_DIR}/dev)"; then
        mount --bind /dev "${MNT_DIR}/dev"
    fi
    
    if ! mount | grep -q "${MNT_DIR}/dev/pts)"; then
        mount --bind /dev/pts "${MNT_DIR}/dev/pts"
    fi

    if ! mount | grep -q "${MNT_DIR}/sys)"; then
        mount --bind /sys "${MNT_DIR}/sys"
    fi

    if ! mount | grep -q "${MNT_DIR}/etc/resolv.conf)"; then
        rm -Rf "${MNT_DIR}/etc/resolv.conf"
        echo "nameserver 1.1.1.1" > "${MNT_DIR}/etc/resolv.conf"
        mount --bind /etc/resolv.conf "${MNT_DIR}/etc/resolv.conf"
    fi

    if [ ! -e ${MNT_DIR}/opt/additionalFiles ]; then
    df -h
    cp -r "${STAGE_DIR}/../../additionalFiles" "${MNT_DIR}/opt"
    fi
    if [[ "${OPENHD_ZERO3W_IMX708:-false}" == true ||
          "${OS:-}" == radxa-debian-rock-cm3 || -n "${OPENHD_OCHIN_CARRIER:-}" ]]; then
        install -m 0644 "${BASE_DIR}/additionalFiles/"{configure-zero3w-imx708.sh,zero3w-imx708-5.10.patch,zero3w-dw9817-5.10.patch,zero3w-imx708-media.sh,zero3w-imx519-5.10.patch,zero3w-imx519-iq.py,zero3w-imx519-media.sh,zero3w-imx290-5.10.patch,zero3w-imx290-media.sh} \
            "${MNT_DIR}/opt/additionalFiles/"
        install -m 0644 "${BASE_DIR}/additionalFiles/"{zero3w-pivariety-5.10.patch,zero3w-pivariety-iq.py,rk356x-camera-6.1.patch,zero3w-fixed-fps-iq.py,zero3w-imx415-media.sh} \
            "${MNT_DIR}/opt/additionalFiles/"
    fi
    # Refresh the image policy even when updating an existing base image that
    # still carries an older /opt/additionalFiles directory.
    install -m 0644 "${BASE_DIR}/additionalFiles/prepare-devourer-image.sh" \
        "${MNT_DIR}/opt/additionalFiles/prepare-devourer-image.sh"
    install -m 0644 "${BASE_DIR}/additionalFiles/prepare-veye-image.sh" \
        "${MNT_DIR}/opt/additionalFiles/prepare-veye-image.sh"
    install -m 0644 "${BASE_DIR}/additionalFiles/configure-rpi-splash.sh" \
        "${MNT_DIR}/opt/additionalFiles/configure-rpi-splash.sh"
    install -m 0644 "${BASE_DIR}/additionalFiles/retire-rpi-firstboot.sh" \
        "${MNT_DIR}/opt/additionalFiles/retire-rpi-firstboot.sh"
    install -m 0644 "${BASE_DIR}/additionalFiles/openhd-boot-console.sh" \
        "${MNT_DIR}/opt/additionalFiles/openhd-boot-console.sh"
    install -m 0644 "${BASE_DIR}/additionalFiles/install-current-components.sh" \
        "${MNT_DIR}/opt/additionalFiles/install-current-components.sh"
    if [[ "${OPENHD_ZERO3W_IMX708:-false}" == true ]]; then
        install -m 0644 "${BASE_DIR}/additionalFiles/"{configure-zero3w-uart.sh,zero3w-u-boot-update.sh} \
            "${MNT_DIR}/opt/additionalFiles/"
    fi
    install -m 0644 "${BASE_DIR}/additionalFiles/"{install-rock3-hdmi-csi.sh,rock3-tc358743.dts,rock3-rk628.dts} \
        "${MNT_DIR}/opt/additionalFiles/"
    install -m 0644 "${BASE_DIR}/additionalFiles/"{install-rk356x-imx477.sh,rk356x-radxa-overlay.sh,rk356x-radxa-media.sh,rk356x-radxa-5.10.patch,rk356x-imx477-media.sh,rk356x-imx477-5.10.patch,rk356x-imx477-6.1.patch,zero3w-fixed-fps-iq.py} \
        "${MNT_DIR}/opt/additionalFiles/"
    install -m 0644 "${BASE_DIR}/additionalFiles/"{install-ochin-cameras.sh,ochin-camera.dts,ochin-camera-media.sh} \
        "${MNT_DIR}/opt/additionalFiles/"
    install -m 0644 "${BASE_DIR}/additionalFiles/"{configure-rockchip-native.sh,rockchip-mali-runtime.py,rockchip-silent-boot.py} \
        "${MNT_DIR}/opt/additionalFiles/"
    install -m 0644 "${BASE_DIR}/additionalFiles/install-rockchip-iq-files.sh" \
        "${MNT_DIR}/opt/additionalFiles/install-rockchip-iq-files.sh"
    install -m 0644 "${BASE_DIR}/last.release" "${MNT_DIR}/opt/additionalFiles/image-release"
    # Pinned package list of a release stage (scripts/component_pins.py); without
    # it the newest packages of the channel are installed.
    if [[ -f "${BASE_DIR}/additionalFiles/component-pins.txt" ]]; then
        install -m 0644 "${BASE_DIR}/additionalFiles/component-pins.txt" \
            "${MNT_DIR}/opt/additionalFiles/component-pins.txt"
    else
        rm -f "${MNT_DIR}/opt/additionalFiles/component-pins.txt"
    fi
    # Retire source pins carried over from older base images. Package selection
    # uses the newest indexed version in the selected OpenHD channel.
    rm -f "${MNT_DIR}/opt/additionalFiles/release-components.json" \
        "${MNT_DIR}/opt/additionalFiles/component-commits"
    if [[ -e "${BASE_DIR}/additionalFiles/dev-build" ]]; then
        touch "${MNT_DIR}/opt/additionalFiles/dev-build"
    else
        rm -f "${MNT_DIR}/opt/additionalFiles/dev-build"
    fi
    mkdir -p "${MNT_DIR}/opt/additionalFiles/openhd-splash"
    cp -r "${BASE_DIR}/additionalFiles/openhd-splash/." \
        "${MNT_DIR}/opt/additionalFiles/openhd-splash/"
    #sudo chroot --userspec=1000:1000 "$MNT_DIR" /bin/bash "/home/pi/install.sh"
    capsh --drop=cap_setfcap "--chroot=${MNT_DIR}/" -- "$@"

    umount -l "${MNT_DIR}/etc/resolv.conf"
    umount -l "${MNT_DIR}/sys"
    umount -l "${MNT_DIR}/dev/pts"
    umount -l "${MNT_DIR}/dev"
    umount -l "${MNT_DIR}/proc"
}
export -f on_chroot


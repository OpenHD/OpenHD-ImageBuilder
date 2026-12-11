# Do this to the WORK folder of this stage
# Make version number visible, rename fat partition
pushd ${STAGE_WORK_DIR}

mv ${STAGE_WORK_DIR}/mnt/openhd_version.txt ${WORK_DIR}/openhd_version.txt
# Exact OpenHD package list of the finished image, for the run manifest; checked against the pins
pins=""
[ -f "${BASE_DIR}/additionalFiles/component-pins.txt" ] && pins="${BASE_DIR}/additionalFiles/component-pins.txt"
bash "${SCRIPT_DIR}/export_image_packages.sh" "${STAGE_WORK_DIR}/mnt" "${WORK_DIR}/image-packages.txt" ${pins:+"$pins"} || exit 1


MNT_DIR="${STAGE_WORK_DIR}/mnt"

if [[ "${HAVE_CONF_PART}" == "false" ]] && [[ "${HAVE_BOOT_PART}" == "true" ]]; then
# Rename the DOS partition
    BOOT_MNT_DIR="${STAGE_WORK_DIR}/mnt/boot"
    BOOT_LOOP_DEV="$(findmnt -nr -o source $BOOT_MNT_DIR)"

    fatlabel "$BOOT_LOOP_DEV" "OPENHD"
fi


#return
popd

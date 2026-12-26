#!/usr/bin/env bash

# ============================================================
# NTFS DIRTY VOLUME RECOVERY HELPER
# ============================================================
# Target UUID: 381F02D24F6B51F7
# Filesystem: NTFS
# Mount point: /mnt/data
#
# Features:
# 1. Show volume status
# 2. Run NTFS diagnostics
# 3. Mount read-only for backup
# 4. Attempt limited NTFS repair
# 5. Attempt normal read-write mount
# 6. Safely unmount volume
#
# SAFETY:
# - Identifies the partition using its UUID.
# - Never formats or repartitions.
# - Never force-mounts the filesystem.
# - Requires confirmation before repair.
# ============================================================

set -uo pipefail

readonly TARGET_UUID="381F02D24F6B51F7"
readonly MOUNT_POINT="/mnt/data"

# ------------------------------------------------------------
# Utility functions
# ------------------------------------------------------------

pause() {
    echo
    read -r -p "Press Enter to continue..."
}

get_device() {
    lsblk -rpn -o NAME,FSTYPE,UUID |
        awk -v uuid="$TARGET_UUID" \
        '$2 == "ntfs" && $3 == uuid { print $1; exit }'
}

ensure_target() {
    local device

    device="$(get_device || true)"

    if [[ -z "$device" ]]; then
        echo "ERROR: Target NTFS partition not found." >&2
        echo "Expected UUID: $TARGET_UUID" >&2
        return 1
    fi

    printf '%s\n' "$device"
}

is_mounted() {
    local device="$1"

    findmnt -rn -S "$device" >/dev/null 2>&1
}

check_mount_point() {
    if findmnt -rn -M "$MOUNT_POINT" >/dev/null 2>&1; then
        echo "ERROR: $MOUNT_POINT is already being used as a mount point."
        findmnt "$MOUNT_POINT"
        return 1
    fi

    return 0
}

# ------------------------------------------------------------
# 1. Show volume status
# ------------------------------------------------------------

show_status() {
    local device

    device="$(ensure_target)" || return 1

    echo
    echo "========== TARGET VOLUME STATUS =========="

    echo "Device: $device"
    echo "UUID:   $TARGET_UUID"

    echo
    lsblk -f "$device"

    echo
    echo "========== MOUNT STATUS =========="

    if is_mounted "$device"; then
        findmnt -rn -S "$device" \
            -o SOURCE,TARGET,FSTYPE,OPTIONS
    else
        echo "Volume is currently not mounted."
    fi
}

# ------------------------------------------------------------
# 2. NTFS diagnostics
# ------------------------------------------------------------

diagnostics() {
    local device

    device="$(ensure_target)" || return 1

    if is_mounted "$device"; then
        echo "Volume is currently mounted."
        echo "Diagnostics are safer when the volume is unmounted."
        return 1
    fi

    echo
    echo "========== NTFS DIAGNOSTICS =========="

    echo
    echo "Running check-only diagnostics..."
    sudo ntfsfix -n "$device" || {
        echo "ntfsfix diagnostics reported an error."
    }

    echo
    echo "========== RECENT KERNEL MESSAGES =========="

    sudo dmesg --color=never |
        grep -iE 'ntfs|sda3' |
        tail -n 35 || true
}

# ------------------------------------------------------------
# 3. Read-only mount
# ------------------------------------------------------------

mount_read_only() {
    local device

    device="$(ensure_target)" || return 1

    if is_mounted "$device"; then
        echo "Volume is already mounted:"
        findmnt -rn -S "$device"
        return 0
    fi

    check_mount_point || return 1

    sudo mkdir -p "$MOUNT_POINT" || return 1

    echo
    echo "Mounting volume read-only..."

    if sudo mount -t ntfs3 -o ro "$device" "$MOUNT_POINT"; then
        echo
        echo "Read-only mount successful."
        findmnt "$MOUNT_POINT"
        echo
        echo "You can now access and back up your files."
    else
        echo
        echo "Read-only mount failed."
        return 1
    fi
}

# ------------------------------------------------------------
# 4. Limited NTFS repair
# ------------------------------------------------------------

repair_volume() {
    local device answer

    device="$(ensure_target)" || return 1

    if is_mounted "$device"; then

        echo
        echo "Volume is currently mounted:"
        findmnt -rn -S "$device"

        read -r -p "Unmount before repair? [y/N]: " answer

        if [[ "$answer" =~ ^[Yy]$ ]]; then
            sudo umount "$device" || {
                echo "Unable to unmount volume."
                echo "Close applications accessing the drive and retry."
                return 1
            }
        else
            echo "Repair cancelled."
            return 0
        fi
    fi

    echo
    echo "=========================================="
    echo "             REPAIR WARNING"
    echo "=========================================="
    echo
    echo "This operation modifies NTFS metadata."
    echo
    echo "Before proceeding:"
    echo "1. Back up important files if accessible."
    echo "2. Understand that ntfsfix is not chkdsk."
    echo "3. Do not disconnect the drive during repair."
    echo

    read -r -p "Type YES to run ntfsfix -d: " answer

    if [[ "$answer" != "YES" ]]; then
        echo "Repair cancelled."
        return 0
    fi

    echo
    echo "Running NTFS repair..."

    if sudo ntfsfix -d "$device"; then
        echo
        echo "ntfsfix completed successfully."
        echo "This does not guarantee complete filesystem integrity."
    else
        echo
        echo "NTFS repair reported an error."
        return 1
    fi
}

# ------------------------------------------------------------
# 5. Normal read-write mount
# ------------------------------------------------------------

mount_read_write() {
    local device answer
    local test_file

    device="$(ensure_target)" || return 1

    if is_mounted "$device"; then
        echo "Volume is already mounted:"
        findmnt -rn -S "$device"
        return 0
    fi

    check_mount_point || return 1

    sudo mkdir -p "$MOUNT_POINT" || return 1

    echo
    echo "Attempting normal read-write mount..."
    echo "No force option will be used."

    if sudo mount -t ntfs3 "$device" "$MOUNT_POINT"; then

        echo
        echo "Read-write mount successful."
        findmnt "$MOUNT_POINT"

        echo
        read -r -p "Perform temporary write test? [y/N]: " answer

        if [[ "$answer" =~ ^[Yy]$ ]]; then

            test_file="$MOUNT_POINT/.ntfs-write-test-$$"

            if sudo touch "$test_file"; then

                if sudo rm -f "$test_file"; then
                    echo "Write test successful."
                else
                    echo "WARNING: Could not remove test file:"
                    echo "$test_file"
                    return 1
                fi

            else
                echo "Write test failed."
                return 1
            fi
        fi

        echo
        echo "Volume is ready for use."

    else
        echo
        echo "Normal mount failed."
        echo "Use diagnostics to investigate the problem."
        echo "Consider read-only mounting for data backup."
        return 1
    fi
}

# ------------------------------------------------------------
# 6. Unmount volume
# ------------------------------------------------------------

unmount_volume() {
    local device answer

    device="$(ensure_target)" || return 1

    if ! is_mounted "$device"; then
        echo "Volume is not mounted."
        return 0
    fi

    echo
    echo "Current mount:"
    findmnt -rn -S "$device" \
        -o SOURCE,TARGET,FSTYPE,OPTIONS

    echo
    read -r -p "Unmount this volume? [y/N]: " answer

    if [[ "$answer" =~ ^[Yy]$ ]]; then

        if sudo umount "$device"; then
            echo
            echo "Volume successfully unmounted."
            echo "You can now safely disconnect the drive."
        else
            echo "Unmount failed."
            echo "Close applications using the drive and retry."
            return 1
        fi

    else
        echo "Unmount cancelled."
    fi
}

# ------------------------------------------------------------
# Dependency verification
# ------------------------------------------------------------

check_dependencies() {
    local cmd

    for cmd in lsblk findmnt mount umount ntfsfix \
               awk grep tail dmesg sudo; do

        if ! command -v "$cmd" >/dev/null 2>&1; then
            echo "Missing dependency: $cmd"
            echo
            echo "Install the required NTFS utilities using:"
            echo "sudo apt install ntfs-3g"
            return 1
        fi
    done

    return 0
}

# ------------------------------------------------------------
# Main interactive menu
# ------------------------------------------------------------

main() {

    if [[ $EUID -eq 0 ]]; then
        echo "Please run this script as your normal user."
        echo "Do not start it using sudo."
        exit 1
    fi

    if ! check_dependencies; then
        exit 1
    fi

    while true; do

        echo
        echo "=============================================="
        echo "          NTFS DIRTY VOLUME RECOVERY"
        echo "=============================================="
        echo
        echo "Target UUID : $TARGET_UUID"
        echo "Mount point : $MOUNT_POINT"
        echo
        echo "----------------------------------------------"
        echo " 1. Show volume status"
        echo " 2. Run NTFS diagnostics"
        echo " 3. Mount read-only (backup files)"
        echo " 4. Attempt limited NTFS repair"
        echo " 5. Normal read-write mount"
        echo " 6. Unmount volume"
        echo " 0. Exit"
        echo "----------------------------------------------"
        echo

        read -r -p "Select an option: " choice

        echo

        case "$choice" in

            1)
                show_status || true
                pause
                ;;

            2)
                diagnostics || true
                pause
                ;;

            3)
                mount_read_only || true
                pause
                ;;

            4)
                repair_volume || true
                pause
                ;;

            5)
                mount_read_write || true
                pause
                ;;

            6)
                unmount_volume || true
                pause
                ;;

            0)
                echo "Exiting NTFS recovery utility."
                exit 0
                ;;

            *)
                echo "Invalid option. Please try again."
                pause
                ;;

        esac
    done
}

main "$@"


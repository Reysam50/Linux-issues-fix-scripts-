# NTFS Dirty Volume — Failed to Replay Log File

## Issue

Linux may fail to mount an NTFS partition, or may mount it only read-only, with messages such as:

```text
ntfs3: It is recommended to use chkdsk.
ntfs3: failed to replay log file. Can't mount rw!
ntfs3: volume is dirty and "force" flag is not set!
```

This indicates that the NTFS volume is marked dirty or that Linux could not replay its NTFS transaction log (`$LogFile`) during mounting. It can happen after an interrupted shutdown, unsafe removal, power loss, or an NTFS filesystem that was not cleanly closed.

## What happened in this case

The affected external-drive partition was:

| Property | Value |
|---|---|
| Filesystem | NTFS |
| Label | `DATA` |
| UUID | `381F02D24F6B51F7` |
| Partition at the time | `/dev/sda3` |
| Linux mount point used | `/mnt/data` |

**Important:** `/dev/sda3` is only the device name observed at the time. Linux device names can change between boots or when other disks are connected. The recovery script identifies the partition by its filesystem UUID instead.

## Recovery performed

1. Inspected the partition with `lsblk -f` and kernel messages (`dmesg`).
2. Ran a non-modifying diagnostic:

   ```bash
   sudo ntfsfix -n /dev/sda3
   ```

3. Mounted the volume read-only to confirm that files were accessible and to allow data backup:

   ```bash
   sudo mkdir -p /mnt/data
   sudo mount -t ntfs3 -o ro /dev/sda3 /mnt/data
   ```

4. Unmounted it before repair:

   ```bash
   sudo umount /mnt/data
   ```

5. Ran the limited NTFS repair:

   ```bash
   sudo ntfsfix /dev/sda3
   sudo ntfsfix -d /dev/sda3
   ```

   The `-d` option attempts to clear the volume's dirty flag. The command reported that the volume mounted, the MFT and MFT mirror were processed, and the alternate boot sector was checked.

6. Mounted normally, without a force option:

   ```bash
   sudo mount -t ntfs3 /dev/sda3 /mnt/data
   ```

7. Verified that the mount was read-write and performed a temporary file creation/removal test.

The normal read-write mount and write test succeeded.

## Using the interactive recovery script

The companion script is:

```text
ntfs_dirty_volume_recovery.sh
```

It is configured for the NTFS filesystem UUID:

```text
381F02D24F6B51F7
```

### 1. Install the required tools

On Ubuntu:

```bash
sudo apt update
sudo apt install ntfs-3g
```

The script also uses standard Linux utilities such as `lsblk`, `findmnt`, `mount`, and `dmesg`.

### 2. Make the script executable

From the directory containing the script:

```bash
chmod +x ntfs_dirty_volume_recovery.sh
```

### 3. Run it as your normal user

```bash
./ntfs_dirty_volume_recovery.sh
```

Do not start the script with `sudo`; it requests elevated privileges only for individual operations.

### 4. Menu options

| Option | Action |
|---|---|
| `1` | Show the target partition and mount status |
| `2` | Run `ntfsfix -n` diagnostics (check-only) and display relevant kernel messages |
| `3` | Mount the volume read-only at `/mnt/data` for backup |
| `4` | Ask for explicit confirmation, then run `ntfsfix -d` |
| `5` | Attempt a normal read-write mount, without force |
| `6` | Unmount the target volume |
| `0` | Exit |

The script does not format or repartition the drive. It also does not use `force` mounting.

## Recommended response when the issue happens again

1. Connect the external drive and run the script.
2. Select **1** to confirm that the expected UUID is detected.
3. Select **2** to collect diagnostics.
4. If the volume is readable, select **3** and back up important files before attempting repair.
5. Unmount the volume if necessary, then select **4** only after reviewing the warning and confirming that you want to proceed.
6. Select **5** to try a normal read-write mount.
7. Select **6** before physically disconnecting the drive.

If the UUID is not found, stop and verify the drive and partition with:

```bash
lsblk -f
```

Do not change the script's UUID to another partition unless you have positively identified the intended NTFS volume.

## Limitations and data safety

- `ntfsfix` is a limited Linux repair utility. It is **not** a Linux equivalent of the full Windows `chkdsk` utility.
- A successful `ntfsfix` run or read-write mount does **not** prove that every NTFS structure is healthy.
- Back up important data as soon as it is accessible.
- If errors continue, the partition becomes inaccessible, or files appear damaged, avoid repeated repair attempts. Preserve the data and seek a full filesystem check using Windows `chkdsk` when access to a Windows system is available.
- Never unplug an external drive while it is mounted. Unmount it first.

## Why the script uses a UUID

Names such as `/dev/sda3` are assigned according to device discovery order and may change. The filesystem UUID is a more stable identifier for selecting this specific partition. The script also checks that the matching filesystem is NTFS before offering operations.

#!/usr/bin/env bash
#
# NixOS install for any machine, low-spec ones included (little RAM, eMMC storage, a weak battery, 32-bit UEFI).
# The installed disk is meant to boot both with UEFI (64 or 32 bits) and with BIOS (legacy): it is always partitioned
# as GPT, with an ESP (for UEFI) and a BIOS boot partition (for BIOS), whatever firmware the installer USB booted
# with. The bootloader itself comes from the flake, which has to install both parts: the script checks at the end
# what it installed.
# Run it from the NixOS installer USB, with network.
#
# Before running it:
# - On a machine with 32-bit UEFI (some tablets and small laptops), the stock NixOS installer USB only has the 64-bit
#   EFI loader and may not boot, and the flake has to install EFI/BOOT/BOOTIA32.EFI for the new system.
# - With UEFI, turn Secure Boot off in the firmware setup (Limine is not signed).
# - Have the flake repository ready: the script shows a deploy key to add to it on GitHub.
# - This script ERASES the chosen disk, Windows included.
#
# What it does: automatic disk detection, eMMC/NVMe partition names (mmcblk0p1), confirmation before erasing, the disk
# erased (only free space) before partitioning, other disks (for example an SD card), if confirmed, erased and left
# as an empty ext4 disk for files, and the system installed straight from the flake repository (nixos-install
# --flake): the script creates the deploy key, checks the repository before erasing anything and only sets the root
# password. Everything else (users, bootloader, firmware, 'update') comes from the flake.
# If a run stops with an error, running the script again continues the installation: it keeps the partitions of the
# earlier run (unless ERASE is typed), formats only what was not formatted yet and runs nixos-install again, which
# reuses everything already downloaded or built. The deploy key is reused too, in the same live session.
#
# There is NO swap partition: root takes the rest of the disk. The partitions are root (1), ESP (2) and BIOS boot (3).
# During the installation the only swap is the temporary swap file (deleted at the end), so the installed system has
# no swap unless the flake declares one (a swap file with swapDevices, or zramSwap). A disk with a swap partition
# (4 partitions, from the scripts that create one) is not continued: it gets erased.
#
# Changes from install-gpt-lowspec-noswap.sh (same partitions): it is for any machine, with UEFI or BIOS. It does not
# warn when the installer booted with BIOS; it checks on the disk that the partition table is GPT, with the esp and
# bios_grub flags; it clears the boot code of the MBR before nixos-install; it installs Limine 12.11.2 whatever version
# the nixpkgs of the flake has (limineVersion, only for the installation); and at the end it shows whether the
# bootloader of the flake was installed for 64-bit UEFI, 32-bit UEFI and BIOS, and the Limine version (and waits for
# Enter if something is missing or the version is not the pinned one). The low power mode (one CPU core, dimmed
# screen, one build and one download at a time) only runs on machines with a battery and/or with less than 5 GiB of
# RAM; other machines install with every core.
#
# Old BIOSes that only boot a disk with an active MBR partition: not covered on purpose. Marking the partition of the
# protective MBR as active (parted disk_set pmbr_boot on) makes them boot, but the UEFI specification forbids it and
# strict UEFI firmwares then do not boot the disk. If one of those machines does not boot it, run that command by hand
# on its disk, knowing that this disk may then stop booting with UEFI.

# Clean the terminal before proceeding with user setup
clear

# SUDO
sudo -i

# Stop with an error message (without powering off), also when the script comes through a pipe
fail() {
  echo "ERROR: $1"
  [ -t 0 ] || cat > /dev/null
  exit 1
}

cancel() {
  echo "Cancelled: nothing was changed."
  # When the script comes through a pipe, drain the rest so it does not keep running after this exit
  [ -t 0 ] || cat > /dev/null
  exit 1
}

# Ask everything first, before touching the disk
# Ask for a password twice (visible, by the user's choice) until both match and it is not empty. $1 = variable, $2 = whose
ask_password() {
  local first second
  while true; do
    read -rp "Type the password for $2: " first < /dev/tty
    read -rp "Type it again: " second < /dev/tty
    [ -n "$first" ] && [ "$first" = "$second" ] && break
    echo "Empty or different passwords: try again."
  done
  printf -v "$1" "%s" "$first"
}

# Clean the terminal before proceeding with user setup
#clear

# setting password for user 'root'. It is the only password the script sets: the other users and their passwords
# come from the flake (mutable users).
echo ""
ask_password passwordRoot root
echo ""
echo "Password for root is saved!"
echo ""

echo "Now set the Nix Profile name..."
echo ""
echo "ATTENTION! It must match the name of the configuration in the flake.nix of your repo (nixosConfigurations.<name>)."
echo "The default is 'nixos'."
read -rp "Type Nix Profile name: " nixProfile < /dev/tty
nixProfile=${nixProfile:-nixos} # Use 'nixos' if left empty
echo ""

# Deploy key for the flake repository (what 'connect-repo' did after the first boot). It is created on this live
# system, which clones the repository during the installation, and copied to the new system at the end so 'update'
# keeps working. If the script runs again in the same live session, it reuses the key already added on GitHub.
mkdir -p /root/.ssh
chmod 700 /root/.ssh
printf '%s\n' "Host github.com" "  HostName github.com" "  User git" "  IdentityFile /root/.ssh/github_deploy_key" \
  "  IdentitiesOnly yes" "  StrictHostKeyChecking accept-new" > /root/.ssh/config
[ -f /root/.ssh/github_deploy_key ] || ssh-keygen -t ed25519 -f /root/.ssh/github_deploy_key -N "" < /dev/null > /dev/null
echo "Add this key to your GitHub repository as a deploy key (Settings > Deploy keys, read access is enough):"
echo ""
cat /root/.ssh/github_deploy_key.pub
echo ""

# Repository and branch, checked now with the deploy key: a wrong URL, branch or key shows up before erasing anything
while true; do
  read -rp "SSH URL of the repository (e.g. git@github.com:user/repo.git), or press Enter to cancel: " repoUrl < /dev/tty
  [ -n "$repoUrl" ] || cancel
  if ! [[ $repoUrl =~ ^[^@/:]+@[^@/:]+:[^:]+$ ]]; then
    echo "Use the SSH URL of the repository, like git@github.com:user/repo.git (not the https one)."
    continue
  fi
  read -rp "Branch (press Enter for the default branch of the repository): " branch < /dev/tty
  ref="HEAD"
  [ -n "$branch" ] && ref="refs/heads/$branch"
  git ls-remote --exit-code "$repoUrl" "$ref" < /dev/null > /dev/null && break
  echo "Could not read ${branch:+the branch '$branch' of }$repoUrl: check the URL, the branch and that the deploy key was added on GitHub, then try again."
  echo ""
done
# git@github.com:user/repo.git -> git@github.com/user/repo.git (the format 'update' reads from /root/.github_repo_url)
repoPath=$(tr ':' '/' <<< "$repoUrl")
echo "Repository found: $repoPath${branch:+ (branch $branch)}"
echo ""

echo "Everything is set!"

# Detect the disk to install on, without asking: the internal disk. Never the installer USB (mounted
# at /iso), removable media, USB disks, SD cards (mmc type "SD"; the eMMC is "MMC") or the eMMC boot/rpmb areas.
# On machines with eMMC storage (tablets, small laptops) it is the eMMC (mmcblk0 or mmcblk1); otherwise, the only
# internal disk left. With several candidates, it asks. The disk is always confirmed with YES before erasing it.
isoDisk=""
isoSource="$(findmnt -nvo SOURCE /iso 2>/dev/null)"
if [ -n "$isoSource" ]; then
  isoDisk="$(lsblk -ndo PKNAME "$isoSource" 2>/dev/null)"
  # The ISO is usually mounted from the whole USB device, which has no parent: use its own name
  [ -n "$isoDisk" ] || isoDisk="$(lsblk -ndo NAME "$isoSource" 2>/dev/null)"
fi
candidates=()
emmc=()
for d in /sys/block/*; do
  n="${d##*/}"
  case "$n" in loop*|ram*|zram*|sr*|fd*|dm-*|md*|mmcblk*boot*|mmcblk*rpmb) continue ;; esac
  [ "$n" = "$isoDisk" ] && continue
  [ "$(cat "$d/removable" 2>/dev/null)" = "1" ] && continue
  [ "$(lsblk -ndo TRAN "/dev/$n" 2>/dev/null)" = "usb" ] && continue
  [ "$(cat "$d/size" 2>/dev/null || echo 0)" -gt 0 ] || continue
  if [[ $n == mmcblk* ]]; then
    [ "$(cat "$d/device/type" 2>/dev/null)" = "MMC" ] || continue
    emmc+=("$n")
  fi
  candidates+=("$n")
done
if [ "${#emmc[@]}" -eq 1 ]; then
  diskName="${emmc[0]}"
elif [ "${#candidates[@]}" -eq 1 ]; then
  diskName="${candidates[0]}"
else
  # Only when it cannot decide (no disk or several): show the disks and ask
  echo "Could not choose the disk automatically (candidates: ${candidates[*]:-none})."
  lsblk -d -o NAME,SIZE,TYPE,RM,TRAN,MODEL
  read -rp "Disk name (e.g. 'mmcblk0', 'nvme0n1' or 'sda'): " diskName < /dev/tty
fi
echo "Disk to install on: /dev/$diskName"

# The disk gets the same layout whatever firmware this live system booted with (UEFI or BIOS), so it can boot with
# both. Only say which one this machine used. Without UEFI there are no EFI variables to write: GRUB with
# canTouchEfiVariables = true fails, and so does Limine unless it installs as removable (checked in nixpkgs).
if [ -d /sys/firmware/efi ]; then
  echo "Firmware of this machine: UEFI, $(cat /sys/firmware/efi/fw_platform_size 2>/dev/null || echo '?') bits."
else
  echo "Firmware of this machine: BIOS (legacy, or UEFI in compatibility mode)."
  echo "NOTE: without UEFI there are no EFI variables, so nixos-install fails if the flake writes a boot entry"
  echo "(canTouchEfiVariables = true without efiInstallAsRemovable = true). Install the UEFI part as removable, in EFI/BOOT/."
fi
echo "The disk will be prepared to boot with UEFI (64 and 32 bits) and with BIOS: GPT, with an ESP and a BIOS boot partition."

# What a disk is, or why it was not chosen, for the lists below
disk_note() {
  local note="discarded" c
  case "$1" in mmcblk*boot*|mmcblk*rpmb) note="eMMC boot area" ;; zram*|ram*) note="RAM disk" ;; sr*) note="CD/DVD" ;; esac
  [ "$(cat "/sys/block/$1/removable" 2>/dev/null)" = "1" ] && note="removable"
  [ "$(lsblk -ndo TRAN "/dev/$1" 2>/dev/null)" = "usb" ] && note="USB disk"
  [[ $1 == mmcblk* ]] && [ "$(cat "/sys/block/$1/device/type" 2>/dev/null)" = "SD" ] && note="SD card"
  [ "$1" = "$isoDisk" ] && note="installer USB"
  for c in "${candidates[@]}"; do [ "$c" = "$1" ] && note="candidate"; done
  echo "$note"
}

# Last chance: show every disk found and the one chosen, with its current partitions, before erasing
# it (Windows included). If the user does not confirm, they can pick another disk from the list.
show_disks() {
  echo ""
  echo "Disks found (>> = the chosen one):"
  while read -r name rest; do
    if [ "$name" = "$diskName" ] && has_install_layout "$name"; then
      printf '>> %-12s %s   <-- CHOSEN: has the partitions of an earlier run\n' "$name" "$rest"
    elif [ "$name" = "$diskName" ]; then
      printf '>> %-12s %s   <-- CHOSEN: WILL BE ERASED\n' "$name" "$rest"
    else
      printf '   %-12s %s   (%s)\n' "$name" "$rest" "$(disk_note "$name")"
    fi
  done < <(lsblk -dn -e 7 -o NAME,SIZE,TYPE,TRAN,MODEL)
  echo ""
  echo "Current partitions of /dev/$diskName:"
  lsblk -o NAME,SIZE,FSTYPE,LABEL,MOUNTPOINTS "/dev/$diskName"
  echo ""
}

# A disk from the list that can be installed on: not the installer USB, the eMMC boot areas,
# RAM disks or CD/DVD drives. USB disks and SD cards are allowed when the user picks them.
installable() {
  [ -n "$1" ] && [ -b "/dev/$1" ] || return 1
  lsblk -dn -e 7 -o NAME | grep -qx -- "$1" || return 1
  [ "$1" = "$isoDisk" ] && return 1
  case "$1" in mmcblk*boot*|mmcblk*rpmb|zram*|ram*|sr*) return 1 ;; esac
  return 0
}

# True when a disk already has exactly the 3 partitions this script creates (GPT, named root, ESP and BIOS, in that
# order): an earlier run partitioned it and stopped, so the installation can continue on it without erasing it.
# A disk that comes with Windows (or anything else) never matches, and neither does one with a swap partition
# (4 partitions, from the scripts that create one).
has_install_layout() {
  local p="/dev/$1" i=0 name
  [[ $1 =~ [0-9]$ ]] && p="${p}p"
  [ "$(lsblk -ndo PTTYPE "/dev/$1" 2>/dev/null)" = "gpt" ] || return 1
  [ "$(lsblk -lno TYPE "/dev/$1" 2>/dev/null | grep -cx part)" -eq 3 ] || return 1
  for name in root ESP BIOS; do
    i=$((i + 1))
    [ "$(lsblk -ndo PARTLABEL "$p$i" 2>/dev/null)" = "$name" ] || return 1
  done
}

installable "$diskName" || { echo "Disk /dev/$diskName cannot be used."; cancel; }
resume=0 # 1 = continue the installation of an earlier run on the partitions it left
while true; do
  show_disks
  if has_install_layout "$diskName"; then
    echo "/dev/$diskName already has the partitions of an earlier run of this script. The installation can continue on"
    echo "them: nothing is erased, only what is not formatted yet gets formatted, and nixos-install reuses what it already did."
    read -rp "Type YES to continue the earlier installation, ERASE to erase /dev/$diskName and start over, or press Enter to choose another disk: " confirm < /dev/tty
    [ "$confirm" = "YES" ] && { resume=1; break; }
    [ "$confirm" = "ERASE" ] && break
  else
    read -rp "This will ERASE /dev/$diskName. Type YES to continue, or press Enter to choose another disk: " confirm < /dev/tty
    [ "$confirm" = "YES" ] && break
  fi
  read -rp "Disk to use instead (a name from the list), or press Enter to cancel: " other < /dev/tty
  [ -n "$other" ] || cancel
  if installable "$other"; then
    diskName="$other"
  else
    echo "'$other' cannot be used: pick a disk from the list (not the installer USB, eMMC boot areas, RAM disks or CD/DVD)."
  fi
done

# Other disks of this machine that can also be erased and left as an empty ext4 disk for the user's files (for
# example, an SD or microSD card in a card slot, which shows up as another mmcblk disk). NixOS is not installed on them and
# does not mount them: they are free space for files after the installation. Asked now, before erasing anything;
# Enter keeps each one as it is. The installer USB, other USB disks, the eMMC boot areas, RAM disks and CD/DVD
# drives are never offered.
alsoErase=()
for name in $(lsblk -dn -e 7 -o NAME); do
  [ "$name" = "$diskName" ] && continue
  installable "$name" || continue
  [ "$(lsblk -ndo TRAN "/dev/$name" 2>/dev/null)" = "usb" ] && continue
  echo ""
  echo "Another disk: /dev/$name ($(disk_note "$name")). Its current partitions:"
  lsblk -o NAME,SIZE,FSTYPE,LABEL,MOUNTPOINTS "/dev/$name"
  read -rp "Also ERASE /dev/$name and leave it as an empty disk for your files (ext4, NixOS is not installed on it)? Type YES to erase it, or press Enter to keep it: " confirm < /dev/tty
  [ "$confirm" = "YES" ] && alsoErase+=("$name")
done

# Partitions of a disk (/dev/sda1, /dev/mmcblk1p1, ...): only them, not the disk or what sits on top (LVM, encryption)
partitions_of() {
  lsblk -lnpo NAME,TYPE "/dev/$1" | awk '$2 == "part" { print $1 }'
}

# Stop using a disk before erasing it: turn off its swap and unmount its partitions (an earlier run of this
# script leaves them mounted on /mnt, with the swap on). If something still uses it (LVM, RAID, encryption, a busy
# mount), stop before erasing anything.
release_disk() {
  local p
  for p in $(partitions_of "$1"); do
    swapoff "$p" 2>/dev/null
    umount -A "$p" 2>/dev/null
  done
  if lsblk -rno TYPE,MOUNTPOINTS "/dev/$1" | grep -qvE '^(disk|part) *$'; then
    lsblk -o NAME,TYPE,MOUNTPOINTS "/dev/$1"
    fail "/dev/$1 is still in use (mounted, swap, LVM, RAID or encryption). Free it and run the script again: nothing was erased."
  fi
}

# Leave a disk with only free space, like deleting all its partitions with cfdisk: erase the signatures inside
# each partition (filesystems, old swap, RAID/LVM) and then the partition tables of the disk (MBR, GPT and the
# GPT backup at the end). Only this disk: the eMMC boot areas (mmcblk1boot0/boot1) are other devices and stay as they are.
wipe_disk() {
  local p
  echo ""
  echo "Erasing /dev/$1..."
  for p in $(partitions_of "$1"); do
    wipefs -af "$p"
  done
  udevadm settle # let udev finish reading the wiped partitions
  # Without -f, wipefs opens the disk exclusively (it fails if something still uses it) and, after erasing,
  # makes the kernel re-read the now empty partition table, so the old partitions disappear
  wipefs -a "/dev/$1" || fail "Could not erase the partition table of /dev/$1."
  udevadm settle # wait until the old partitions are gone before creating the new ones
}

# Leave an erased extra disk as one empty ext4 partition for files, labeled 'microSD' (SD cards) or 'Archivos' (other
# disks). Its root directory belongs to the group 'users' (GID 100 on NixOS, the group of every normal user) and the
# group can write on it (2775: new folders keep the group), so the users created by the flake can save files without
# sudo once it is mounted. Nothing mounts it: it is not in the NixOS configuration.
files_disk() {
  local p="/dev/$1" label="Archivos" dir
  [[ $1 =~ [0-9]$ ]] && p="${p}p"
  [ "$(disk_note "$1")" = "SD card" ] && label="microSD"
  echo ""
  echo "Preparing /dev/$1 for files (ext4, label '$label')..."
  parted -s "/dev/$1" -- mklabel msdos || return 1
  parted -s "/dev/$1" -- mkpart primary ext4 1MiB 100% || return 1
  udevadm settle
  mkfs.ext4 -F -L "$label" -E root_owner=0:100 "${p}1" || return 1
  # mkfs.ext4 cannot set the mode of the root directory: mount it for a moment to do it
  dir="$(mktemp -d)"
  mount "${p}1" "$dir" || return 1
  chmod 2775 "$dir"
  umount "$dir"
  rmdir "$dir"
}

# Stop using the disks (an earlier run leaves them mounted on /mnt, with the swap on) and erase them, so they are
# empty (only free space) when they get partitioned. When continuing an earlier run, the install disk is not erased.
installSwap=/mnt/.install-swap # temporary swap file for nixos-install (see below), active if an earlier run stopped
swapoff "$installSwap" 2>/dev/null
umount -R /mnt 2>/dev/null # free /mnt if an earlier run of this script left the new system mounted there
for name in "${alsoErase[@]}" "$diskName"; do release_disk "$name"; done
eraseDisks=("${alsoErase[@]}")
[ "$resume" = 1 ] || eraseDisks+=("$diskName")
for name in "${eraseDisks[@]}"; do wipe_disk "$name"; done
# The extra disks (an SD card, for example) are ready for files right away
for name in "${alsoErase[@]}"; do
  files_disk "$name" || fail "Could not prepare /dev/$name for files (NixOS was not installed yet)."
done

# Partition names: disks whose name ends in a digit (eMMC, NVMe) add a 'p' (mmcblk0 -> mmcblk0p1); sda -> sda1
part="/dev/$diskName"
[[ $diskName =~ [0-9]$ ]] && part="${part}p"

if [ "$resume" = 1 ]; then
  echo ""
  echo "Continuing the earlier installation: the partitions of /dev/$diskName are kept."
else
  partFail="Could not create the partitions of /dev/$diskName. Run the script again."

  # GPT partition table, for UEFI and BIOS alike (checked below, after udev)
  parted -s /dev/$diskName -- mklabel gpt || fail "$partFail"

  # parted numbers each new partition with the first free number, in the order they are created: root is 1, the ESP
  # is 2 and the BIOS boot partition is 3 (one less than in the scripts with a swap partition, where they are 3 and
  # 4): every 'set', format and mount below uses these numbers.

  # Add the root partition. There is no swap partition, so it fills the rest of the disk, up to the end.
  # It starts at 1024MiB, right where the BIOS boot partition ends (with 1024MB = 976.6MiB they would overlap).
  parted -s /dev/$diskName -- mkpart root ext4 1024MiB 100% || fail "$partFail"

  # No swap partition in this script (the scripts with swap put it in the last 2 GB of the disk).
  #parted -s /dev/$diskName -- mkpart swap linux-swap -2GB 100% || fail "$partFail"

  # Then the boot partition (number 2). NixOS by default uses the ESP (EFI system partition) as its /boot partition. It takes the first half of the space reserved at the start of the disk (1MiB to 512MiB, right where the BIOS boot partition below starts: it takes 512MiB to 1024MiB, and with 512MB = 488.3MiB about 24MiB between them went unused). Every UEFI firmware starts the bootloader from this partition: 64-bit ones from EFI/BOOT/BOOTX64.EFI and 32-bit ones (some tablets and small laptops) from EFI/BOOT/BOOTIA32.EFI. BIOS does not use it.
  parted -s /dev/$diskName -- mkpart ESP fat32 1MiB 512MiB || fail "$partFail"
  parted -s /dev/$diskName -- set 2 esp on || fail "$partFail"

  # BIOS boot partition (number 3), to boot with BIOS from a GPT disk: the BIOS runs the boot code of the MBR, and the
  # rest of the bootloader goes here (GRUB with boot.loader.grub.device puts its core here; Limine uses it with
  # boot.loader.limine.partitionIndex = 3). UEFI does not use it.
  parted -s /dev/$diskName -- mkpart BIOS 512MiB 1024MiB || fail "$partFail"
  parted -s /dev/$diskName -- set 3 bios_grub on || fail "$partFail"
fi

# parted returns before udev is done with the new partition table: each time parted closes the disk, udev reads it
# again and the partitions (/dev/mmcblk1p1, ...) can disappear for a moment. Wait until udev is done and the 3
# partitions are there; formatting right away once left root without a filesystem (P13).
udevadm settle
for i in 1 2 3; do
  for _ in $(seq 20); do [ -b "$part$i" ] && break; sleep 0.5; done
  [ -b "$part$i" ] || fail "The partition $part$i did not show up after partitioning /dev/$diskName. Run the script again."
done
udevadm settle

# Check the partition table on the disk itself (parted reads it, not the udev database), also when continuing an
# earlier run: GPT, with root (1), the ESP (2, flag esp: the type UEFI looks for) and the BIOS boot partition (3, flag
# bios_grub: the type GRUB looks for; Limine takes it by its number). This is what lets the disk boot with UEFI and BIOS.
# parted -m prints one line for the disk (path:size:transport:sector:sector:table:model:flags;) and one per partition
# (number:start:end:size:filesystem:name:flags;).
check_gpt_layout() {
  parted -s -m "/dev/$diskName" print 2>/dev/null | awk -F: '
    BEGIN { n = 0 }
    $1 ~ /^\/dev\// { table = $6 }
    $1 ~ /^[0-9]+$/ { n++; name[$1] = $6; flags[$1] = $7 }
    END {
      if (table == "") problem = "parted could not read its partition table"
      else if (table != "gpt") problem = "the partition table is " table ", not gpt"
      else if (n != 3) problem = "it has " n " partitions instead of 3"
      else if (name[1] != "root" || name[2] != "ESP" || name[3] != "BIOS") problem = "the partitions are not root, ESP and BIOS"
      else if (flags[2] !~ /esp/) problem = "partition 2 (ESP) does not have the esp flag"
      else if (flags[3] !~ /bios_grub/) problem = "partition 3 (BIOS) does not have the bios_grub flag"
      if (problem != "") { print problem; exit 1 }
    }'
}
gptProblem="$(check_gpt_layout)" || fail "/dev/$diskName is not partitioned as expected: $gptProblem. Run the script again and type ERASE to start over."
echo "Partition table of /dev/$diskName: GPT, with root (1), ESP (2, esp) and BIOS boot (3, bios_grub)."

#Formatting
# format_part <partition> <filesystem type> <what it is> <command...>: format it. When continuing an earlier run,
# only if it does not have that filesystem yet (the earlier run stopped before formatting it, or formatting failed).
format_part() {
  local dev="$1" type="$2" what="$3"
  shift 3
  if [ "$resume" = 1 ] && [ "$(blkid -p -o value -s TYPE "$dev" 2>/dev/null)" = "$type" ]; then
    echo "$dev ($what) is already formatted ($type) by the earlier run: kept."
    return
  fi
  "$@" "$dev" || fail "Could not format $dev ($what). Run the script again."
}
format_part "${part}1" ext4 root mkfs.ext4 -F -L nixos
format_part "${part}2" vfat ESP mkfs.fat -F 32 -n boot

# Nothing of the disks is mounted now, so /mnt is just a folder of this live system, in RAM. If an earlier run
# stopped before mounting the disk, it may have written there (the Nix store and caches of the installation), and
# that would take RAM hidden under the mount: delete it.
mountedOnMnt="$(findmnt -rno TARGET,SOURCE | grep -E '^/mnt(/| )')"
if [ -n "$mountedOnMnt" ]; then
  echo "$mountedOnMnt"
  fail "Something is still mounted on /mnt (above). Unmount it and run the script again."
fi
if [ -n "$(ls -A /mnt 2>/dev/null)" ]; then
  echo "Deleting what an earlier run left in /mnt (in the RAM of this live system)..."
  find /mnt -xdev -mindepth 1 -delete || fail "Could not empty /mnt. Reboot the installer USB and run the script again."
fi

# mounting. Stop if something fails: without root mounted on /mnt, the hardware configuration would have no
# fileSystems."/" (nixos-install fails with "fileSystems."/".fsType ... has no value defined") and everything
# would be written to the RAM of this live system.
mount "${part}1" /mnt || fail "Could not mount ${part}1 (root) on /mnt. Run the script again and type ERASE to start over."
mkdir -p /mnt/boot
mount "${part}2" /mnt/boot || fail "Could not mount ${part}2 (ESP) on /mnt/boot. Run the script again and type ERASE to start over."
# No swap partition to turn on: the only swap of the installation is the temporary swap file below.

# Hardware configuration of the new system (disks, kernel modules), which the flake imports. Only this file: the
# system itself comes from the flake, so no configuration.nix is written.
mkdir -p /mnt/etc/nixos
nixos-generate-config --root /mnt --show-hardware-config > /mnt/etc/nixos/hardware-configuration.nix || fail "Could not generate the hardware configuration."

# Limine pinned to one version for the installation (limineVersion): whatever the flake builds from pkgs.limine
# (pkgs.limine.override { targets = [ "i686" "x86_64" ]; } too, for BOOTIA32.EFI) is this version, not the one of the
# nixpkgs of the flake. A flake without Limine (with GRUB, for example) does not change.
# How: the flake imports the hardware configuration as <hardware> (the -I of nixos-install below) or as
# /etc/nixos/hardware-configuration.nix. While installing, both are this file of the live system: a module that imports
# the real one (/mnt/etc/nixos/hardware-configuration.nix) and adds a nixpkgs overlay that replaces pkgs.limine.
# It is in the RAM of this live system, so the pin is for the installation only: the installed system keeps the plain
# hardware configuration, and a flake whose rebuild ('update') passes its own -I hardware= or regenerates the hardware
# configuration goes back to its own Limine on the first rebuild, unless the flake pins this version too.
# - This version is not in the binary cache: Limine gets compiled here (a few minutes; slower in low power mode).
# - A flake with read-only pkgs (nixpkgs.nixosModules.readOnlyPkgs) does not take overlays: nixos-install stops with
#   an error about nixpkgs.overlays being read-only. A flake that takes Limine from somewhere else (its own input, for
#   example) ignores the pin. The boot check at the end shows the Limine version installed.
# To change the version: limineVersion and the hash of its tarball (nix store prefetch-file <tarball url>).
limineVersion=12.11.2
limineHash=sha256-mFNB3sLlHpHlwOqHF6cFtR7SpPaUCRu61Ptkcx1SKq8=
mkdir -p /etc/nixos
cat > /etc/nixos/hardware-configuration.nix << NIX || fail "Could not write /etc/nixos/hardware-configuration.nix on this live system."
# Written by install-lowspec-noswap.sh, for the installation only: the hardware configuration of the new system and
# Limine $limineVersion.
{ ... }:
{
  imports = [ /mnt/etc/nixos/hardware-configuration.nix ];
  nixpkgs.overlays = [
    (final: prev: {
      limine = prev.limine.overrideAttrs (old: {
        version = "$limineVersion";
        src = final.fetchurl {
          url = "https://github.com/Limine-Bootloader/Limine/releases/download/v$limineVersion/limine-$limineVersion.tar.gz";
          hash = "$limineHash";
        };
      });
    })
  ];
}
NIX

# The flake to install: git+ssh://git@github.com/user/repo.git[?ref=branch]#profile (the query goes before the '#')
flake_ref() {
  local ref="git+ssh://$repoPath"
  [ -n "$branch" ] && ref="$ref?ref=$branch"
  echo "$ref#$nixProfile"
}

# Memory for the installation (P14). Evaluating the flake can take more RAM than a low-spec machine has (2 GB, for
# example), and the programs of this live system (systemd included) are read from the installer USB (squashfs). Under
# memory pressure the kernel drops their pages and reads them again from the USB, over and over; once those reads
# failed, systemd crashed and the kernel panicked. So, for the rest of this live session:
# - a temporary swap file of 8 GiB on the new root, so the Nix evaluator has room. It is the only swap of the
#   installation (this script creates no swap partition). It is created after the hardware configuration (which
#   ignores swap files anyway) and deleted after the installation;
# - vm.swappiness=150: above 100 tells the kernel that swapping (to the new disk) costs less than reading files again
#   (from the USB), so it swaps the memory of the evaluator out instead of dropping the programs of the live system;
# - vm.min_free_kbytes=65536: 64 MiB always free for the USB and disk drivers, which cannot wait for memory;
# - no core dumps (ulimit -c 0): when nix crashed, systemd-coredump kept its memory image in /var/lib/systemd/coredump,
#   which is in the RAM of this live system.
# The real fix for the USB is booting the installer with "Copy ISO Files to RAM" (copytoram): then nothing is read
# from the USB after booting, and the copy in RAM can go to the swap like any other memory.
if ! swapon --show=NAME --noheadings | grep -qx "$installSwap"; then
  rm -f "$installSwap"
  if fallocate -l 8GiB "$installSwap" && chmod 600 "$installSwap" && mkswap "$installSwap" > /dev/null && swapon "$installSwap"; then
    echo "Temporary swap file for the installation: $installSwap (8 GiB, deleted at the end)."
  else
    rm -f "$installSwap"
    echo "WARNING: could not create the temporary swap file: the installation goes on WITHOUT any swap (there is no swap"
    echo "partition), so it may run out of memory (P14)."
  fi
fi
sysctl -q -w vm.swappiness=150 vm.min_free_kbytes=65536 || echo "WARNING: could not change the memory settings of the kernel."
ulimit -c 0
if [ "$(findmnt -no FSTYPE /iso 2>/dev/null)" != "tmpfs" ]; then
  echo "NOTE: this live system reads its programs from the installer USB. If the installation fails with 'Bus error'"
  echo "or 'SQUASHFS error', reboot the USB with 'Copy ISO Files to RAM' (kernel option copytoram) and run the script again."
fi

# Low power for the installation (P15). Downloading, unpacking and building with every core at full speed can draw
# more than the battery of a low-power machine can give: on a tablet, the screen flickered and the machine turned off.
# So, until it powers off:
# - only the first CPU core stays on (the others are turned off), without its burst frequency;
# - the screen backlight at 5% (the installation can be followed by SSH too);
# - one download and one build at a time, on one core (lowPowerOptions, for nixos-install below), which also keeps
#   the memory use low.
# It is slower, so it only runs on the machines that need it: those with a battery (laptops, tablets) and those with
# little RAM (less than lowRamMiB, usually low-power machines too), either of the two. Other machines use every core.
lowRamMiB=5120 # less than 5 GiB as the kernel counts it (MemTotal, a bit less than installed): 4 GB of RAM or less
# A battery of this machine: a power supply of type Battery, present, that is not the battery of a device connected
# to it (a wireless mouse or keyboard has scope Device)
hasBattery=0
for supply in /sys/class/power_supply/*; do
  [ "$(cat "$supply/type" 2>/dev/null)" = "Battery" ] || continue
  [ "$(cat "$supply/scope" 2>/dev/null)" = "Device" ] && continue
  [ "$(cat "$supply/present" 2>/dev/null)" = "0" ] && continue
  hasBattery=1
done
ramMiB="$(awk '/^MemTotal:/ { print int($2 / 1024) }' /proc/meminfo 2>/dev/null)"
ramMiB="${ramMiB:-0}" # unknown: counted as little RAM (low power mode is slower, never harmful)
lowPowerWhy=""
[ "$hasBattery" = 1 ] && lowPowerWhy="it has a battery"
[ "$ramMiB" -lt "$lowRamMiB" ] && lowPowerWhy="${lowPowerWhy:+$lowPowerWhy and }it has $ramMiB MiB of RAM"
lowPowerOptions=()
if [ -n "$lowPowerWhy" ]; then
  for cpu in /sys/devices/system/cpu/cpu[1-9]*/online; do
    { [ -w "$cpu" ] && echo 0 > "$cpu"; } 2>/dev/null
  done
  { [ -w /sys/devices/system/cpu/intel_pstate/no_turbo ] && echo 1 > /sys/devices/system/cpu/intel_pstate/no_turbo; } 2>/dev/null
  { [ -w /sys/devices/system/cpu/cpufreq/boost ] && echo 0 > /sys/devices/system/cpu/cpufreq/boost; } 2>/dev/null
  for light in /sys/class/backlight/*; do
    { [ -w "$light/brightness" ] && echo $(( $(cat "$light/max_brightness") / 20 + 1 )) > "$light/brightness"; } 2>/dev/null
  done
  lowPowerOptions=(--cores 1 --option max-substitution-jobs 1)
  echo "Low power mode for the installation, because $lowPowerWhy: $(nproc) CPU core(s) on, screen dimmed. It takes longer."
else
  echo "No low power mode: this machine has no battery and $ramMiB MiB of RAM. The installation uses its $(nproc) CPU cores."
fi

# Clear the boot code of the MBR: the first 440 bytes of the disk, which wipefs and parted keep (a disk that had
# Windows or another bootloader still has theirs). Then whatever is there at the end was written by the bootloader of
# the flake for BIOS, which is what the boot check before powering off looks at. The partition table (bytes 446 to
# 511) is not touched. Safe also when continuing an earlier run: nixos-install installs the bootloader again every
# time (NIXOS_INSTALL_BOOTLOADER=1).
dd if=/dev/zero of="/dev/$diskName" bs=440 count=1 conv=fsync status=none || fail "Could not clear the boot code of the MBR of /dev/$diskName."

echo ""
echo "Now installing NixOS from $(flake_ref)..."
echo ""
# Install straight from the flake: the first generation is already the system of the repo, with nothing in between
# to clean up later.
# - XDG_CACHE_HOME: the Nix caches (the clone of the repo, the nixpkgs sources) go to the new disk instead of RAM
#   (this live system runs from RAM, and a low-spec machine may have only 2 GB). Deleted after the installation.
# - DISK: the install disk as a plain name (e.g. mmcblk1), read by the flake with builtins.getEnv "DISK" (needs --impure).
# - -I hardware: the module of this live system written above (the hardware configuration and the Limine pin).
# - --no-channel-copy: do not copy the nixpkgs of the ISO to the new system. --max-jobs 1: one build at a time.
# - lowPowerOptions, only in low power mode (P15): --cores 1 and max-substitution-jobs 1, each build on one core and
#   one download at a time. Without them, nix uses every core and its default number of parallel downloads.
# - --no-root-passwd: nixos-install only asks for it on a terminal, so it is set below with chpasswd.
# If it fails (a wrong profile name, the network), it can be retried here without partitioning again.
until XDG_CACHE_HOME=/mnt/.install-cache DISK="$diskName" nixos-install --flake "$(flake_ref)" --impure \
    -I hardware=/etc/nixos/hardware-configuration.nix \
    --no-channel-copy --no-root-passwd --max-jobs 1 "${lowPowerOptions[@]}" < /dev/null; do
  echo ""
  echo "nixos-install failed with $(flake_ref): read the error above."
  read -rp "Press Enter to try again, type another Nix profile name to try with it, or type STOP to quit: " answer < /dev/tty
  [ "$answer" = "STOP" ] && fail "nixos-install failed: NixOS was not installed. Run the script again and type YES to continue from here (the partitions are kept)."
  [ -n "$answer" ] && nixProfile="$answer"
done
rm -rf /mnt/.install-cache

# Setting 'root' password. The other users and their passwords come from the flake (mutable users).
# With the chpasswd of the new system, run inside it (as nixos-install does with passwd). 'chpasswd -R /mnt' runs
# the one of this live system, which loads the PAM modules of the new system, built from another nixpkgs (P17).
echo "root:$passwordRoot" | nixos-enter --root /mnt -c '/nix/var/nix/profiles/system/sw/bin/chpasswd' \
  || fail "Could not set the root password (fix it with: nixos-enter --root /mnt, then passwd)."

# Hand the repository over to the new system, so 'update' can rebuild from it: the deploy key, the SSH config for
# github.com (and its host key, already accepted) and the repository URL
mkdir -p /mnt/root/.ssh
chmod 700 /mnt/root /mnt/root/.ssh
cp -p /root/.ssh/config /root/.ssh/github_deploy_key /root/.ssh/github_deploy_key.pub /mnt/root/.ssh/ || fail "Could not copy the deploy key to the new system."
[ -f /root/.ssh/known_hosts ] && cp -p /root/.ssh/known_hosts /mnt/root/.ssh/
echo "$repoPath" > /mnt/root/.github_repo_url

# Delete from the new system what the installation left and nothing uses (sources, compilers and other build
# dependencies of what was compiled here). The installed generation stays: the system profile keeps it.
echo ""
echo "Removing what the installation left and the new system does not use..."
nixos-enter --root /mnt -c 'nix-collect-garbage' < /dev/null || echo "WARNING: could not clean the Nix store of the new system. It works anyway: run 'sudo nix-collect-garbage' after booting."
# The temporary swap file is not part of the new system
swapoff "$installSwap" 2>/dev/null
rm -f "$installSwap"
echo ""

# Boot check: what the bootloader of the flake installed on the disk, for each kind of firmware.
# - UEFI: the fallback paths of the ESP, which UEFI firmwares start without a boot entry in their NVRAM (such an entry
#   exists only on the machine that wrote it, with canTouchEfiVariables): EFI/BOOT/BOOTX64.EFI for 64-bit UEFI and
#   EFI/BOOT/BOOTIA32.EFI for 32-bit UEFI. FAT ignores upper and lower case, and so does find -ipath.
# - BIOS: boot code in the MBR, cleared before nixos-install, so anything there was written by the bootloader (GRUB
#   with boot.loader.grub.device, Limine with biosSupport and biosDevice). NixOS does not check the result of
#   'limine bios-install' (R5): a BIOS install that failed only shows up here.
# If something is missing, wait for Enter before powering off, so the warning can be read.
efi_fallback() {
  [ -n "$(find /mnt/boot -maxdepth 3 -ipath "/mnt/boot/efi/boot/$1" -type f 2>/dev/null)" ]
}
uefi64=no; efi_fallback bootx64.efi && uefi64=yes
uefi32=no; efi_fallback bootia32.efi && uefi32=yes
cmp -s -n 440 /dev/zero "/dev/$diskName"
case $? in 0) bios=no ;; 1) bios=yes ;; *) bios="unknown (could not read the MBR)" ;; esac
echo "What the bootloader of the flake installed on /dev/$diskName:"
echo "  UEFI 64 bits (EFI/BOOT/BOOTX64.EFI):  $uefi64"
echo "  UEFI 32 bits (EFI/BOOT/BOOTIA32.EFI): $uefi32"
echo "  BIOS (boot code in the MBR):          $bios"
# Limine version on the disk (the pin above): the version string inside its EFI files and limine-bios.sys. Empty with
# a bootloader that is not Limine.
limineFound="$(LC_ALL=C find /mnt/boot -maxdepth 3 -type f \( -iname '*.efi' -o -iname 'limine-bios.sys' \) \
  -exec grep -a -o -h -E 'Limine [0-9]+\.[0-9]+(\.[0-9]+)?' {} + 2>/dev/null | sed 's/^Limine //' | sort -u | tr '\n' ' ')"
limineFound="${limineFound% }"
[ -n "$limineFound" ] && echo "  Limine version (EFI and BIOS files):  $limineFound"
bootProblem=0
if [ -n "$limineFound" ] && [ "$limineFound" != "$limineVersion" ]; then
  bootProblem=1
  echo "WARNING: the Limine on the disk is not $limineVersion: the flake does not build it from pkgs.limine, so the pin"
  echo "of this script did not apply."
fi
if [ "$bios" != yes ]; then
  bootProblem=1
  echo "WARNING: it will not boot with BIOS. The flake needs GRUB with boot.loader.grub.device = \"/dev/$diskName\", or Limine"
  echo "with biosSupport = true, biosDevice = \"/dev/$diskName\" and partitionIndex = 3 (the BIOS boot partition)."
fi
if [ "$uefi64" != yes ]; then
  bootProblem=1
  echo "WARNING: no EFI/BOOT/BOOTX64.EFI: 64-bit UEFI firmwares only start it through a boot entry in their NVRAM, if the"
  echo "flake wrote one on this machine. For any 64-bit UEFI machine, the flake needs efiInstallAsRemovable = true."
fi
if [ "$uefi32" != yes ]; then
  # A warning only when this machine has 32-bit UEFI; otherwise a note
  [ "$(cat /sys/firmware/efi/fw_platform_size 2>/dev/null)" = 32 ] && bootProblem=1
  echo "NOTE: machines with 32-bit UEFI (some tablets and small laptops) will not boot it: they need EFI/BOOT/BOOTIA32.EFI"
  echo "(Limine built for i686, copied with boot.loader.limine.additionalFiles)."
fi
if [ "$bootProblem" = 1 ]; then
  sync
  echo ""
  read -rp "Read the warnings above, then press Enter to power off: " _ < /dev/tty
fi
echo ""

# Final messages
echo "Everything's done!"
echo ""
echo "Now shutting down the system..."
echo ""
echo "Don't forget to REMOVE the installation media and then boot the system!"
sleep 5

# shutdown the system after installation
poweroff

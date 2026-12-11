#!/usr/bin/env bash
set -euo pipefail

PHASE=""
LUKS_DEV=""

usage() {
    cat <<'EOF'
Usage: ./setup-secureboot-tpm.sh --phase <1|2> [--device /dev/nvme0n1p2]

Automates Secure Boot (sbctl) + TPM2 LUKS auto-unlock (sd-encrypt + PCR 7)
for an Arch Linux install using systemd-boot + LUKS2.

Phases:
  --phase 1   Run while BIOS Secure Boot is in Setup Mode (keys cleared):
                - Switches mkinitcpio to systemd + sd-encrypt
                - Converts systemd-boot entries from cryptdevice= to rd.luks.name=
                - Rebuilds initramfs (mkinitcpio -P)
                - Creates & enrolls sbctl keys (--microsoft) and signs EFI/kernels
  --phase 2   Run after re-enabling Secure Boot in BIOS:
                - Verifies Secure Boot is active
                - Enrolls TPM2 (PCR 7) on your LUKS root partition

Options:
  --device <path>  Explicit LUKS partition for phase 2 (auto-detected if omitted)
  -h, --help       Show this help
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --phase)
            PHASE="${2:-}"
            shift 2
            ;;
        --device)
            LUKS_DEV="${2:-}"
            shift 2
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "Unknown option: $1" >&2
            usage >&2
            exit 1
            ;;
    esac
done

case "$PHASE" in
    1|2) ;;
    *)
        echo "Error: specify --phase 1 or --phase 2." >&2
        usage >&2
        exit 1
        ;;
esac

if [ "$EUID" -eq 0 ]; then
    echo "Run as your normal user (the script uses sudo where needed)." >&2
    exit 1
fi

step() {
    printf '\n==> %s\n' "$1"
}

if ! command -v sbctl >/dev/null 2>&1; then
    echo "Error: sbctl is not installed. Install it first: sudo pacman -S sbctl" >&2
    exit 1
fi

if [ "$PHASE" = "1" ]; then
    step "Checking Secure Boot Setup Mode"
    status_out="$(sudo sbctl status)"
    printf '%s\n' "$status_out"
    if ! printf '%s\n' "$status_out" | grep -qiE 'Setup Mode:.*Enabled'; then
        cat >&2 <<'EOF'

Error: BIOS Secure Boot is NOT in Setup Mode.
Reboot into your laptop's UEFI/BIOS settings, clear/reset Secure Boot keys
so it enters Setup Mode, boot back into Arch, and re-run --phase 1.
EOF
        exit 1
    fi

    step "Switching /etc/mkinitcpio.conf to systemd + sd-encrypt hooks"
    sudo cp -a /etc/mkinitcpio.conf /etc/mkinitcpio.conf.bak
    NEW_HOOKS='HOOKS=(base systemd autodetect microcode modconf kms keyboard sd-vconsole block sd-encrypt filesystems fsck)'
    sudo sed -i -E "s|^HOOKS=\(.*\)|$NEW_HOOKS|" /etc/mkinitcpio.conf
    grep '^HOOKS=' /etc/mkinitcpio.conf

    step "Converting systemd-boot entries from cryptdevice= to rd.luks.name="
    shopt -s nullglob
    entries=(/boot/loader/entries/*.conf)
    if [ "${#entries[@]}" -eq 0 ]; then
        echo "Warning: no entries found in /boot/loader/entries/*.conf (skipping conversion)."
    else
        # Detect the real LUKS UUID (rd.luks.name= requires the LUKS UUID, never PARTUUID=)
        detected_luks_dev="$(sudo blkid -t TYPE=crypto_LUKS -o device | head -n 1 || true)"
        detected_luks_uuid=""
        if [ -n "$detected_luks_dev" ]; then
            detected_luks_uuid="$(sudo blkid -s UUID -o value "$detected_luks_dev" || true)"
        fi

        for entry in "${entries[@]}"; do
            if sudo grep -q 'cryptdevice=' "$entry"; then
                sudo cp -a "$entry" "${entry}.bak"
                # Convert cryptdevice=UUID=<uuid>:<name>[:opts] -> rd.luks.name=<uuid>=<name>
                sudo sed -i -E 's|cryptdevice=UUID=([^:[:space:]]+):([^:[:space:]]+)(:[^[:space:]]*)?|rd.luks.name=\1=\2|g' "$entry"
                # Convert cryptdevice=PARTUUID=<id>:<name>[:opts] -> rd.luks.name=<LUKS_UUID>=<name>
                if sudo grep -q 'cryptdevice=PARTUUID=' "$entry"; then
                    if [ -z "$detected_luks_uuid" ]; then
                        echo "Error: $entry uses cryptdevice=PARTUUID=..., and LUKS UUID could not be auto-detected." >&2
                        exit 1
                    fi
                    sudo sed -i -E "s|cryptdevice=PARTUUID=[^:[:space:]]+:([^:[:space:]]+)(:[^[:space:]]*)?|rd.luks.name=${detected_luks_uuid}=\1|g" "$entry"
                fi
                echo "Updated $entry"
            else
                echo "No cryptdevice= in $entry (already converted or not needed)"
            fi
        done
    fi

    step "Rebuilding initramfs (mkinitcpio -P)"
    sudo mkinitcpio -P

    step "Creating and enrolling Secure Boot keys (--microsoft for laptop OEM/GPU compatibility)"
    if [ ! -d /usr/share/secureboot/keys ]; then
        sudo sbctl create-keys
    fi
    sudo sbctl enroll-keys --microsoft

    step "Signing systemd-boot and installed kernels"
    for efi in \
        /boot/EFI/systemd/systemd-bootx64.efi \
        /boot/EFI/BOOT/BOOTX64.EFI \
        /boot/vmlinuz-*
    do
        if sudo test -f "$efi"; then
            sudo sbctl sign -s "$efi"
        fi
    done

    step "Verifying signatures"
    sudo sbctl verify || true

    cat <<'EOF'

Phase 1 complete!
Next steps:
  1. Reboot into your laptop's UEFI/BIOS settings.
  2. Enable Secure Boot (save & exit).
  3. Boot back into Arch (enter your LUKS passphrase one last time).
  4. Run: ./setup-secureboot-tpm.sh --phase 2
EOF
    exit 0
fi

# Phase 2: Enroll TPM2 PCR 7
step "Verifying Secure Boot is enabled"
status_out="$(sudo sbctl status)"
printf '%s\n' "$status_out"
if ! printf '%s\n' "$status_out" | grep -qiE 'Secure Boot:.*Enabled'; then
    echo "Error: Secure Boot is not enabled yet. Enable it in BIOS first, then re-run --phase 2." >&2
    exit 1
fi

if [ -z "$LUKS_DEV" ]; then
    step "Auto-detecting LUKS partition"
    mapfile -t luks_devs < <(sudo blkid -t TYPE=crypto_LUKS -o device)
    if [ "${#luks_devs[@]}" -eq 0 ]; then
        echo "Error: no LUKS partition detected. Specify it manually with --device /dev/..." >&2
        exit 1
    elif [ "${#luks_devs[@]}" -gt 1 ]; then
        echo "Multiple LUKS partitions found:" >&2
        printf '  %s\n' "${luks_devs[@]}" >&2
        echo "Re-run with --device <partition>." >&2
        exit 1
    fi
    LUKS_DEV="${luks_devs[0]}"
fi

echo "Target LUKS partition: $LUKS_DEV"

step "Enrolling TPM2 (PCR 7 — Secure Boot state)"
echo "You will be prompted for your existing LUKS passphrase."
sudo systemd-cryptenroll --wipe-slot=tpm2 --tpm2-device=auto --tpm2-pcrs=7 "$LUKS_DEV"

cat <<'EOF'

Phase 2 complete!
Your LUKS partition is now bound to TPM2 PCR 7 (Secure Boot), with your
passphrase kept as a fallback. Reboot to verify automatic unlock.
EOF

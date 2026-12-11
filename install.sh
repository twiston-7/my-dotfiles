#!/usr/bin/env bash
set -euo pipefail

REPO_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
PROFILE=""
SKIP_AUR=0
CONFIGS_ONLY=0
WITH_EXTRAS=""

usage() {
    cat <<'EOF'
Usage: ./install.sh --profile <laptop-nvidia|desktop-amd> [options]

Options:
  --profile <name>   Hardware driver profile:
                       laptop-nvidia  AMD CPU + NVIDIA RTX 3060 Laptop GPU (Hybrid/Optimus)
                       desktop-amd    AMD CPU + AMD GPU
  --with-extras      Also install VSCodium (with all language deps, settings, keybindings,
                     and extensions) + Helium browser (set as default, middle-click scroll)
  --no-extras        Skip optional VSCodium + Helium setup without prompting
  --configs-only     Skip package & driver installation; only deploy dotfiles and user services
  --skip-aur         Install official packages & drivers, skip AUR packages (skips Win11 fonts & AUR apps)
  -h, --help         Show this help
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --profile)
            PROFILE="${2:-}"
            shift 2
            ;;
        --with-extras)
            WITH_EXTRAS=1
            shift
            ;;
        --no-extras)
            WITH_EXTRAS=0
            shift
            ;;
        --configs-only)
            CONFIGS_ONLY=1
            shift
            ;;
        --skip-aur)
            SKIP_AUR=1
            shift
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

if [ "$CONFIGS_ONLY" -eq 0 ]; then
    case "$PROFILE" in
        laptop-nvidia|desktop-amd) ;;
        *)
            echo "Error: --profile must be 'laptop-nvidia' or 'desktop-amd' (or pass --configs-only)." >&2
            usage >&2
            exit 1
            ;;
    esac
fi

if [ "$EUID" -eq 0 ]; then
    echo "Run this script as your normal user (not root). It will prompt for sudo when needed." >&2
    exit 1
fi

if [ -z "$WITH_EXTRAS" ]; then
    if [ -t 0 ]; then
        read -r -p "Enable optional mode (VSCodium + dev toolchains + extensions, Helium default browser with middle-click scroll)? [y/N] " reply
        case "$reply" in
            [yY]|[yY][eE][sS]) WITH_EXTRAS=1 ;;
            *) WITH_EXTRAS=0 ;;
        esac
    else
        WITH_EXTRAS=0
    fi
fi

read_pkg_file() {
    grep -Ev '^\s*(#|$)' "$1"
}

step() {
    printf '\n==> %s\n' "$1"
}

# 1. Install official packages & drivers
if [ "$CONFIGS_ONLY" -eq 0 ]; then
    step "Updating system and installing official packages + $PROFILE drivers"
    mapfile -t official_pkgs < <(read_pkg_file "$REPO_DIR/packages/official.txt")
    mapfile -t driver_pkgs < <(read_pkg_file "$REPO_DIR/packages/drivers-$PROFILE.txt")
    if [ "$WITH_EXTRAS" -eq 1 ]; then
        mapfile -t extras_official_pkgs < <(read_pkg_file "$REPO_DIR/packages/extras-official.txt")
        official_pkgs+=("${extras_official_pkgs[@]}")
    fi
    sudo pacman -Syu --needed "${official_pkgs[@]}" "${driver_pkgs[@]}"

    if command -v informant >/dev/null 2>&1; then
        step "Configuring informant (group membership and initial read state)"
        sudo usermod -aG informant "$USER"
        sudo informant read --all || true
    fi

    # 2. Bootstrap yay and install AUR packages (includes ttf-ms-win11-auto Windows 11 fonts)
    if [ "$SKIP_AUR" -eq 0 ]; then
        if ! command -v yay >/dev/null 2>&1; then
            step "Bootstrapping yay (AUR helper)"
            tmpdir="$(mktemp -d)"
            git clone https://aur.archlinux.org/yay-bin.git "$tmpdir/yay-bin"
            (cd "$tmpdir/yay-bin" && makepkg -si --noconfirm)
            rm -rf "$tmpdir"
        fi

        step "Installing AUR packages (including Windows 11 fonts via ttf-ms-win11-auto)"
        mapfile -t aur_pkgs < <(read_pkg_file "$REPO_DIR/packages/aur.txt")
        if [ "$WITH_EXTRAS" -eq 1 ]; then
            mapfile -t extras_aur_pkgs < <(read_pkg_file "$REPO_DIR/packages/extras-aur.txt")
            aur_pkgs+=("${extras_aur_pkgs[@]}")
        fi
        yay -S --needed "${aur_pkgs[@]}"
    fi

    # 3. Install system-level configs (/etc)
    step "Installing system configuration files (/etc)"
    sudo install -Dm644 "$REPO_DIR/system/modules-load.d/uinput.conf" /etc/modules-load.d/uinput.conf
    sudo install -Dm644 "$REPO_DIR/system/systemd/zram-generator.conf" /etc/systemd/zram-generator.conf
    sudo install -Dm644 "$REPO_DIR/system/udev/rules.d/70-uinput.rules" /etc/udev/rules.d/70-uinput.rules
    sudo install -Dm644 "$REPO_DIR/system/udev/rules.d/99-powercap.rules" /etc/udev/rules.d/99-powercap.rules

    if [ "$PROFILE" = "laptop-nvidia" ]; then
        step "Configuring NVIDIA Wayland & laptop suspend/resume"
        sudo install -Dm644 "$REPO_DIR/system/modprobe.d/nvidia.conf" /etc/modprobe.d/nvidia.conf
        sudo systemctl enable nvidia-suspend.service nvidia-hibernate.service nvidia-resume.service
        step "Rebuilding initramfs (mkinitcpio -P)"
        sudo mkinitcpio -P
    fi

    step "Loading uinput module and reloading udev rules"
    sudo modprobe uinput || true
    sudo udevadm control --reload-rules
    sudo udevadm trigger --subsystem-match=misc --sysname-match=uinput || true

    # 4. Enable system services
    step "Enabling system services"
    for svc in \
        NetworkManager.service \
        cosmic-greeter.service \
        ananicy-cpp.service \
        earlyoom.service \
        power-profiles-daemon.service \
        upower.service \
        lm_sensors.service \
        fstrim.timer \
        paccache.timer \
        reflector.timer
    do
        if systemctl list-unit-files "$svc" >/dev/null 2>&1; then
            sudo systemctl enable "$svc"
        fi
    done
fi

# 5. Deploy user configs, scripts, fonts, and wallpaper
step "Deploying user configs to ~/.config"
mkdir -p ~/.config/systemd/user ~/.local/bin ~/.local/share/fonts ~/Pictures

for dir in cosmic conky fontconfig fuzzel gtk-3.0 gtk-4.0 kitty qt6ct waybar; do
    if [ -d "$REPO_DIR/config/$dir" ]; then
        rm -rf "$HOME/.config/$dir"
        cp -a "$REPO_DIR/config/$dir" "$HOME/.config/$dir"
    fi
done

cp -a "$REPO_DIR/config/systemd/user/"*.service "$HOME/.config/systemd/user/"

# Rewrite hardcoded /home/twiston paths in COSMIC configs to the current user's $HOME
if [ "$HOME" != "/home/twiston" ]; then
    find "$HOME/.config/cosmic" -type f -exec sed -i "s|/home/twiston|$HOME|g" {} +
fi

step "Installing scripts, fonts, and wallpaper"
cp -a "$REPO_DIR/local/bin/"* "$HOME/.local/bin/"
chmod +x "$HOME/.local/bin/"*

if [ -d "$REPO_DIR/local/share/fonts/google-sans" ]; then
    cp -a "$REPO_DIR/local/share/fonts/google-sans" "$HOME/.local/share/fonts/"
    fc-cache -f
fi

if [ -f "$REPO_DIR/assets/Wallpaper.jpg" ]; then
    cp -a "$REPO_DIR/assets/Wallpaper.jpg" "$HOME/Pictures/Wallpaper.jpg"
fi

# 6. Optional mode: VSCodium + Helium browser setup
if [ "$WITH_EXTRAS" -eq 1 ]; then
    step "Configuring VSCodium (settings, keybindings, Wayland flags, and extensions)"
    mkdir -p "$HOME/.config/VSCodium/User"
    cp -a "$REPO_DIR/config/VSCodium/User/settings.json" "$HOME/.config/VSCodium/User/settings.json"
    cp -a "$REPO_DIR/config/VSCodium/User/keybindings.json" "$HOME/.config/VSCodium/User/keybindings.json"
    [ -f "$REPO_DIR/config/codium-flags.conf" ] && cp -a "$REPO_DIR/config/codium-flags.conf" "$HOME/.config/codium-flags.conf"

    if command -v codium >/dev/null 2>&1; then
        while IFS= read -r ext; do
            codium --install-extension "$ext" --force || true
        done < <(read_pkg_file "$REPO_DIR/packages/vscodium-extensions.txt")
    else
        echo "Warning: 'codium' not found in PATH; skipping extension installation."
    fi

    step "Configuring Helium as default browser with middle-click autoscroll"
    cp -a "$REPO_DIR/config/helium-flags.conf" "$HOME/.config/helium-flags.conf"
    cp -a "$REPO_DIR/config/mimeapps.list" "$HOME/.config/mimeapps.list"
    if command -v xdg-settings >/dev/null 2>&1; then
        xdg-settings set default-web-browser helium.desktop || true
    fi
fi

# 7. Apply dark mode & middle-click paste preference across gsettings/dconf
if command -v gsettings >/dev/null 2>&1; then
    step "Applying system-wide dark color scheme (gsettings/dconf)"
    (
        unset DCONF_PROFILE
        gsettings set org.gnome.desktop.interface color-scheme 'prefer-dark' || true
        gsettings set org.gnome.desktop.interface gtk-theme 'adw-gtk3-dark' || true
        gsettings set org.gnome.desktop.interface gtk-enable-primary-paste false || true
    )
    if [ -f /usr/share/dconf/profile/cosmic ]; then
        DCONF_PROFILE=/usr/share/dconf/profile/cosmic gsettings set org.gnome.desktop.interface color-scheme 'prefer-dark' || true
        DCONF_PROFILE=/usr/share/dconf/profile/cosmic gsettings set org.gnome.desktop.interface gtk-theme 'adw-gtk3-dark' || true
        DCONF_PROFILE=/usr/share/dconf/profile/cosmic gsettings set org.gnome.desktop.interface gtk-enable-primary-paste false || true
    fi
fi

# 8. Enable user systemd services
step "Enabling user systemd services"
systemctl --user daemon-reload || true
for usvc in \
    cliphist.service \
    ydotool.service \
    waybar.service \
    conky.service \
    swaync.service \
    syncthing.service
do
    systemctl --user enable "$usvc" || true
done

cat <<EOF

Done!
Next steps:
  1. Reboot into linux-zen so the new drivers, zram, and COSMIC greeter load cleanly.
  2. If you're on the laptop-nvidia profile:
     - Your desktop runs on the AMD iGPU by default for great battery life.
     - Launch games or GPU-heavy apps on the RTX 3060 with: prime-run <command>
       (In Steam launch options: prime-run %command%)
EOF

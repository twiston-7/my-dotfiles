# Arch Linux + COSMIC Dotfiles

Reproducible Arch Linux + COSMIC Wayland desktop setup with profiles for:
- **`laptop-nvidia`**: AMD CPU + NVIDIA RTX 3060 Laptop GPU (hybrid AMD iGPU + NVIDIA `nvidia-open-dkms` + `nvidia-prime`)
- **`desktop-amd`**: AMD CPU + AMD GPU

## What's included
- **Desktop**: COSMIC dark theme, custom keybindings (`Super+Shift+S` region screenshot to clipboard, `Super+V` Windows-style clipboard history with `cliphist` + `fuzzel` + `ydotool`), Waybar (with battery module), Conky, SwayNC, Kitty (Obsidian Mocha theme + `Ctrl+V` paste).
- **System-wide dark mode**: `gsettings`/`dconf` (`prefer-dark`, `adw-gtk3-dark`), GTK 3/4, Qt6 (`qt6ct`), and COSMIC dark mode.
- **Fonts & wallpaper**: Windows 11 system fonts (`ttf-ms-win11-auto` from AUR), `Google Sans Flex` / `Google Sans Code`, JetBrainsMono Nerd Font, Papirus-Dark icons, and wallpaper.
- **Performance & system**: `linux-zen`, `zram-generator` (50% RAM zstd swap), `ananicy-cpp` + CachyOS rules, `earlyoom`, `informant` (Arch News pacman hook), `uinput` udev rule (`70-uinput.rules`) for `ydotool`.
- **Optional mode (`--with-extras`)**:
  - **VSCodium**: Installs `vscodium-bin`, all language toolchains & debuggers (`clang`, `lldb`, `rust`, `go`, `delve`, `python`, `jdk-openjdk`, `kotlin`, `gradle`, `maven`), your `settings.json`, `keybindings.json`, Wayland flags, and all 21 extensions.
  - **Helium Browser**: Installs `helium-browser-bin`, sets it as the default browser (`xdg-settings` + `mimeapps.list`), and enables middle-click autoscroll (`--enable-blink-features=MiddleClickAutoscroll` in `helium-flags.conf`) while disabling GTK middle-click paste (`gtk-enable-primary-paste false`).

## Install on your laptop (after base Arch / `archinstall`)

1. Install `git` if not already installed and clone this repo:
   ```bash
   sudo pacman -S --needed git
   git clone <your-repo-url> ~/code/my-dotfiles
   cd ~/code/my-dotfiles
   ```
2. Run the installer with the laptop NVIDIA profile (add `--with-extras` to include VSCodium + Helium, or omit it to be prompted):
   ```bash
   chmod +x install.sh
   ./install.sh --profile laptop-nvidia --with-extras
   ```
3. Reboot into `linux-zen`.
4. *(Optional)* Set up Secure Boot + TPM2 LUKS auto-unlock:
   - Reboot into UEFI/BIOS and put Secure Boot into **Setup Mode** (clear keys).
   - Boot into Arch and run Phase 1:
     ```bash
     chmod +x setup-secureboot-tpm.sh
     ./setup-secureboot-tpm.sh --phase 1
     ```
   - Reboot into UEFI/BIOS, **enable Secure Boot**, boot back into Arch, and run Phase 2:
     ```bash
     ./setup-secureboot-tpm.sh --phase 2
     ```
   - Reboot once more to verify automatic TPM2 unlock.

### Useful flags
- `--with-extras` / `--no-extras` — Enable or skip the optional VSCodium + Helium setup non-interactively.
- `--configs-only` — Re-sync dotfiles, scripts, fonts, and user services without touching packages/drivers.
- `--profile desktop-amd` — Install using the AMD desktop driver profile.
- `--skip-aur` — Skip AUR packages.

### NVIDIA RTX 3060 Laptop notes
- Uses `nvidia-open-dkms` (recommended for Ampere / RTX 30-series with `linux-zen`) + `nvidia_drm.modeset=1 fbdev=1` + `NVreg_PreserveVideoMemoryAllocations=1` for Wayland and clean suspend/resume.
- Uses hybrid graphics (`mesa` + `vulkan-radeon` on the AMD iGPU by default for battery life). Run GPU-heavy apps/games on the RTX 3060 with `prime-run <command>` (or `prime-run %command%` in Steam).

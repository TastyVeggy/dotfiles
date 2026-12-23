# Arch Linux Setup Guide — Laptop (Ryzen 7 4750U, Vega iGPU)

Differences from `setup.md`: `@snapshots` and other excluded subvolumes, btrfs swapfile for
hibernation + zram, AMD iGPU instead of NVIDIA, laptop power/touchpad setup, boot-time tweaks,
and a fixed `/boot` backup hook.

## 0. BIOS

- Disable Secure Boot (the Arch ISO isn't signed)
- Enable CPPC if the option exists (needed for `amd_pstate`)
- If there is a sleep-mode option, pick "Linux" / S3 over "Windows" / modern standby
- Enable fast boot, disable anything unused (fingerprint reader, WWAN, etc.)

---

## 1. Pre-installation
> - [Overall video guide](https://www.youtube.com/watch?v=Xynotc9BKe8&t=2580s)
> - [btrfs + snapper guide](https://www.youtube.com/watch?v=maIu1d2lAiI)

### Connect to Wi-Fi
```bash
iwctl station wlan0 connect <SSID>
ping archlinux.org
```

### Sync system clock
```bash
timedatectl
```

### Partition the disk
```bash
lsblk
cfdisk /dev/<device>    # GPT
```

| Partition | Size | Type |
|---|---|---|
| `<efi>` | 1 GiB | EFI System |
| `<root>` | rest | Linux filesystem |

No swap partition: swap is a swapfile inside btrfs (for hibernation) plus zram.

### Format partitions
```bash
mkfs.fat -F 32 -n EFI /dev/<efi>
mkfs.btrfs -L arch /dev/<root>
```

### Set up btrfs subvolumes
```bash
mount /dev/<root> /mnt
btrfs subvolume create /mnt/@            # /
btrfs subvolume create /mnt/@home        # /home
btrfs subvolume create /mnt/@snapshots   # /.snapshots
btrfs subvolume create /mnt/@var_log     # /var/log            (kept out of root snapshots)
btrfs subvolume create /mnt/@pkg         # /var/cache/pacman/pkg
btrfs subvolume create /mnt/@docker      # /var/lib/docker
btrfs subvolume create /mnt/@swap        # /swap
umount /mnt
```

### Mount subvolumes
```bash
OPTS=noatime,compress=zstd:1
DEV=/dev/<root>

mount -o $OPTS,subvol=@ $DEV /mnt
mkdir -p /mnt/{boot,home,.snapshots,var/log,var/cache/pacman/pkg,var/lib/docker,swap}
mount -o $OPTS,subvol=@home      $DEV /mnt/home
mount -o $OPTS,subvol=@snapshots $DEV /mnt/.snapshots
mount -o $OPTS,subvol=@var_log   $DEV /mnt/var/log
mount -o $OPTS,subvol=@pkg       $DEV /mnt/var/cache/pacman/pkg
mount -o $OPTS,subvol=@docker    $DEV /mnt/var/lib/docker
mount -o noatime,subvol=@swap    $DEV /mnt/swap
mount /dev/<efi> /mnt/boot
```

`ssd`, `discard=async` and `space_cache=v2` are defaults now, no need to pass them.

### Swapfile (for hibernation)
Size it to your RAM:
```bash
btrfs filesystem mkswapfile --size <RAM>g /mnt/swap/swapfile
swapon /mnt/swap/swapfile
```

Verify with `lsblk` and `swapon`.

---

## 2. Base Install

### Pacstrap
```bash
pacstrap -K /mnt base linux linux-firmware amd-ucode btrfs-progs vim
```

`linux-firmware` pulls in every vendor's firmware. Once you know your Wi-Fi chip (`lspci -k`) you can
replace it with just `linux-firmware-amdgpu` + the matching Wi-Fi package (e.g. `linux-firmware-intel`,
`linux-firmware-realtek`, `linux-firmware-atheros`).

### Generate fstab and chroot
```bash
genfstab -U /mnt >> /mnt/etc/fstab
# remove subvolid= so a rolled-back @ (new id, same name) still mounts
sed -i 's/,subvolid=[0-9]*//' /mnt/etc/fstab
arch-chroot /mnt
```

Check `/etc/fstab`: every btrfs line should have `subvol=/@...` and no `subvolid`, and the swapfile
should be listed.

### Timezone and clock
```bash
ln -sf /usr/share/zoneinfo/Asia/Singapore /etc/localtime
hwclock --systohc
```

> Dual-booting Windows? Windows keeps the hardware clock in local time, Linux in UTC, so the clock
> is 8h off after switching. Make Windows use UTC too. In Windows, open a terminal as administrator
> and run:
> ```
> reg add "HKEY_LOCAL_MACHINE\System\CurrentControlSet\Control\TimeZoneInformation" /v RealTimeIsUniversal /d 1 /t REG_DWORD /f
> ```
> Then reboot Windows. Nothing to change on Linux: `timedatectl` should show `RTC in local TZ: no`.

### Localisation
Uncomment `en_US.UTF-8 UTF-8` in `/etc/locale.gen`, then:
```bash
locale-gen
```

Create `/etc/locale.conf`:
```
LANG=en_US.UTF-8
```

Create `/etc/vconsole.conf`:
```
KEYMAP=us
```

### Networking
Create `/etc/hostname` and add a hostname.

Create `/etc/hosts`:
```
127.0.0.1       localhost
::1             localhost
127.0.1.1       <hostname>.localdomain  <hostname>
```

### Root password
```bash
passwd
```

### Install packages
```bash
pacman -S grub efibootmgr networkmanager git reflector rsync \
          snapper snap-pac grub-btrfs inotify-tools \
          bluez bluez-utils xdg-utils alsa-utils sof-firmware \
          pipewire pipewire-audio pipewire-pulse wireplumber \
          mesa vulkan-radeon \
          power-profiles-daemon brightnessctl fwupd zram-generator \
          base-devel sudo cups bash-completion dosfstools
```

`linux-headers` is only needed for DKMS modules; add it later if something asks for it.

### zram
Create `/etc/systemd/zram-generator.conf`:
```ini
[zram0]
zram-size = min(ram / 2, 8192)
compression-algorithm = zstd
```

zram gets swap priority 100, the swapfile the default (-2), so normal swapping goes to zram and the
swapfile is only used for hibernation (or when zram is full).

### Configure mkinitcpio
In `/etc/mkinitcpio.conf`, leave `MODULES=()` empty and set:
```
HOOKS=(base systemd autodetect microcode modconf kms keyboard sd-vconsole block filesystems fsck)
```

- `kms` loads `amdgpu` early (native resolution from early boot on).
- Hibernation resume needs no `resume=` or hook: with the `systemd` hook, systemd stores the swapfile
  location in an EFI variable when hibernating and resumes from it.

Then regenerate:
```bash
mkinitcpio -P
```

Check the size with `lsinitcpio -a /boot/initramfs-linux.img`. It should be well under 50 MB. If it's
much bigger, removing `kms` is an option (amdgpu then loads from root, slightly later).

### Bootloader
In `/etc/default/grub`:
```
GRUB_TIMEOUT=1
GRUB_CMDLINE_LINUX_DEFAULT="loglevel=3 quiet"
```

`grub-mkconfig` adds `root=` and `rootflags=subvol=@` itself. Don't carry over the desktop's
`amd_iommu=off pcie_aspm=off`: those were desktop workarounds, and `pcie_aspm=off` hurts battery life.

```bash
grub-install --target=x86_64-efi --efi-directory=/boot --bootloader-id=GRUB
grub-mkconfig -o /boot/grub/grub.cfg
```

### Reflector
In `/etc/xdg/reflector/reflector.conf`, set `--country Singapore` (plus any nearby countries).

### Enable services
```bash
systemctl enable NetworkManager
systemctl enable systemd-timesyncd
systemctl enable bluetooth
systemctl enable cups.socket          # starts cups on first print, not at boot
systemctl enable power-profiles-daemon
systemctl enable reflector.timer
systemctl enable btrfs-scrub@-.timer  # monthly scrub of the root filesystem
systemctl disable NetworkManager-wait-online.service
```

PipeWire needs no enabling: its user units are enabled globally by the package.

### Create user
```bash
useradd -mG wheel <username>
passwd <username>
```

Uncomment `%wheel ALL=(ALL:ALL) ALL` via: `EDITOR=vim visudo`

### Reboot
```bash
exit
umount -R /mnt
reboot
```

---

## 3. Yay

```bash
git clone https://aur.archlinux.org/yay-bin
cd yay-bin
makepkg -si
```

(`yay-bin` skips compiling Go; use `yay` if you prefer building it.)

---

## 4. Snapper

### Create the config
`snapper create-config` makes its own nested `.snapshots` subvolume inside `@`. Swap it for `@snapshots`:
```bash
sudo umount /.snapshots
sudo rmdir /.snapshots
sudo snapper -c root create-config /
sudo btrfs subvolume delete /.snapshots
sudo mkdir /.snapshots
sudo mount -a
sudo chmod 750 /.snapshots
```

### Configure `/etc/snapper/configs/root`
```
ALLOW_USERS="<username>"

NUMBER_LIMIT="20"
NUMBER_LIMIT_IMPORTANT="10"

TIMELINE_MIN_AGE="3600"
TIMELINE_LIMIT_HOURLY="5"
TIMELINE_LIMIT_DAILY="7"
TIMELINE_LIMIT_WEEKLY="0"
TIMELINE_LIMIT_MONTHLY="0"
TIMELINE_LIMIT_QUARTERLY="0"
TIMELINE_LIMIT_YEARLY="0"
```

```bash
sudo systemctl enable --now snapper-timeline.timer
sudo systemctl enable --now snapper-cleanup.timer
sudo systemctl enable --now grub-btrfsd    # adds snapshots to the GRUB menu as they appear
yay -S btrfs-assistant                     # GUI: browse, diff and restore snapshots
```

`snap-pac` (installed earlier) takes a pre/post snapshot around every pacman transaction.

> Snapshots are not backups: `/home` isn't snapshotted, and OneDrive only syncs. Back up home
> separately (e.g. restic or borg to an external disk).

### Boot backup pacman hook
The kernel lives on the ESP, outside the snapshots. This hook copies `/boot` into `/.bootbackup`
(inside `@`) after every kernel change, so each snapshot carries the matching kernel.

Create `/etc/pacman.d/hooks/95-bootbackup.hook`:
```ini
[Trigger]
Operation = Upgrade
Operation = Install
Operation = Remove
Type = Path
Target = usr/lib/modules/*/vmlinuz

[Action]
Depends = rsync
Description = Backing up /boot...
When = PostTransaction
Exec = /usr/bin/rsync -a --delete /boot /.bootbackup
```

- `Target = boot/*` (the old version) never fires for kernel updates: no package installs the kernel
  into `/boot` any more, mkinitcpio copies it there.
- `95-` + `PostTransaction` runs after `90-mkinitcpio-install` and before `zz-snap-pac-post`, so the
  post snapshot gets the new kernel.

### Rolling back
Don't use `snapper rollback`: it expects openSUSE's layout, not this one.

**If the kernel hasn't changed since the snapshot:** pick the snapshot in GRUB's "Arch Linux snapshots"
submenu, check things work, then restore it permanently with btrfs-assistant (Restore tab).

**Otherwise (or if nothing boots), from the Arch ISO:**
```bash
mount -o subvolid=5 /dev/<root> /mnt
mv /mnt/@ /mnt/@broken
btrfs subvolume snapshot /mnt/@snapshots/<N>/snapshot /mnt/@

# put back the kernel that matches the snapshot
mkdir /efi && mount /dev/<efi> /efi
rsync -a --delete /mnt/@/.bootbackup/boot/ /efi/
reboot
```

Once the system is fine, delete `@broken` (delete any subvolumes nested in it first, e.g.
`var/lib/portables`, `var/lib/machines`).

---

## 5. Packages

```bash
sudo pacman -S \
  xorg-server xorg-xinit xf86-input-libinput \
  i3-wm \
  firefox \
  kitty \
  openssh \
  zsh zsh-syntax-highlighting \
  blueman \
  pavucontrol \
  unzip zip 7zip \
  cmake ninja \
  maim xdotool xclip \
  fzf fd \
  noto-fonts noto-fonts-emoji noto-fonts-extra noto-fonts-cjk \
  ttf-jetbrains-mono-nerd otf-latin-modern \
  feh \
  picom \
  python \
  fnm \
  polybar \
  python-pynvim \
  ripgrep \
  gimp libreoffice \
  zathura texlive biber texlive-langchinese zathura-pdf-mupdf \
  thunar \
  wget \
  tmux \
  htop \
  inetutils usbutils \
  redshift \
  rnote \
  fcitx5-im fcitx5-chinese-addons \
  docker \
  libxcrypt-compat \
  screen \
  vlc vlc-plugin-ffmpeg \
  obs-studio
```

---

## 6. Configuration

### File structure
```
~
├── Downloads/
├── dev/
│   ├── projs/
│   ├── temp/
│   ├── tools/
│   └── containers/
├── Pictures/
│   └── Screenshots/
└── OneDrive/
```

### Dotfiles
Clone dotfiles to replace `.config`, then run `link.sh` to set up symlinks (`~/.zshenv`,
`~/.xinitrc`, `~/.themes`).

### Machine-specific adjustments
- `~/.config/x11/Xresources`: the desktop uses `Xft.dpi: 144`. A 14" 1080p panel wants roughly `96`–`120`
- Polybar: font sizes for text and rounded edges; battery/adapter names for the battery module
  (`ls /sys/class/power_supply`)
- Wallpaper: default path `~/.config/wallpapers/chill.png`. Update the path in the i3 config if different

### Touchpad
Create `/etc/X11/xorg.conf.d/30-touchpad.conf`:
```
Section "InputClass"
    Identifier "touchpad"
    MatchIsTouchpad "on"
    Driver "libinput"
    Option "Tapping" "on"
    Option "NaturalScrolling" "true"
    Option "DisableWhileTyping" "on"
EndSection
```

### Start X
Log in on tty1 and run `startx` (uses `~/.xinitrc` → `x11/xinitrc` → `exec i3`).

Optional, to start X automatically after logging in on tty1, create `~/.config/zsh/.zprofile`:
```bash
[[ -z $DISPLAY && $XDG_VTNR -eq 1 ]] && exec startx
```

---

## 7. Laptop

### CPU power management
```bash
cat /sys/devices/system/cpu/amd_pstate/status   # want "active"
powerprofilesctl                                # list / switch profiles
```
If `amd_pstate` isn't active, CPPC is probably off in the BIOS.

### Firmware updates
```bash
fwupdmgr refresh
fwupdmgr get-updates
fwupdmgr update
```

### Suspend / hibernate
- Closing the lid suspends by default (logind).
- Test hibernation: `systemctl hibernate`. It needs the swapfile to be at least about the size of RAM in use.
- Optional, suspend then hibernate after a while on lid close. In `/etc/systemd/logind.conf`, set
  `HandleLidSwitch=suspend-then-hibernate`, and in `/etc/systemd/sleep.conf`, set `HibernateDelaySec=2h`.

### Brightness keys
`brightnessctl set 5%+` / `brightnessctl set 5%-`. Bind them to `XF86MonBrightnessUp/Down` in the i3 config.

---

## JavaScript / Node

```bash
fnm use lts/latest
fnm default lts/latest
npm install -g yarn
```

### Configuration
- Add `eval "$(fnm env --use-on-cd)"` (Currently done already in `zsh/languages.zsh`)
- Set npm config location: `$NPM_CONFIG_USERCONFIG`
- In the `.npmrc` file, configure `prefix` and `cache`

---

## Neovim
Just build from source, less painful that way
```bash
git clone https://github.com/neovim/neovim
cd neovim
make CMAKE_BUILD_TYPE=RelWithDebInfo
sudo make install
```

---

## Shell

### Set zsh as default
```bash
chsh -s $(which zsh)
```

---

##  Wallpaper & Lock

### Wallpaper
Add wallpaper to `~/.config/wallpaper/` and update the path in your i3 config (`feh` is used).

### Lock screen
```bash
sudo pacman -S xss-lock
yay -S betterlockscreen
betterlockscreen -u ~/.config/wallpaper/<image>
```

> Ensure the `betterlockscreen` systemd service is not enabled: it will conflict with `xss-lock`.

---

## SSH & GitHub

```bash
ssh-keygen -t ed25519 -C "your_email@example.com"
```

### Enable ssh-agent
```bash
systemctl --user enable --now ssh-agent
```

Create `~/.ssh/config`:
```
Host *
    AddKeysToAgent yes
    IdentityFile <path_to_private_key>
```

Alternatively, add to shell config (lazy option):
```bash
eval "$(ssh-agent -s)" &> /dev/null
ssh-add -q ~/path/to/key
```

Test: `ssh -T git@github.com`

---

## OCaml

```bash
sudo pacman -S opam
opam init -y
```

> Configure opam root location with `$OPAMROOT` **before** running `opam init`.

---

## Rust
```bash
curl --proto '=https' --tlsv1.2 https://sh.rustup.rs -sSf | sh
```

> Configure `$RUSTUP_HOME` and `CARGO_HOME` to `~/.local/share` first.

### Lsp setup
Install rust-analyzer via mason, then to add clippy: `rustup component add clippy` and then configure rust-analyzer

---

## Vivado (via Distrobox)

```bash
sudo pacman -S distrobox podman
distrobox create --name vivado --image ubuntu:24.04
distrobox enter vivado
```

> Keep the container name `vivado` to match the zsh config at `~/.config/zsh/containers/vivado`.

---

## OneDrive

```bash
yay -S onedrive-abraunegg
onedrive --sync --single-directory="SharedDrive"
```
Still problematic

---

## Tmux

Clone TPM into your dev folder:
```bash
git clone https://github.com/tmux-plugins/tpm ~/dev/tools/tpm
```

Update the TPM path in `~/.config/tmux/tmux.conf` to match where you cloned it.

Start tmux, then press `<prefix>` followed by `Shift+I` to install plugins.

---

## Docker

```bash
sudo systemctl enable docker.socket   # starts docker on first use instead of at boot (~1s saved)
sudo usermod -aG docker $USER
```

> Log out and back in for the group change to take effect.

---

## Pdf editing
```bash
docker run -d \
    -p 8080:8080 --name pdf \
    docker.stirlingpdf.com/stirlingtools/stirling-pdf
```

---

## XP Pen / Drawing Tablet

```bash
sudo pacman -S rnote
yay -S xp-pen-tablet
sudo usermod -aG input $USER
sudo modprobe uinput
echo 'KERNEL=="uinput", MODE="0660", GROUP="input", OPTIONS+="static_node=uinput"' \
  | sudo tee /etc/udev/rules.d/99-uinput.rules
reboot
```

---

## Chinese Input (fcitx5)

After installing `fcitx5-im` and `fcitx5-chinese-addons` (done in packages step), add to `.zshenv`:

```bash
export GTK_IM_MODULE=fcitx
export QT_IM_MODULE=fcitx
export XMODIFIERS=@im=fcitx
```

Start fcitx5 from your i3 config

Open fcitx5-configtools and add pinyin input method

---

## Redshift

```bash
cp /usr/share/doc/redshift/redshift.conf.example ~/.config/redshift.conf
```

Edit `~/.config/redshift.conf` and set your latitude/longitude.

---

## Boot time

Already applied above: GRUB timeout 1s, no `NetworkManager-wait-online`, `docker.socket` and
`cups.socket` instead of services, BIOS fast boot. To see what's left:
```bash
systemd-analyze                  # firmware / loader / kernel / initrd / userspace split
systemd-analyze blame | head
systemd-analyze critical-chain
```
A large "firmware" number is a BIOS issue, not Linux.

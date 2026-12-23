#!/usr/bin/env bash
# ==============================================================================
# init_setup — Unified, Idempotent, Multi-Distro Interactive Installer
# ==============================================================================
# Consolidates all install_* scripts in this repository into a single
# distro-aware, idempotent interactive installer.
#
# Supported platforms / distros (auto-detected):
#   - Debian / Ubuntu / Kali / derivatives (apt)
#   - Arch / CachyOS / Omarchy / EndeavourOS / Manjaro (pacman + paru/yay)
#   - Fedora Atomic (Silverblue / Kinoite / Sway Atomic / Bazzite) (rpm-ostree + flatpak)
#   - Fedora / RHEL / Rocky / Alma (dnf + flatpak)
#   - NixOS (nix / live ISO installer)
#   - Termux on Android (pkg)
#
# Usage:
#   ./install.sh                  # Launch interactive menu
#   ./install.sh --status         # Show detected system & installed tools
#   ./install.sh --list           # List available modules / presets
#   ./install.sh --run <func>     # Run a specific module non-interactively
#   ./install.sh --dry-run        # Preview actions where supported
#   ./install.sh --help           # Show help
# ==============================================================================

set -euo pipefail

# ==============================================================================
# 1. GLOBAL CONFIGURATION & STYLING
# ==============================================================================
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" &>/dev/null && pwd)"
REPO_URL="https://github.com/juancra264/init_setup.git"
REPO_DIR="${SCRIPT_DIR}"
if [[ ! -d "${REPO_DIR}/config" && -d "${HOME}/init_setup/config" ]]; then
  REPO_DIR="${HOME}/init_setup"
fi

TARGET_USER="${SUDO_USER:-${USER:-$(id -un)}}"
TARGET_HOME="$(getent passwd "${TARGET_USER}" 2>/dev/null | cut -d: -f6 || echo "${HOME}")"
TIMEZONE="${TIMEZONE:-America/Chicago}"
GIT_NAME="${GIT_NAME:-juancra264}"
GIT_EMAIL="${GIT_EMAIL:-juancra264@gmail.com}"
GIT_USERNAME="${GIT_USERNAME:-juancra264}"

DRY_RUN=false
APT_UPDATED=false
OSTREE_NEEDS_REBOOT=false

# Safe ANSI colors (works even without TERM/tput)
if [[ -t 1 ]] && command -v tput &>/dev/null && [[ "$(tput colors 2>/dev/null || echo 0)" -ge 8 ]]; then
  RED="$(tput setaf 1)"
  GREEN="$(tput setaf 2)"
  YELLOW="$(tput setaf 3)"
  BLUE="$(tput setaf 4)"
  MAGENTA="$(tput setaf 5)"
  CYAN="$(tput setaf 6)"
  BOLD="$(tput bold)"
  DIM="$(tput dim 2>/dev/null || true)"
  RESET="$(tput sgr0)"
else
  RED="" GREEN="" YELLOW="" BLUE="" MAGENTA="" CYAN="" BOLD="" DIM="" RESET=""
fi

# System detection variables (populated by detect_system)
OS_TYPE=""
ARCH_RAW=""
ARCH=""
DISTRO_ID="unknown"
DISTRO_NAME="Unknown Linux"
DISTRO_VERSION=""
DISTRO_CODENAME=""
DISTRO_FAMILY="unknown"   # debian | arch | fedora-atomic | fedora | nixos | termux | unknown
DISTRO_FLAVOR=""          # debian | ubuntu | kali | cachyos | omarchy | arch | atomic | ...
PKG_MANAGER="unknown"     # apt | pacman | rpm-ostree | dnf | nix | pkg
AUR_HELPER=""             # paru | yay | ""
HAS_SYSTEMD=false
DESKTOP_ENV="headless"

# ==============================================================================
# 2. LOGGING & UI HELPERS
# ==============================================================================
log_info()    { printf '%s[INFO]%s %s\n' "${CYAN}" "${RESET}" "$*"; }
log_ok()      { printf '%s[ OK ]%s %s\n' "${GREEN}" "${RESET}" "$*"; }
log_skip()    { printf '%s[SKIP]%s %s\n' "${DIM}" "${RESET}" "$*"; }
log_warn()    { printf '%s[WARN]%s %s\n' "${YELLOW}" "${RESET}" "$*"; }
log_err()     { printf '%s[ERR ]%s %s\n' "${RED}" "${RESET}" "$*" >&2; }

section_banner() {
  printf '\n%s======================================================================%s\n' "${BLUE}${BOLD}" "${RESET}"
  printf '%s  %s%s\n' "${BLUE}${BOLD}" "$*" "${RESET}"
  printf '%s======================================================================%s\n' "${BLUE}${BOLD}" "${RESET}"
}

confirm() {
  local prompt="${1:-Continue?}"
  local default="${2:-N}"
  local hint="[y/N]"
  if [[ "${default^^}" == "Y" ]]; then
    hint="[Y/n]"
  fi
  local reply=""
  read -r -p "${YELLOW}${prompt} ${hint}: ${RESET}" reply || reply=""
  if [[ -z "${reply}" ]]; then
    [[ "${default^^}" == "Y" ]]
  else
    [[ "${reply}" =~ ^[Yy]$ ]]
  fi
}

pause_prompt() {
  printf '\n'
  read -r -p "${DIM}Press Enter to continue...${RESET}" _ || true
}

command_exists() {
  command -v "$1" &>/dev/null
}

# ==============================================================================
# 3. SYSTEM & DISTRO AUTODETECTION
# ==============================================================================
detect_system() {
  OS_TYPE="$(uname -s | tr '[:upper:]' '[:lower:]')"
  ARCH_RAW="$(uname -m)"
  case "${ARCH_RAW}" in
    x86_64|amd64)  ARCH="amd64" ;;
    aarch64|arm64) ARCH="arm64" ;;
    armv7*|armhf)  ARCH="armv7" ;;
    i?86|x86)      ARCH="386" ;;
    *)             ARCH="${ARCH_RAW}" ;;
  esac

  # Check systemd
  if [[ -d /run/systemd/system ]] && command_exists systemctl; then
    HAS_SYSTEMD=true
  fi

  # Detect desktop environment
  if [[ -n "${XDG_CURRENT_DESKTOP:-}" ]]; then
    DESKTOP_ENV="${XDG_CURRENT_DESKTOP}"
  elif [[ -n "${DESKTOP_SESSION:-}" ]]; then
    DESKTOP_ENV="${DESKTOP_SESSION}"
  elif [[ -n "${WAYLAND_DISPLAY:-}" || -n "${DISPLAY:-}" ]]; then
    DESKTOP_ENV="gui"
  else
    DESKTOP_ENV="headless"
  fi

  # Termux detection first
  if [[ -n "${TERMUX_VERSION:-}" || -d "/data/data/com.termux/files/usr" ]]; then
    DISTRO_ID="termux"
    DISTRO_NAME="Termux (Android)"
    DISTRO_VERSION="${TERMUX_VERSION:-unknown}"
    DISTRO_FAMILY="termux"
    DISTRO_FLAVOR="termux"
    PKG_MANAGER="pkg"
    return 0
  fi

  # Linux /etc/os-release detection
  if [[ -f /etc/os-release ]]; then
    # shellcheck disable=SC1091
    . /etc/os-release
    DISTRO_ID="${ID:-unknown}"
    DISTRO_NAME="${PRETTY_NAME:-${NAME:-$DISTRO_ID}}"
    DISTRO_VERSION="${VERSION_ID:-}"
    DISTRO_CODENAME="${VERSION_CODENAME:-${UBUNTU_CODENAME:-}}"
    local id_like="${ID_LIKE:-}"
    local variant_id="${VARIANT_ID:-}"

    # Fedora Atomic / OSTree variants
    if [[ -f /run/ostree-booted ]] || command_exists rpm-ostree; then
      DISTRO_FAMILY="fedora-atomic"
      DISTRO_FLAVOR="${variant_id:-atomic}"
      PKG_MANAGER="rpm-ostree"
    elif [[ "${DISTRO_ID}" == "nixos" ]]; then
      DISTRO_FAMILY="nixos"
      DISTRO_FLAVOR="nixos"
      PKG_MANAGER="nix"
    elif [[ "${DISTRO_ID}" =~ ^(debian|ubuntu|kali|linuxmint|pop|raspbian|elementary|zorin)$ ]] || [[ "${id_like}" == *"debian"* || "${id_like}" == *"ubuntu"* ]]; then
      DISTRO_FAMILY="debian"
      DISTRO_FLAVOR="${DISTRO_ID}"
      PKG_MANAGER="apt"
      if [[ -z "${DISTRO_CODENAME}" ]] && command_exists lsb_release; then
        DISTRO_CODENAME="$(lsb_release -cs 2>/dev/null || true)"
      fi
    elif [[ "${DISTRO_ID}" =~ ^(arch|cachyos|omarchy|endeavouros|manjaro|garuda|arcolinux)$ ]] || [[ "${id_like}" == *"arch"* ]]; then
      DISTRO_FAMILY="arch"
      DISTRO_FLAVOR="${DISTRO_ID}"
      PKG_MANAGER="pacman"
      if command_exists paru; then
        AUR_HELPER="paru"
      elif command_exists yay; then
        AUR_HELPER="yay"
      fi
    elif [[ "${DISTRO_ID}" =~ ^(fedora|rhel|centos|rocky|almalinux|nobara)$ ]] || [[ "${id_like}" == *"fedora"* || "${id_like}" == *"rhel"* ]]; then
      DISTRO_FAMILY="fedora"
      DISTRO_FLAVOR="${DISTRO_ID}"
      PKG_MANAGER="dnf"
    fi
  fi
}

# ==============================================================================
# 4. IDEMPOTENCY PRIMITIVES
# ==============================================================================
run_cmd() {
  if [[ "${DRY_RUN}" == "true" ]]; then
    log_info "[dry-run] $*"
    return 0
  fi
  "$@"
}

run_sudo() {
  if [[ "${DISTRO_FAMILY}" == "termux" ]]; then
    run_cmd "$@"
  elif [[ "${EUID}" -eq 0 ]]; then
    run_cmd "$@"
  elif command_exists sudo; then
    run_cmd sudo "$@"
  else
    log_err "Root privileges or 'sudo' required to run: $*"
    return 1
  fi
}

require_distro() {
  local allowed="$1"
  if [[ ",${allowed}," != *",${DISTRO_FAMILY},"* ]]; then
    log_warn "This module targets [${allowed}], but detected distro family is '${DISTRO_FAMILY}' (${DISTRO_NAME})."
    return 1
  fi
  return 0
}

pkg_installed() {
  local pkg="$1"
  case "${PKG_MANAGER}" in
    apt)        dpkg-query -W -f='${Status}' "${pkg}" 2>/dev/null | grep -q "install ok installed" ;;
    pacman)     pacman -Q "${pkg}" &>/dev/null ;;
    rpm-ostree|dnf) rpm -q "${pkg}" &>/dev/null ;;
    pkg)        dpkg-query -W -f='${Status}' "${pkg}" 2>/dev/null | grep -q "install ok installed" ;;
    *)          return 1 ;;
  esac
}

apt_update_once() {
  if [[ "${APT_UPDATED}" == "false" ]]; then
    log_info "Updating APT package index..."
    run_sudo env DEBIAN_FRONTEND=noninteractive apt-get update -y
    APT_UPDATED=true
  fi
}

# Idempotent multi-distro package installer: installs only missing packages
pkg_install() {
  local missing=()
  local pkg
  for pkg in "$@"; do
    [[ -z "${pkg}" ]] && continue
    if pkg_installed "${pkg}"; then
      log_skip "Package already installed: ${pkg}"
    else
      missing+=("${pkg}")
    fi
  done

  if [[ ${#missing[@]} -eq 0 ]]; then
    log_ok "All requested packages are already installed."
    return 0
  fi

  log_info "Installing missing packages (${PKG_MANAGER}): ${missing[*]}"
  case "${PKG_MANAGER}" in
    apt)
      apt_update_once
      run_sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y "${missing[@]}"
      ;;
    pacman)
      run_sudo pacman -S --needed --noconfirm "${missing[@]}"
      ;;
    rpm-ostree)
      run_sudo rpm-ostree install --idempotent -y "${missing[@]}"
      OSTREE_NEEDS_REBOOT=true
      log_warn "Fedora Atomic: rpm-ostree layered packages require a reboot to take full effect."
      ;;
    dnf)
      run_sudo dnf install -y "${missing[@]}"
      ;;
    pkg)
      run_cmd pkg install -y "${missing[@]}"
      ;;
    *)
      log_err "Unsupported package manager: ${PKG_MANAGER}"
      return 1
      ;;
  esac
}

# Install AUR packages idempotently on Arch/CachyOS
ensure_aur_helper() {
  if [[ -n "${AUR_HELPER}" ]]; then
    return 0
  fi
  if command_exists paru; then
    AUR_HELPER="paru"
    return 0
  elif command_exists yay; then
    AUR_HELPER="yay"
    return 0
  fi

  log_info "No AUR helper found. Installing 'yay'..."
  pkg_install base-devel git
  local tmp_dir
  tmp_dir="$(mktemp -d)"
  (
    cd "${tmp_dir}"
    git clone https://aur.archlinux.org/yay.git
    cd yay
    makepkg -si --noconfirm
  )
  rm -rf "${tmp_dir}"
  AUR_HELPER="yay"
  log_ok "AUR helper 'yay' installed."
}

aur_install() {
  require_distro "arch" || return 1
  ensure_aur_helper
  local missing=()
  local pkg
  for pkg in "$@"; do
    if pkg_installed "${pkg}"; then
      log_skip "AUR package already installed: ${pkg}"
    else
      missing+=("${pkg}")
    fi
  done
  if [[ ${#missing[@]} -eq 0 ]]; then
    log_ok "All requested AUR packages are already installed."
    return 0
  fi
  log_info "Installing AUR packages via ${AUR_HELPER}: ${missing[*]}"
  run_cmd "${AUR_HELPER}" -S --needed --noconfirm "${missing[@]}"
}

# Idempotent Flatpak installer
flatpak_install() {
  if ! command_exists flatpak; then
    log_warn "flatpak is not installed. Attempting to install flatpak..."
    pkg_install flatpak || return 1
  fi
  run_cmd flatpak remote-add --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo
  local app
  for app in "$@"; do
    if flatpak info "${app}" &>/dev/null; then
      log_skip "Flatpak already installed: ${app}"
    else
      log_info "Installing Flatpak: ${app}"
      run_cmd flatpak install flathub "${app}" -y --noninteractive
    fi
  done
}

# Idempotent Snap installer
snap_install() {
  if ! command_exists snap; then
    log_info "Installing snapd..."
    if [[ "${DISTRO_FAMILY}" == "debian" ]]; then
      pkg_install snapd
    elif [[ "${DISTRO_FAMILY}" == "arch" ]]; then
      aur_install snapd
      ensure_service_enabled snapd.socket
    else
      log_warn "snapd installation not automated for ${DISTRO_FAMILY}."
      return 1
    fi
  fi
  local pkg="$1"
  local extra_flag="${2:-}"
  if snap list "${pkg}" &>/dev/null; then
    log_skip "Snap already installed: ${pkg}"
  else
    log_info "Installing Snap: ${pkg} ${extra_flag}"
    if [[ -n "${extra_flag}" ]]; then
      run_sudo snap install "${pkg}" "${extra_flag}"
    else
      run_sudo snap install "${pkg}"
    fi
  fi
}

# Idempotently ensure a line exists in a file
ensure_line_in_file() {
  local line="$1"
  local file="$2"
  local use_sudo="${3:-false}"
  if [[ -f "${file}" ]] && grep -qxF "${line}" "${file}" 2>/dev/null; then
    log_skip "Line already present in ${file}"
    return 0
  fi
  if [[ "${DRY_RUN}" == "true" ]]; then
    log_info "[dry-run] Append to ${file}: ${line}"
    return 0
  fi
  if [[ "${use_sudo}" == "true" ]]; then
    printf '%s\n' "${line}" | run_sudo tee -a "${file}" >/dev/null
  else
    mkdir -p "$(dirname "${file}")"
    printf '%s\n' "${line}" >> "${file}"
  fi
  log_ok "Added line to ${file}"
}

# Idempotently write a file only if content changed (reads stdin).
# Returns 0 if updated, 10 if unchanged.
ensure_file_from_stdin() {
  local dest="$1"
  local mode="${2:-0644}"
  local owner="${3:-}"
  local use_sudo="${4:-true}"

  local tmp_file
  tmp_file="$(mktemp)"
  cat > "${tmp_file}"

  if [[ -f "${dest}" ]] && cmp -s "${tmp_file}" "${dest}"; then
    rm -f "${tmp_file}"
    log_skip "File already up to date: ${dest}"
    return 0
  fi

  if [[ "${DRY_RUN}" == "true" ]]; then
    rm -f "${tmp_file}"
    log_info "[dry-run] Would write ${dest} (mode ${mode})"
    return 0
  fi

  if [[ "${use_sudo}" == "true" ]]; then
    run_sudo mkdir -p "$(dirname "${dest}")"
    run_sudo install -m "${mode}" "${tmp_file}" "${dest}"
    if [[ -n "${owner}" ]]; then
      run_sudo chown "${owner}" "${dest}"
    fi
  else
    mkdir -p "$(dirname "${dest}")"
    install -m "${mode}" "${tmp_file}" "${dest}"
  fi
  rm -f "${tmp_file}"
  log_ok "Updated ${dest}"
}

# Idempotent symlink creation (backs up regular files before replacing)
ensure_symlink() {
  local src="$1"
  local dst="$2"
  if [[ ! -e "${src}" ]]; then
    log_warn "Symlink source does not exist: ${src}"
    return 1
  fi
  if [[ -L "${dst}" && "$(readlink -f "${dst}")" == "$(readlink -f "${src}")" ]]; then
    log_skip "Symlink already points to target: ${dst} -> ${src}"
    return 0
  fi
  if [[ "${DRY_RUN}" == "true" ]]; then
    log_info "[dry-run] ln -s ${src} ${dst}"
    return 0
  fi
  mkdir -p "$(dirname "${dst}")"
  if [[ -e "${dst}" && ! -L "${dst}" ]]; then
    local backup="${dst}.bak.$(date +%Y%m%d_%H%M%S)"
    mv "${dst}" "${backup}"
    log_info "Backed up existing ${dst} -> ${backup}"
  fi
  ln -sfn "${src}" "${dst}"
  log_ok "Linked ${dst} -> ${src}"
}

# Idempotent git clone / pull
ensure_git_repo() {
  local url="$1"
  local dest="$2"
  shift 2
  if [[ -d "${dest}/.git" ]]; then
    log_info "Updating existing git repo: ${dest}"
    run_cmd git -C "${dest}" pull --ff-only || log_warn "Could not fast-forward ${dest}; leaving as-is."
  elif [[ -d "${dest}" ]]; then
    log_skip "Directory exists (non-git): ${dest}"
  else
    log_info "Cloning ${url} -> ${dest}"
    run_cmd git clone "$@" "${url}" "${dest}"
  fi
}

# Idempotent systemd service enable & start
ensure_service_enabled() {
  local svc="$1"
  if [[ "${HAS_SYSTEMD}" != "true" ]]; then
    log_skip "systemd not active; skipping service ${svc}"
    return 0
  fi
  if systemctl is-enabled --quiet "${svc}" 2>/dev/null && systemctl is-active --quiet "${svc}" 2>/dev/null; then
    log_skip "Service already enabled and active: ${svc}"
    return 0
  fi
  run_sudo systemctl enable --now "${svc}"
  log_ok "Service enabled and started: ${svc}"
}

# Idempotent user creation
ensure_user() {
  local username="$1"
  local home_dir="$2"
  local shell_path="$3"
  local is_system="${4:-false}"
  if id "${username}" &>/dev/null; then
    log_skip "User already exists: ${username}"
    return 0
  fi
  log_info "Creating user: ${username}"
  if [[ "${is_system}" == "true" ]]; then
    run_sudo useradd --system --create-home --home-dir "${home_dir}" --shell "${shell_path}" "${username}"
  else
    run_sudo useradd -m -d "${home_dir}" -s "${shell_path}" "${username}"
  fi
  log_ok "User created: ${username}"
}

# Idempotent group membership
ensure_user_in_group() {
  local username="$1"
  local groupname="$2"
  if ! getent group "${groupname}" &>/dev/null; then
    log_info "Creating group: ${groupname}"
    run_sudo groupadd "${groupname}"
  fi
  if id -nG "${username}" 2>/dev/null | grep -qw "${groupname}"; then
    log_skip "User '${username}' already in group '${groupname}'"
  else
    run_sudo usermod -aG "${groupname}" "${username}"
    log_ok "Added '${username}' to group '${groupname}' (re-login to take effect)"
  fi
}

# Idempotent root/user crontab entry
ensure_cron_job() {
  local job="$1"
  local use_sudo="${2:-true}"
  local current=""
  if [[ "${use_sudo}" == "true" ]]; then
    current="$(run_sudo crontab -l 2>/dev/null || true)"
  else
    current="$(crontab -l 2>/dev/null || true)"
  fi
  if printf '%s\n' "${current}" | grep -qxF "${job}"; then
    log_skip "Cron job already registered: ${job}"
    return 0
  fi
  if [[ "${DRY_RUN}" == "true" ]]; then
    log_info "[dry-run] Add cron job: ${job}"
    return 0
  fi
  if [[ "${use_sudo}" == "true" ]]; then
    ( printf '%s\n%s\n' "${current}" "${job}" | sed '/^$/d' ) | run_sudo crontab -
  else
    ( printf '%s\n%s\n' "${current}" "${job}" | sed '/^$/d' ) | crontab -
  fi
  log_ok "Added cron job: ${job}"
}

# Idempotent APT repo setup (Debian/Ubuntu)
ensure_apt_repo() {
  local list_name="$1"
  local key_url="$2"
  local keyring_path="$3"
  local repo_line="$4"
  local dearmor="${5:-true}"
  local list_path="/etc/apt/sources.list.d/${list_name}.list"
  local changed=false

  if [[ ! -f "${keyring_path}" ]]; then
    run_sudo install -m 0755 -d "$(dirname "${keyring_path}")"
    if [[ "${dearmor}" == "true" ]]; then
      curl -fsSL "${key_url}" | run_sudo gpg --dearmor --yes -o "${keyring_path}"
    else
      run_sudo curl -fsSL "${key_url}" -o "${keyring_path}"
    fi
    run_sudo chmod 0644 "${keyring_path}"
    changed=true
    log_ok "Installed APT keyring: ${keyring_path}"
  else
    log_skip "APT keyring already exists: ${keyring_path}"
  fi

  if [[ ! -f "${list_path}" ]] || ! grep -qxF "${repo_line}" "${list_path}" 2>/dev/null; then
    printf '%s\n' "${repo_line}" | run_sudo tee "${list_path}" >/dev/null
    changed=true
    log_ok "Configured APT source: ${list_path}"
  else
    log_skip "APT source already configured: ${list_path}"
  fi

  if [[ "${changed}" == "true" ]]; then
    APT_UPDATED=false
    apt_update_once
  fi
}

# Ensure repo dotfiles exist locally (useful if script is run via curl)
ensure_repo_checkout() {
  if [[ -d "${REPO_DIR}/config" ]]; then
    return 0
  fi
  log_info "Local config directory not found; cloning init_setup to ${TARGET_HOME}/init_setup..."
  ensure_git_repo "${REPO_URL}" "${TARGET_HOME}/init_setup"
  REPO_DIR="${TARGET_HOME}/init_setup"
}

# ==============================================================================
# 5. CATEGORY 1: SYSTEM BASE & PROFILES
# ==============================================================================
mod_system_upgrade() {
  section_banner "Full System Upgrade (${DISTRO_NAME})"
  case "${DISTRO_FAMILY}" in
    debian)
      run_sudo env DEBIAN_FRONTEND=noninteractive apt-get update -y
      APT_UPDATED=true
      run_sudo env DEBIAN_FRONTEND=noninteractive apt-get upgrade -y
      run_sudo env DEBIAN_FRONTEND=noninteractive apt-get full-upgrade -y
      run_sudo env DEBIAN_FRONTEND=noninteractive apt-get autoremove -y
      ;;
    arch)
      if [[ -n "${AUR_HELPER}" ]]; then
        run_cmd "${AUR_HELPER}" -Syu --noconfirm
      else
        run_sudo pacman -Syu --noconfirm
      fi
      ;;
    fedora-atomic)
      run_sudo rpm-ostree upgrade
      OSTREE_NEEDS_REBOOT=true
      if command_exists flatpak; then
        run_cmd flatpak update -y --noninteractive
      fi
      ;;
    fedora)
      run_sudo dnf upgrade -y
      if command_exists flatpak; then
        run_cmd flatpak update -y --noninteractive
      fi
      ;;
    termux)
      run_cmd pkg update -y
      run_cmd pkg upgrade -y
      ;;
    nixos)
      log_info "On NixOS, run 'sudo nixos-rebuild switch --upgrade' or update your flake."
      ;;
    *)
      log_warn "Unsupported distro family for upgrade: ${DISTRO_FAMILY}"
      ;;
  esac
  log_ok "System upgrade step finished."
}

mod_pacman_cleankeys() {
  section_banner "Clean & Refresh Pacman Keys (Arch / CachyOS)"
  require_distro "arch" || return 0
  run_sudo pacman-key --refresh-keys || true
  run_sudo rm -rf /etc/pacman.d/gnupg
  run_sudo pacman-key --init
  if [[ "${DISTRO_FLAVOR}" == "cachyos" ]]; then
    run_sudo pacman-key --populate archlinux cachyos
  else
    run_sudo pacman-key --populate archlinux
  fi
  run_sudo pacman -Sc --noconfirm
  run_sudo pacman -Syyu --noconfirm
  log_ok "Pacman keys refreshed."
}

mod_minimal_server_bootstrap() {
  section_banner "Minimal Server Bootstrap (Locale, User, Base Tools, SSH, Timezone)"
  mod_system_upgrade

  case "${DISTRO_FAMILY}" in
    debian)
      pkg_install sudo curl wget vim nano htop mtr qemu-guest-agent \
        openssh-server bash-completion net-tools dnsutils ca-certificates \
        cloud-init locales
      # Idempotent locale en_US.UTF-8
      if ! locale -a 2>/dev/null | grep -iqE 'en_US\.utf-?8'; then
        run_sudo sed -i '/en_US.UTF-8 UTF-8/s/^# //g' /etc/locale.gen
        run_sudo locale-gen en_US.UTF-8
        run_sudo update-locale LANG=en_US.UTF-8 LC_ALL=en_US.UTF-8
        log_ok "Configured locale en_US.UTF-8"
      else
        log_skip "Locale en_US.UTF-8 already generated"
      fi
      # Ensure jcramirez user + sudo
      ensure_user "jcramirez" "/home/jcramirez" "/bin/bash" "false"
      ensure_user_in_group "jcramirez" "sudo"
      ensure_service_enabled qemu-guest-agent
      ensure_service_enabled ssh.service
      ;;
    arch)
      pkg_install sudo curl wget vim nano htop mtr qemu-guest-agent \
        openssh bash-completion net-tools bind ca-certificates
      ensure_user "jcramirez" "/home/jcramirez" "/bin/bash" "false"
      ensure_user_in_group "jcramirez" "wheel"
      ensure_service_enabled qemu-guest-agent
      ensure_service_enabled sshd.service
      ;;
    fedora|fedora-atomic)
      pkg_install sudo curl wget vim-enhanced nano htop mtr qemu-guest-agent \
        openssh-server bash-completion net-tools bind-utils ca-certificates
      ensure_user "jcramirez" "/home/jcramirez" "/bin/bash" "false"
      ensure_user_in_group "jcramirez" "wheel"
      ensure_service_enabled qemu-guest-agent
      ensure_service_enabled sshd.service
      ;;
    *)
      log_warn "Minimal server bootstrap is not tailored for ${DISTRO_FAMILY}."
      ;;
  esac
  mod_timezone
  log_ok "Minimal server bootstrap complete."
}

mod_basic_packages() {
  section_banner "Core & Basic Packages (${DISTRO_NAME})"
  case "${DISTRO_FAMILY}" in
    debian)
      pkg_install sudo git vim neovim tmux python3 python3-pip tlp jq \
        util-linux-extra gcc make wget bat mosh eza \
        zsh zsh-syntax-highlighting zsh-autosuggestions \
        curl net-tools dnsutils traceroute nmap iperf3 speedtest-cli picocom \
        ncdu btop glances bmon htop filezilla ntpsec
      ensure_user_in_group "${TARGET_USER}" "dialout"
      ensure_service_enabled ntpsec.service
      if confirm "Also install qemu-guest-agent (for VMs)?" "N"; then
        pkg_install qemu-guest-agent
        ensure_service_enabled qemu-guest-agent
      fi
      if confirm "Also install wireshark?" "N"; then
        pkg_install wireshark
      fi
      ;;
    arch)
      pkg_install git vim neovim tmux python tlp jq \
        gcc make wget bat mosh eza fastfetch \
        zsh zsh-syntax-highlighting zsh-autosuggestions \
        curl net-tools bind traceroute nmap iperf3 speedtest-cli picocom \
        wireshark-qt openbsd-netcat mtr ipcalc \
        ncdu btop glances bmon htop filezilla
      ensure_user_in_group "${TARGET_USER}" "uucp"
      ;;
    fedora-atomic|fedora)
      pkg_install btop fastfetch gcc gparted make mosh vim-enhanced zsh \
        alacritty neovim git ripgrep fd-find ncdu foot speedtest-cli \
        zsh-syntax-highlighting zsh-autosuggestions tmux curl wget jq
      ;;
    termux)
      pkg_install termux-api libusb clang iperf3 dnsutils \
        git vim neovim tmux jq make wget bat mosh eza \
        zsh curl net-tools traceroute nmap speedtest-go picocom starship
      ;;
    *)
      log_warn "No basic package profile for ${DISTRO_FAMILY}."
      ;;
  esac
  log_ok "Basic packages complete."
}

mod_ssh_keys() {
  section_banner "SSH Key & Legacy Config Setup"
  local ssh_dir="${TARGET_HOME}/.ssh"
  local key_path="${ssh_dir}/juan_key"
  local ssh_cfg="${ssh_dir}/config"

  run_cmd mkdir -p "${ssh_dir}"
  run_cmd chmod 700 "${ssh_dir}"

  if [[ -f "${key_path}" ]]; then
    log_skip "SSH key already exists: ${key_path}"
  else
    log_info "Generating Ed25519 SSH key at ${key_path}..."
    run_cmd ssh-keygen -t ed25519 -a 100 -N "" -f "${key_path}" -C "${GIT_EMAIL}"
    run_cmd chmod 600 "${key_path}"
    run_cmd chmod 644 "${key_path}.pub"
    log_ok "Generated ${key_path}"
  fi

  # Idempotent SSH config block
  if [[ -f "${ssh_cfg}" ]] && grep -q "IdentityFile ~/.ssh/juan_key" "${ssh_cfg}"; then
    log_skip "SSH config block already present in ${ssh_cfg}"
  elif [[ "${DRY_RUN}" == "true" ]]; then
    log_info "[dry-run] Would append IdentityFile ~/.ssh/juan_key block to ${ssh_cfg}"
  else
    cat <<'EOF' >> "${ssh_cfg}"

Host *
    HostkeyAlgorithms +ssh-rsa
    KexAlgorithms +diffie-hellman-group14-sha1
    IdentityFile ~/.ssh/juan_key
EOF
    chmod 600 "${ssh_cfg}"
    log_ok "Updated ${ssh_cfg}"
  fi

  # Fedora legacy crypto policy for old network switches
  if [[ "${DISTRO_FAMILY}" == "fedora" || "${DISTRO_FAMILY}" == "fedora-atomic" ]] && command_exists update-crypto-policies; then
    if [[ "$(update-crypto-policies --show 2>/dev/null || true)" != "LEGACY" ]]; then
      if confirm "Set Fedora crypto policy to LEGACY (for older network switches)?" "N"; then
        run_sudo update-crypto-policies --set LEGACY
        log_ok "Crypto policy set to LEGACY."
      fi
    else
      log_skip "Crypto policy already set to LEGACY."
    fi
  fi
}

mod_timezone() {
  section_banner "Timezone Configuration (${TIMEZONE})"
  if [[ "${DISTRO_FAMILY}" == "termux" ]]; then
    log_skip "Timezone is managed by Android in Termux."
    return 0
  fi
  if command_exists timedatectl; then
    local current_tz
    current_tz="$(timedatectl show --property=Timezone --value 2>/dev/null || true)"
    if [[ "${current_tz}" == "${TIMEZONE}" ]]; then
      log_skip "Timezone already set to ${TIMEZONE}"
    else
      run_sudo timedatectl set-timezone "${TIMEZONE}"
      log_ok "Timezone set to ${TIMEZONE}"
    fi
  else
    log_warn "timedatectl not available; skipping timezone."
  fi
}

mod_debian_kernel7() {
  section_banner "Linux Kernel from Debian Trixie Backports"
  require_distro "debian" || return 0
  local list_file="/etc/apt/sources.list.d/trixie-backports.list"
  local repo_line="deb http://deb.debian.org/debian trixie-backports main contrib non-free non-free-firmware"
  if [[ ! -f "${list_file}" ]] || ! grep -qxF "${repo_line}" "${list_file}"; then
    printf '%s\n' "${repo_line}" | run_sudo tee "${list_file}" >/dev/null
    APT_UPDATED=false
  fi
  apt_update_once
  run_sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y -t trixie-backports linux-image-amd64 linux-headers-amd64
  run_sudo apt-get autoremove -y
  log_ok "Trixie backports kernel installed."
}

mod_nixos_disk_install() {
  section_banner "NixOS Live ISO Automated Disk Partition & Install"
  if ! command_exists nixos-install; then
    log_err "nixos-install not found. This module is ONLY for booting from a NixOS Live ISO."
    return 1
  fi
  if mountpoint -q /mnt 2>/dev/null && [[ -f /mnt/etc/nixos/configuration.nix ]]; then
    log_warn "/mnt is already mounted and /mnt/etc/nixos/configuration.nix exists."
    if ! confirm "Proceed anyway? (Selecting N aborts safely)" "N"; then
      return 0
    fi
  fi

  lsblk -d -o NAME,SIZE,MODEL
  local drive=""
  read -r -p "Target disk to WIPE (e.g., /dev/sda or /dev/nvme0n1): " drive
  if [[ -z "${drive}" || ! -b "${drive}" ]]; then
    log_err "Invalid block device: ${drive}"
    return 1
  fi

  log_warn "DANGER: This will COMPLETELY ERASE ${drive}!"
  local confirm_word=""
  read -r -p "Type 'WIPE ${drive}' to confirm: " confirm_word
  if [[ "${confirm_word}" != "WIPE ${drive}" ]]; then
    log_info "Aborted safely."
    return 0
  fi

  local part_prefix="${drive}"
  [[ "${drive}" =~ (nvme|mmcblk|loop) ]] && part_prefix="${drive}p"

  run_sudo sgdisk --zap-all "${drive}"
  run_sudo sgdisk -n 1:0:+512M -t 1:ef00 -c 1:boot "${drive}"
  run_sudo sgdisk -n 2:0:0 -t 2:8300 -c 2:nixos "${drive}"
  run_sudo mkfs.fat -F 32 -n boot "${part_prefix}1"
  run_sudo mkfs.ext4 -F -L nixos "${part_prefix}2"

  run_sudo mount /dev/disk/by-label/nixos /mnt
  run_sudo mkdir -p /mnt/boot
  run_sudo mount /dev/disk/by-label/boot /mnt/boot
  run_sudo nixos-generate-config --root /mnt
  run_sudo nixos-install --no-root-passwd
  log_ok "NixOS installation complete! Reboot when ready."
}

# ==============================================================================
# 6. CATEGORY 2: TERMINAL, SHELL & DOTFILES
# ==============================================================================
mod_terminal_shell() {
  section_banner "Terminal & Shell (Zsh, Oh My Zsh, Plugins, Starship, Nettools)"
  ensure_repo_checkout

  # Ensure zsh & git & curl
  pkg_install git curl zsh
  if [[ "${DISTRO_FAMILY}" == "debian" ]]; then
    pkg_install fonts-powerline kitty kitty-terminfo
  fi

  # Install Oh My Zsh (unattended, idempotent)
  if [[ ! -d "${TARGET_HOME}/.oh-my-zsh" ]]; then
    log_info "Installing Oh My Zsh..."
    RUNZSH=no CHSH=no KEEP_ZSHRC=yes sh -c \
      "$(curl -fsSL https://raw.githubusercontent.com/ohmyzsh/ohmyzsh/master/tools/install.sh)"
  else
    log_skip "Oh My Zsh already installed."
  fi

  # Zsh plugins
  local zsh_custom="${ZSH_CUSTOM:-${TARGET_HOME}/.oh-my-zsh/custom}"
  ensure_git_repo "https://github.com/zsh-users/zsh-syntax-highlighting.git" \
    "${zsh_custom}/plugins/zsh-syntax-highlighting"
  ensure_git_repo "https://github.com/zsh-users/zsh-autosuggestions.git" \
    "${zsh_custom}/plugins/zsh-autosuggestions"

  # Nettools repo
  ensure_git_repo "https://github.com/juancra264/nettools.git" "${TARGET_HOME}/nettools"

  # Starship prompt
  if command_exists starship; then
    log_skip "Starship already installed ($(starship --version 2>/dev/null | head -n1))"
  else
    log_info "Installing Starship prompt..."
    if [[ "${DISTRO_FAMILY}" == "termux" ]]; then
      pkg_install starship
    elif [[ "${DISTRO_FAMILY}" == "arch" ]]; then
      pkg_install starship
    else
      curl -sS https://starship.rs/install.sh | sh -s -- -y
    fi
  fi

  # Copy appropriate zshrc template (only if not already matching)
  local src_zshrc="${REPO_DIR}/config/zshrc/zshrc"
  if [[ "${DISTRO_FAMILY}" == "fedora-atomic" || "${DISTRO_FAMILY}" == "fedora" ]]; then
    src_zshrc="${REPO_DIR}/config/zshrc_fedora/zshrc"
  fi
  if [[ -f "${src_zshrc}" ]]; then
    if [[ ! -f "${TARGET_HOME}/.zshrc" ]] || ! cmp -s "${src_zshrc}" "${TARGET_HOME}/.zshrc"; then
      if [[ -f "${TARGET_HOME}/.zshrc" ]]; then
        run_cmd cp "${TARGET_HOME}/.zshrc" "${TARGET_HOME}/.zshrc.bak.$(date +%Y%m%d_%H%M%S)"
      fi
      run_cmd cp "${src_zshrc}" "${TARGET_HOME}/.zshrc"
      log_ok "Installed ${TARGET_HOME}/.zshrc from ${src_zshrc}"
    else
      log_skip "${TARGET_HOME}/.zshrc already matches repo config"
    fi
  fi
  ensure_line_in_file 'export PATH="$HOME/.local/bin:$PATH"' "${TARGET_HOME}/.zshrc" "false"
  ensure_line_in_file 'eval "$(starship init zsh)"' "${TARGET_HOME}/.zshrc" "false"

  # Set default shell to zsh (idempotent)
  local zsh_path
  zsh_path="$(command -v zsh || true)"
  if [[ -n "${zsh_path}" ]]; then
    if [[ "${DISTRO_FAMILY}" == "termux" ]]; then
      [[ "$(basename "${SHELL:-}")" != "zsh" ]] && chsh -s zsh || log_skip "Default shell already zsh"
    else
      local current_shell
      current_shell="$(getent passwd "${TARGET_USER}" | cut -d: -f7 || echo "${SHELL:-}")"
      if [[ "${current_shell}" != "${zsh_path}" ]]; then
        run_sudo chsh -s "${zsh_path}" "${TARGET_USER}" || chsh -s "${zsh_path}" || true
        log_ok "Changed default shell for ${TARGET_USER} to ${zsh_path}"
      else
        log_skip "Default shell is already ${zsh_path}"
      fi
    fi
  fi
  log_ok "Terminal & shell setup complete."
}

mod_dotfiles() {
  section_banner "Dotfiles & App Configs (vim, tmux+TPM, kitty, alacritty, foot, git, starship)"
  ensure_repo_checkout

  ensure_symlink "${REPO_DIR}/config/vim/vimrc" "${TARGET_HOME}/.vimrc"
  ensure_symlink "${REPO_DIR}/config/tmux/tmux.conf" "${TARGET_HOME}/.tmux.conf"
  ensure_symlink "${REPO_DIR}/config/starship/starship.toml" "${TARGET_HOME}/.config/starship.toml"
  ensure_symlink "${REPO_DIR}/config/git/gitconfig" "${TARGET_HOME}/.gitconfig"

  if [[ "${DISTRO_FAMILY}" != "termux" ]]; then
    ensure_symlink "${REPO_DIR}/config/kitty/kitty.conf" "${TARGET_HOME}/.config/kitty/kitty.conf"
    ensure_symlink "${REPO_DIR}/config/alacritty/alacritty.toml" "${TARGET_HOME}/.config/alacritty/alacritty.toml"
    if [[ -f /etc/xdg/foot/foot.ini && ! -f "${TARGET_HOME}/.config/foot/foot.ini" ]]; then
      run_cmd mkdir -p "${TARGET_HOME}/.config/foot"
      run_cmd cp /etc/xdg/foot/foot.ini "${TARGET_HOME}/.config/foot/foot.ini"
      log_ok "Copied default foot.ini"
    fi
  fi

  # Tmux Plugin Manager (TPM)
  ensure_git_repo "https://github.com/tmux-plugins/tpm.git" "${TARGET_HOME}/.tmux/plugins/tpm"

  # Git identity (idempotent)
  if command_exists git; then
    if [[ "$(git config --global user.name 2>/dev/null || true)" != "${GIT_NAME}" ]]; then
      run_cmd git config --global user.name "${GIT_NAME}"
    fi
    if [[ "$(git config --global user.email 2>/dev/null || true)" != "${GIT_EMAIL}" ]]; then
      run_cmd git config --global user.email "${GIT_EMAIL}"
    fi
    if [[ "$(git config --global user.username 2>/dev/null || true)" != "${GIT_USERNAME}" ]]; then
      run_cmd git config --global user.username "${GIT_USERNAME}"
    fi
    log_ok "Git global identity ensured (${GIT_NAME} <${GIT_EMAIL}>)"
  fi
}

mod_nerd_fonts() {
  section_banner "Nerd Fonts (JetBrainsMono) & Powerline Fonts"
  if [[ "${DISTRO_FAMILY}" == "termux" ]]; then
    log_skip "Nerd Fonts desktop installer is not needed inside Termux."
    return 0
  fi

  local font_name="${NERD_FONT_NAME:-JetBrainsMono}"
  local font_dir="${TARGET_HOME}/.local/share/fonts/${font_name}"
  local version_file="${font_dir}/.version"

  pkg_install curl unzip fontconfig || true

  log_info "Checking latest Nerd Fonts release on GitHub..."
  local latest_ver
  latest_ver="$(curl -fsSL https://api.github.com/repos/ryanoasis/nerd-fonts/releases/latest \
    | grep '"tag_name":' | sed -E 's/.*"([^"]+)".*/\1/' || true)"

  if [[ -z "${latest_ver}" ]]; then
    log_err "Could not resolve latest Nerd Fonts release."
    return 1
  fi

  if [[ -f "${version_file}" && "$(cat "${version_file}")" == "${latest_ver}" ]]; then
    log_skip "${font_name} Nerd Font is already up-to-date (${latest_ver})"
  else
    local tmp_zip="/tmp/${font_name}-${latest_ver}.zip"
    log_info "Downloading ${font_name} Nerd Font ${latest_ver}..."
    curl -fLo "${tmp_zip}" "https://github.com/ryanoasis/nerd-fonts/releases/download/${latest_ver}/${font_name}.zip"
    mkdir -p "${font_dir}"
    unzip -qo "${tmp_zip}" -d "${font_dir}"
    rm -f "${tmp_zip}"
    printf '%s\n' "${latest_ver}" > "${version_file}"
    fc-cache -f "${font_dir}"
    log_ok "Installed ${font_name} Nerd Font (${latest_ver})"
  fi

  # Also copy bundled Powerline fonts if present
  if [[ -d "${REPO_DIR}/fonts/RobotoMono" ]]; then
    local pl_dir="${TARGET_HOME}/.local/share/fonts/Powerline"
    if [[ ! -d "${pl_dir}" ]]; then
      mkdir -p "${pl_dir}"
      find "${REPO_DIR}/fonts" \( -name "*.[ot]tf" -o -name "*.pcf.gz" \) -type f -exec cp {} "${pl_dir}/" \;
      fc-cache -f "${pl_dir}"
      log_ok "Installed bundled Powerline fonts to ${pl_dir}"
    else
      log_skip "Bundled Powerline fonts already installed in ${pl_dir}"
    fi
  fi
}

mod_lazyvim() {
  section_banner "LazyVim + Neovim + Lazygit + Ripgrep + fd"
  local lazy_config="${TARGET_HOME}/.config/nvim/lua/config/lazy.lua"
  mkdir -p "${TARGET_HOME}/.local/bin"

  case "${DISTRO_FAMILY}" in
    debian)
      pkg_install git make gcc g++ unzip wget curl ripgrep fd-find python3-venv python3-pip npm xclip wl-clipboard
      # Symlink fdfind -> fd
      if ! command_exists fd && command_exists fdfind; then
        ensure_symlink "$(command -v fdfind)" "${TARGET_HOME}/.local/bin/fd"
      fi
      # Latest Neovim binary in /opt/nvim if not present or too old
      if [[ ! -x /opt/nvim/bin/nvim ]]; then
        log_info "Installing latest Neovim binary to /opt/nvim..."
        local nv_arch="x86_64"
        [[ "${ARCH}" == "arm64" ]] && nv_arch="arm64"
        local tmp_dir
        tmp_dir="$(mktemp -d)"
        curl -fLo "${tmp_dir}/nvim.tar.gz" "https://github.com/neovim/neovim/releases/latest/download/nvim-linux-${nv_arch}.tar.gz"
        run_sudo rm -rf /opt/nvim
        run_sudo tar -C /opt -xzf "${tmp_dir}/nvim.tar.gz"
        run_sudo mv "/opt/nvim-linux-${nv_arch}" /opt/nvim
        run_sudo ln -sf /opt/nvim/bin/nvim /usr/local/bin/nvim
        rm -rf "${tmp_dir}"
        log_ok "Neovim installed to /opt/nvim"
      else
        log_skip "Neovim already installed at /opt/nvim/bin/nvim"
      fi
      ;;
    arch)
      pkg_install neovim git base-devel ripgrep fd lazygit unzip curl wl-clipboard xclip npm python-pip
      ;;
    fedora|fedora-atomic)
      pkg_install neovim git gcc make ripgrep fd-find unzip curl
      ;;
    termux)
      pkg_install neovim git ripgrep fd lazygit clang
      ;;
  esac

  # Install Lazygit if still missing (Debian / Fedora)
  if ! command_exists lazygit; then
    log_info "Installing latest Lazygit..."
    local lg_ver lg_arch="x86_64"
    [[ "${ARCH}" == "arm64" ]] && lg_arch="arm64"
    lg_ver="$(curl -fsSL "https://api.github.com/repos/jesseduffield/lazygit/releases/latest" | grep -Po '"tag_name": "v\K[^"]*' || true)"
    if [[ -n "${lg_ver}" ]]; then
      local tmp_dir
      tmp_dir="$(mktemp -d)"
      curl -fLo "${tmp_dir}/lazygit.tar.gz" \
        "https://github.com/jesseduffield/lazygit/releases/download/v${lg_ver}/lazygit_${lg_ver}_Linux_${lg_arch}.tar.gz"
      tar -xf "${tmp_dir}/lazygit.tar.gz" -C "${tmp_dir}" lazygit
      if [[ "${DISTRO_FAMILY}" == "fedora-atomic" ]]; then
        install -m 0755 "${tmp_dir}/lazygit" "${TARGET_HOME}/.local/bin/lazygit"
      else
        run_sudo install -m 0755 "${tmp_dir}/lazygit" /usr/local/bin/lazygit
      fi
      rm -rf "${tmp_dir}"
      log_ok "Lazygit v${lg_ver} installed."
    fi
  else
    log_skip "Lazygit already installed."
  fi

  # Clone LazyVim starter idempotently
  if [[ -f "${lazy_config}" ]]; then
    log_skip "LazyVim is already installed in ${TARGET_HOME}/.config/nvim"
  else
    local ts
    ts="$(date +%Y%m%d_%H%M%S)"
    for d in "${TARGET_HOME}/.config/nvim" "${TARGET_HOME}/.local/share/nvim" \
             "${TARGET_HOME}/.local/state/nvim" "${TARGET_HOME}/.cache/nvim"; do
      [[ -e "${d}" ]] && mv "${d}" "${d}.bak.${ts}"
    done
    git clone https://github.com/LazyVim/starter "${TARGET_HOME}/.config/nvim"
    rm -rf "${TARGET_HOME}/.config/nvim/.git"
    log_ok "LazyVim starter installed. Run 'nvim' to bootstrap plugins."
  fi

  if [[ -f "${TARGET_HOME}/.zshrc" ]]; then
    ensure_line_in_file 'export PATH="$HOME/.local/bin:$PATH"' "${TARGET_HOME}/.zshrc" "false"
    ensure_line_in_file 'alias v="nvim"' "${TARGET_HOME}/.zshrc" "false"
  fi
}

# ==============================================================================
# 7. CATEGORY 3: DESKTOP ENVIRONMENTS & APPS
# ==============================================================================
mod_desktop_apps() {
  section_banner "Desktop Applications Suite (${DISTRO_NAME})"
  case "${DISTRO_FAMILY}" in
    fedora-atomic|fedora)
      flatpak_install \
        app.zen_browser.zen \
        com.brave.Browser \
        md.obsidian.Obsidian \
        org.kicad.KiCad \
        com.obsproject.Studio \
        org.flameshot.Flameshot \
        com.github.unrud.VideoDownloader \
        org.audacityteam.Audacity \
        com.vivaldi.Vivaldi \
        com.jgraph.drawio.desktop \
        com.yubico.yubioath \
        org.remmina.Remmina \
        org.videolan.VLC \
        org.gnome.Loupe \
        com.spotify.Client \
        io.gitlab.librewolf-community \
        io.github.mlm_games.pomodorot \
        org.wireshark.Wireshark
      ;;
    debian)
      pkg_install remmina remmina-plugin-rdp remmina-plugin-secret remmina-plugin-vnc \
        yubioath-desktop gpsd gpsd-clients libgps-dev
      if confirm "Install Snap desktop apps (teams-for-linux, asana-snap, drawio, spotify)?" "N"; then
        snap_install teams-for-linux
        snap_install asana-snap
        snap_install drawio
        snap_install spotify
      fi
      ;;
    arch)
      pkg_install guake kitty remmina freerdp libvncserver spotify-launcher aws-cli-v2 \
        libusb ccid pcsclite
      ensure_service_enabled pcscd.service
      aur_install teams-for-linux yubico-authenticator-bin
      if confirm "Install Snap apps (asana-snap, drawio)?" "N"; then
        snap_install asana-snap
        snap_install drawio
      fi
      ;;
    *)
      log_warn "Desktop apps suite not supported on ${DISTRO_FAMILY}."
      ;;
  esac
}

mod_brave_browser() {
  section_banner "Brave Browser"
  if command_exists brave-browser || command_exists brave || flatpak info com.brave.Browser &>/dev/null 2>&1; then
    log_skip "Brave Browser is already installed."
    return 0
  fi
  case "${DISTRO_FAMILY}" in
    fedora-atomic)
      flatpak_install com.brave.Browser
      ;;
    debian|arch|fedora)
      curl -fsS https://dl.brave.com/install.sh | sh
      log_ok "Brave Browser installed."
      ;;
    *)
      log_warn "Unsupported distro for Brave: ${DISTRO_FAMILY}"
      ;;
  esac
}

mod_vscode() {
  section_banner "Visual Studio Code"
  if command_exists code; then
    log_skip "VS Code is already installed ($(code --version 2>/dev/null | head -n1))"
    return 0
  fi
  case "${DISTRO_FAMILY}" in
    debian)
      pkg_install apt-transport-https wget gpg
      ensure_apt_repo "vscode" \
        "https://packages.microsoft.com/keys/microsoft.asc" \
        "/etc/apt/keyrings/packages.microsoft.gpg" \
        "deb [arch=${ARCH} signed-by=/etc/apt/keyrings/packages.microsoft.gpg] https://packages.microsoft.com/repos/code stable main"
      pkg_install code
      ;;
    arch)
      aur_install visual-studio-code-bin
      ;;
    fedora-atomic)
      flatpak_install com.visualstudio.code
      ;;
    fedora)
      run_sudo rpm --import https://packages.microsoft.com/keys/microsoft.asc
      ensure_file_from_stdin "/etc/yum.repos.d/vscode.repo" "0644" "root:root" "true" <<'EOF'
[code]
name=Visual Studio Code
baseurl=https://packages.microsoft.com/yumrepos/vscode
enabled=1
gpgcheck=1
gpgkey=https://packages.microsoft.com/keys/microsoft.asc
EOF
      pkg_install code
      ;;
    *)
      log_warn "VS Code not supported on ${DISTRO_FAMILY}."
      ;;
  esac
}

mod_virt_manager() {
  section_banner "Virt-Manager & QEMU/KVM Virtualization"
  case "${DISTRO_FAMILY}" in
    debian)
      pkg_install qemu-kvm libvirt-daemon-system virt-manager
      ensure_user_in_group "${TARGET_USER}" "libvirt"
      ensure_service_enabled libvirtd.service
      ;;
    arch)
      pkg_install qemu-full virt-manager swtpm libvirt
      ensure_user_in_group "${TARGET_USER}" "libvirt"
      ensure_service_enabled libvirtd.socket
      run_sudo virsh net-autostart default 2>/dev/null || true
      ;;
    fedora|fedora-atomic)
      pkg_install virt-manager qemu-kvm libvirt
      ensure_user_in_group "${TARGET_USER}" "libvirt"
      ensure_service_enabled libvirtd.service
      ;;
    *)
      log_warn "Virt-Manager not supported on ${DISTRO_FAMILY}."
      ;;
  esac
}

mod_gnome_tweaks() {
  section_banner "GNOME Tweaks, Extensions & Keybindings"
  if ! command_exists gsettings; then
    log_warn "gsettings not found (GNOME may not be installed)."
    return 0
  fi

  case "${DISTRO_FAMILY}" in
    debian)
      pkg_install gnome-tweaks gnome-shell-extension-manager python3-pip
      if ! command_exists gext; then
        pip3 install --user gnome-extensions-cli --break-system-packages
      fi
      ;;
    arch)
      pkg_install python-pipx
      pipx ensurepath || true
      if ! command_exists gext; then
        pipx install gnome-extensions-cli
      fi
      ;;
    fedora|fedora-atomic)
      pkg_install gnome-tweaks pipx
      if ! command_exists gext; then
        pipx install gnome-extensions-cli
      fi
      ;;
  esac

  export PATH="${TARGET_HOME}/.local/bin:${PATH}"
  if command_exists gext; then
    local exts=(
      "clipboard-indicator@tudmotu.com"
      "workspace-indicator@gnome-shell-extensions.gcampax.github.com"
      "user-theme@gnome-shell-extensions.gcampax.github.com"
      "forge@jmmaranan.com"
      "Vitals@CoreCoding.com"
    )
    [[ "${DISTRO_FLAVOR}" == "ubuntu" ]] && exts+=("ubuntu-appindicators@ubuntu.com")
    local enabled_list
    enabled_list="$(gnome-extensions list --enabled 2>/dev/null || true)"
    local ext
    for ext in "${exts[@]}"; do
      if grep -qxF "${ext}" <<< "${enabled_list}"; then
        log_skip "GNOME extension already enabled: ${ext}"
      else
        gext install "${ext}" || true
        gext enable "${ext}" || true
      fi
    done
  fi

  if [[ "${DISTRO_FLAVOR}" == "ubuntu" ]] && pkg_installed gnome-shell-extension-ubuntu-dock; then
    if confirm "Remove Ubuntu Dock extension?" "N"; then
      run_sudo apt-get remove -y gnome-shell-extension-ubuntu-dock
    fi
  fi

  # Custom shortcuts (Guake Alt+W, Close Window Alt+Q) & solid black background
  local key_path="/org/gnome/settings-daemon/plugins/media-keys/custom-keybindings/custom0/"
  gsettings set org.gnome.settings-daemon.plugins.media-keys custom-keybindings "['${key_path}']"
  gsettings set "org.gnome.settings-daemon.plugins.media-keys.custom-keybinding:${key_path}" name "Show/Hide Guake"
  gsettings set "org.gnome.settings-daemon.plugins.media-keys.custom-keybinding:${key_path}" command "guake -t"
  gsettings set "org.gnome.settings-daemon.plugins.media-keys.custom-keybinding:${key_path}" binding "<Alt>w"
  gsettings set org.gnome.desktop.wm.keybindings close "['<Alt>q']"
  gsettings set org.gnome.desktop.background picture-uri ''
  gsettings set org.gnome.desktop.background primary-color '#000000'
  gsettings set org.gnome.desktop.background color-shading-type 'solid'
  log_ok "GNOME settings & shortcuts applied."
}

mod_hyprland() {
  section_banner "Hyprland Window Manager Stack"
  case "${DISTRO_FAMILY}" in
    arch)
      pkg_install hyprland waybar wofi rofi mako kitty hyprpaper nwg-displays
      if [[ "${DISTRO_FLAVOR}" == "cachyos" ]]; then
        pkg_install cachyos-hyprland-settings
      fi
      ;;
    fedora|fedora-atomic)
      pkg_install hyprland waybar wofi rofi-wayland mako kitty hyprpaper
      ;;
    debian)
      pkg_install waybar wofi rofi mako-notifier kitty
      log_warn "Hyprland on Debian may require testing/sid or building from source."
      ;;
    *)
      log_warn "Hyprland not supported on ${DISTRO_FAMILY}."
      ;;
  esac
}

mod_nomachine() {
  section_banner "NoMachine NX Client"
  if [[ -d /usr/NX ]]; then
    log_skip "NoMachine NX is already installed in /usr/NX"
    return 0
  fi
  require_distro "debian" || return 0
  local nx_url="https://web9001.nomachine.com/download/9.6/Linux/nomachine_9.6.3_1_amd64.deb"
  local tmp_deb="/tmp/nomachine.deb"
  curl -fLo "${tmp_deb}" "${nx_url}"
  run_sudo dpkg -i "${tmp_deb}" || run_sudo apt-get install -f -y
  rm -f "${tmp_deb}"
  log_ok "NoMachine NX installed."
}

mod_arduino_ide() {
  section_banner "Arduino IDE v2 & Arduino CLI"
  case "${DISTRO_FAMILY}" in
    arch)
      aur_install arduino-ide-bin
      pkg_install arduino-cli || true
      ensure_user_in_group "${TARGET_USER}" "uucp"
      ensure_user_in_group "${TARGET_USER}" "lock"
      ;;
    debian)
      pkg_install libfuse2t64 libnss3 libasound2t64 udev jq curl || pkg_install libfuse2 libnss3 udev jq curl
      local bin_dir="${TARGET_HOME}/.local/bin"
      local app_dir="${TARGET_HOME}/Applications"
      local desktop_dir="${TARGET_HOME}/.local/share/applications"
      mkdir -p "${bin_dir}" "${app_dir}" "${desktop_dir}"

      if ! command_exists arduino-cli; then
        curl -fsSL https://raw.githubusercontent.com/arduino/arduino-cli/master/install.sh | BINDIR="${bin_dir}" sh
        export PATH="${bin_dir}:${PATH}"
        arduino-cli config init --overwrite
        arduino-cli core update-index
        log_ok "Arduino CLI installed."
      else
        log_skip "Arduino CLI already installed."
      fi

      local appimage_path="${app_dir}/arduino-ide.AppImage"
      if [[ ! -x "${appimage_path}" ]]; then
        local latest_url
        latest_url="$(curl -fsSL https://api.github.com/repos/arduino/arduino-ide/releases/latest \
          | jq -r '.assets[] | select(.name | test("Linux_64bit.AppImage$")) | .browser_download_url')"
        curl -fLo "${appimage_path}" "${latest_url}"
        chmod +x "${appimage_path}"
        ensure_symlink "${appimage_path}" "${bin_dir}/arduino-ide"
        log_ok "Arduino IDE v2 AppImage installed."
      else
        log_skip "Arduino IDE v2 AppImage already exists."
      fi

      ensure_file_from_stdin "${desktop_dir}/arduino-ide.desktop" "0644" "" "false" <<EOF
[Desktop Entry]
Type=Application
Name=Arduino IDE 2
Comment=Arduino IDE v2 Development Environment
Exec=${appimage_path} %U
Icon=arduino-ide
Categories=Development;IDE;
Terminal=false
StartupWMClass=Arduino IDE
EOF
      ensure_user_in_group "${TARGET_USER}" "dialout"
      ;;
    fedora|fedora-atomic)
      flatpak_install cc.arduino.IDE2
      ensure_user_in_group "${TARGET_USER}" "dialout"
      ;;
    *)
      log_warn "Arduino IDE not configured for ${DISTRO_FAMILY}."
      ;;
  esac
}

mod_laptop_power() {
  section_banner "Laptop Power Management (TLP, PowerTop, auto-cpufreq)"
  case "${DISTRO_FAMILY}" in
    arch)
      pkg_install powertop tlp tlp-rdw
      run_sudo systemctl mask power-profiles-daemon.service 2>/dev/null || true
      ensure_service_enabled tlp.service
      aur_install auto-cpufreq
      ensure_service_enabled auto-cpufreq.service
      ;;
    debian)
      pkg_install powertop tlp tlp-rdw
      run_sudo systemctl mask power-profiles-daemon.service 2>/dev/null || true
      ensure_service_enabled tlp.service
      ;;
    fedora|fedora-atomic)
      pkg_install powertop tlp
      ensure_service_enabled tlp.service
      ;;
    *)
      log_warn "Laptop power management not applicable on ${DISTRO_FAMILY}."
      ;;
  esac
}

mod_clamav() {
  section_banner "ClamAV Antivirus"
  case "${DISTRO_FAMILY}" in
    arch)
      pkg_install clamav
      run_sudo systemctl stop clamav-freshclam 2>/dev/null || true
      run_sudo freshclam || true
      ensure_service_enabled clamav-freshclam
      ensure_service_enabled clamav-daemon
      ;;
    debian)
      pkg_install clamav clamav-daemon
      ensure_service_enabled clamav-freshclam
      ensure_service_enabled clamav-daemon
      ;;
    fedora|fedora-atomic)
      pkg_install clamav clamav-update
      ;;
    *)
      log_warn "ClamAV not supported on ${DISTRO_FAMILY}."
      ;;
  esac
}

mod_cliamp_superwhisper() {
  section_banner "Cliamp & Superwhisper"
  if ! command_exists cliamp; then
    curl -fsSL https://cliamp.stream/install.sh | sh
    log_ok "Cliamp installed."
  else
    log_skip "Cliamp already installed."
  fi

  if ! command_exists superwhisper; then
    if [[ "${DISTRO_FAMILY}" == "fedora-atomic" || "${DISTRO_FAMILY}" == "fedora" ]]; then
      pkg_install minisign
    fi
    curl -fsSL https://tux.superwhisper.com/install.sh | sh
    log_ok "Superwhisper installed."
  else
    log_skip "Superwhisper already installed."
  fi
}

# ==============================================================================
# 8. CATEGORY 4: VPN CLIENTS
# ==============================================================================
mod_vpn_netbird() {
  section_banner "NetBird VPN Client"
  if command_exists netbird; then
    log_skip "NetBird already installed ($(netbird version 2>/dev/null || true))"
    return 0
  fi
  case "${DISTRO_FAMILY}" in
    debian)
      pkg_install ca-certificates curl gnupg
      ensure_apt_repo "netbird" \
        "https://pkgs.netbird.io/debian/public.key" \
        "/usr/share/keyrings/netbird-archive-keyring.gpg" \
        "deb [signed-by=/usr/share/keyrings/netbird-archive-keyring.gpg] https://pkgs.netbird.io/debian stable main"
      pkg_install netbird
      if [[ "${DESKTOP_ENV}" != "headless" ]]; then
        pkg_install netbird-ui
      fi
      ;;
    arch|fedora|fedora-atomic)
      curl -fsSL https://pkgs.netbird.io/install.sh | sh
      ;;
    *)
      log_warn "NetBird not supported on ${DISTRO_FAMILY}."
      ;;
  esac
}

mod_vpn_forticlient() {
  section_banner "FortiClient VPN"
  if command_exists forticlient || pkg_installed forticlient; then
    log_skip "FortiClient is already installed."
    return 0
  fi
  case "${DISTRO_FAMILY}" in
    debian)
      pkg_install wget gnupg
      ensure_apt_repo "repo.fortinet.com" \
        "https://repo.fortinet.com/repo/forticlient/7.4/ubuntu22/DEB-GPG-KEY" \
        "/usr/share/keyrings/repo.fortinet.com.gpg" \
        "deb [arch=amd64 signed-by=/usr/share/keyrings/repo.fortinet.com.gpg] https://repo.fortinet.com/repo/forticlient/7.4/ubuntu22/ stable non-free"
      pkg_install forticlient
      ;;
    arch)
      aur_install forticlient
      ensure_service_enabled forticlient.service
      ;;
    *)
      log_warn "FortiClient automated install is only configured for Debian/Ubuntu and Arch."
      ;;
  esac
}

mod_vpn_protonvpn() {
  section_banner "ProtonVPN Client"
  if command_exists protonvpn-app || command_exists protonvpn || pkg_installed proton-vpn-gnome-desktop; then
    log_skip "ProtonVPN is already installed."
    return 0
  fi
  case "${DISTRO_FAMILY}" in
    debian)
      local tmp_deb="/tmp/protonvpn-stable-release.deb"
      curl -fLo "${tmp_deb}" "https://repo.protonvpn.com/debian/dists/stable/main/binary-all/protonvpn-stable-release_1.0.8_all.deb"
      run_sudo dpkg -i "${tmp_deb}"
      rm -f "${tmp_deb}"
      APT_UPDATED=false
      apt_update_once
      pkg_install proton-vpn-gnome-desktop gnome-shell-extension-appindicator
      ;;
    arch)
      pkg_install proton-vpn-cli proton-vpn-gtk-app
      ;;
    fedora-atomic)
      flatpak_install com.protonvpn.www
      ;;
    fedora)
      flatpak_install com.protonvpn.www
      ;;
    *)
      log_warn "ProtonVPN not supported on ${DISTRO_FAMILY}."
      ;;
  esac
}

# ==============================================================================
# 9. CATEGORY 5: AI & AGENT TOOLS
# ==============================================================================
mod_ai_cli_bundle() {
  section_banner "AI CLI Tools (Claude Code, Antigravity CLI, Codex, OpenCode, Pi, Herdr)"
  mod_ai_claude
  mod_ai_agy
  mod_ai_codex
  mod_ai_opencode
  mod_ai_pi
  mod_ai_herdr
}

mod_ai_claude() {
  if command_exists claude; then
    log_skip "Claude Code already installed ($(claude --version 2>/dev/null || true))"
  else
    log_info "Installing Claude Code..."
    curl -fsSL https://claude.ai/install.sh | bash
    log_ok "Claude Code installed."
  fi
}

mod_ai_agy() {
  if command_exists agy; then
    log_skip "Antigravity CLI (agy) already installed ($(agy --version 2>/dev/null || true))"
  else
    log_info "Installing Antigravity CLI (agy)..."
    curl -fsSL https://antigravity.google/cli/install.sh | bash
    log_ok "Antigravity CLI installed."
  fi
}

mod_ai_codex() {
  if command_exists codex; then
    log_skip "Codex CLI already installed ($(codex --version 2>/dev/null || true))"
  else
    log_info "Installing Codex CLI..."
    curl -fsSL https://chatgpt.com/codex/install.sh | sh
    log_ok "Codex CLI installed."
  fi
}

mod_ai_opencode() {
  if command_exists opencode; then
    log_skip "OpenCode already installed ($(opencode --version 2>/dev/null || true))"
  else
    log_info "Installing OpenCode..."
    curl -fsSL https://opencode.ai/install | bash
    log_ok "OpenCode installed."
  fi
}

mod_ai_pi() {
  if command_exists pi; then
    log_skip "Pi already installed ($(pi --version 2>/dev/null || true))"
  else
    log_info "Installing Pi..."
    curl -fsSL https://pi.dev/install.sh | sh
    log_ok "Pi installed."
  fi
}

mod_ai_herdr() {
  if command_exists herdr; then
    log_skip "Herdr already installed."
  else
    log_info "Installing Herdr..."
    curl -fsSL https://herdr.dev/install.sh | sh
    log_ok "Herdr installed."
  fi
}

mod_antigravity_desktop() {
  section_banner "Google Antigravity 2.0 (CLI + Desktop App)"
  mod_ai_agy

  local install_dir="${TARGET_HOME}/.local/share/antigravity"
  if [[ -x "${install_dir}/antigravity" ]]; then
    log_skip "Antigravity Desktop already installed in ${install_dir}"
    return 0
  fi

  if [[ "${DISTRO_FAMILY}" == "debian" ]]; then
    if pkg_installed antigravity; then
      log_info "Purging legacy antigravity 1.x apt package..."
      run_sudo apt-get purge -y antigravity
    fi
    run_sudo rm -f /usr/share/applications/antigravity.desktop /etc/apt/sources.list.d/antigravity.list
    pkg_install curl wget tar xdg-utils desktop-file-utils \
      libnss3 libnspr4 libatk1.0-0 libatk-bridge2.0-0 libcups2 libdrm2 \
      libxkbcommon0 libxcomposite1 libxdamage1 libxrandr2 libgbm1 libasound2t64 || true
  fi

  local dl_url=""
  case "${ARCH}" in
    amd64) dl_url="https://antigravity.google/download/linux/x64/antigravity-desktop-latest.tar.gz" ;;
    arm64) dl_url="https://antigravity.google/download/linux/arm64/antigravity-desktop-latest.tar.gz" ;;
    *)     log_err "Unsupported architecture for Antigravity Desktop: ${ARCH}"; return 1 ;;
  esac

  mkdir -p "${install_dir}"
  local tmp_tar
  tmp_tar="$(mktemp /tmp/antigravity-XXXXXX.tar.gz)"
  curl -fLo "${tmp_tar}" "${dl_url}"
  tar -xzf "${tmp_tar}" -C "${install_dir}" --strip-components=1
  rm -f "${tmp_tar}"
  chmod +x "${install_dir}/antigravity"
  [[ -f "${install_dir}/chrome-sandbox" ]] && chmod +x "${install_dir}/chrome-sandbox"

  local icon_path="${install_dir}/resources/app/assets/icon.png"
  local found_icon
  found_icon="$(find "${install_dir}" \( -name "*.png" -o -name "*.svg" \) 2>/dev/null | head -n1 || true)"
  [[ -n "${found_icon}" ]] && icon_path="${found_icon}"

  local launcher="${TARGET_HOME}/.local/share/applications/google-antigravity.desktop"
  ensure_file_from_stdin "${launcher}" "0755" "" "false" <<EOF
[Desktop Entry]
Name=Google Antigravity
Comment=Agentic Development Platform
Exec="${install_dir}/antigravity" --no-sandbox %U
Icon=${icon_path}
Terminal=false
Type=Application
Categories=Development;IDE;
MimeType=x-scheme-handler/antigravity;
EOF
  command_exists update-desktop-database && update-desktop-database "${TARGET_HOME}/.local/share/applications" || true
  log_ok "Google Antigravity 2.0 Desktop installed."
}

mod_nous_hermes_agent() {
  section_banner "Nous Research Hermes AI Agent Harness"
  if command_exists hermes && [[ -d "${TARGET_HOME}/.hermes" ]]; then
    log_skip "Nous Hermes AI Agent already appears installed ($(command -v hermes))."
    return 0
  fi
  if [[ -x "${REPO_DIR}/hermes/install_hermes_debian13.sh" && "${DISTRO_FAMILY}" == "debian" ]]; then
    bash "${REPO_DIR}/hermes/install_hermes_debian13.sh"
    return 0
  fi

  case "${DISTRO_FAMILY}" in
    debian)
      pkg_install curl wget git ca-certificates gnupg xz-utils tar build-essential \
        python3 python3-dev python3-venv python3-pip libffi-dev libssl-dev pkg-config ripgrep ffmpeg jq
      ;;
    arch)
      pkg_install curl wget git ca-certificates gnupg xz tar base-devel python libffi openssl pkgconf ripgrep ffmpeg jq
      ;;
    fedora|fedora-atomic)
      pkg_install curl wget git ca-certificates gnupg2 xz tar gcc gcc-c++ make python3 python3-devel libffi-devel openssl-devel ripgrep jq
      ;;
  esac

  local tmp_inst
  tmp_inst="$(mktemp /tmp/hermes-agent-install-XXXXXX.sh)"
  curl -fsSL https://hermes-agent.nousresearch.com/install.sh -o "${tmp_inst}"
  chmod +x "${tmp_inst}"
  bash "${tmp_inst}"
  rm -f "${tmp_inst}"
  log_ok "Nous Research Hermes AI Agent installed."
}

mod_openclaw() {
  section_banner "OpenClaw AI Agent Gateway (Dedicated User + Systemd)"
  local oc_user="openclaw"
  local oc_home="/home/${oc_user}"
  local nvm_ver="v0.39.7"
  local node_ver="22"

  case "${DISTRO_FAMILY}" in
    debian) pkg_install curl wget git build-essential ca-certificates gnupg lsb-release ufw ;;
    arch)   pkg_install curl wget git base-devel ca-certificates gnupg ufw ;;
    fedora) pkg_install curl wget git gcc gcc-c++ make ca-certificates gnupg2 ;;
    *)      log_warn "OpenClaw service installer is intended for Linux servers."; return 1 ;;
  esac

  ensure_user "${oc_user}" "${oc_home}" "/bin/bash" "false"

  # Install nvm + Node.js idempotently as openclaw user
  if ! run_sudo -u "${oc_user}" bash -c "test -s ${oc_home}/.nvm/nvm.sh"; then
    log_info "Installing nvm ${nvm_ver} and Node.js ${node_ver} for ${oc_user}..."
    run_sudo -u "${oc_user}" bash -c "
      export HOME=${oc_home}
      export NVM_DIR=${oc_home}/.nvm
      curl -fsSL https://raw.githubusercontent.com/nvm-sh/nvm/${nvm_ver}/install.sh | bash
      source \"\${NVM_DIR}/nvm.sh\"
      nvm install ${node_ver}
      nvm use ${node_ver}
      nvm alias default ${node_ver}
    "
  else
    log_skip "nvm already installed for ${oc_user}"
  fi

  # Install openclaw globally if missing
  if ! run_sudo -u "${oc_user}" bash -c "source ${oc_home}/.nvm/nvm.sh && command -v openclaw >/dev/null 2>&1"; then
    log_info "Installing openclaw@latest via npm..."
    run_sudo -u "${oc_user}" bash -c "source ${oc_home}/.nvm/nvm.sh && npm install -g openclaw@latest"
  else
    log_skip "openclaw npm package already installed."
  fi

  local node_bin
  node_bin="$(run_sudo -u "${oc_user}" bash -c "source ${oc_home}/.nvm/nvm.sh && which node")"

  ensure_file_from_stdin "/etc/systemd/system/openclaw.service" "0644" "root:root" "true" <<EOF
[Unit]
Description=OpenClaw AI Agent Gateway
After=network.target
Wants=network-online.target

[Service]
Type=simple
User=${oc_user}
WorkingDirectory=${oc_home}
Environment=HOME=${oc_home}
Environment=NODE_PATH=${node_bin%/node}
ExecStart=/bin/bash -c 'source ${oc_home}/.nvm/nvm.sh && openclaw gateway start'
Restart=on-failure
RestartSec=10
StandardOutput=journal
StandardError=journal

[Install]
WantedBy=multi-user.target
EOF

  if [[ "${HAS_SYSTEMD}" == "true" ]]; then
    run_sudo systemctl daemon-reload
    run_sudo systemctl enable openclaw.service
  fi

  if command_exists ufw; then
    run_sudo ufw allow OpenSSH || true
    run_sudo ufw --force enable || true
  fi

  log_ok "OpenClaw installed. Next: 'sudo su - openclaw && openclaw onboard --install-daemon'"
}

# ==============================================================================
# 10. CATEGORY 6: DEVOPS, CLOUD & EMBEDDED
# ==============================================================================
mod_docker() {
  section_banner "Docker Engine & Compose Plugin"
  if command_exists docker; then
    log_skip "Docker is already installed ($(docker --version 2>/dev/null || true))"
    ensure_user_in_group "${TARGET_USER}" "docker"
    ensure_service_enabled docker.service
    return 0
  fi

  case "${DISTRO_FAMILY}" in
    debian)
      pkg_install ca-certificates curl gnupg
      local docker_os="debian"
      [[ "${DISTRO_FLAVOR}" == "ubuntu" ]] && docker_os="ubuntu"
      local codename="${DISTRO_CODENAME:-$(lsb_release -cs 2>/dev/null || echo bookworm)}"
      ensure_apt_repo "docker" \
        "https://download.docker.com/linux/${docker_os}/gpg" \
        "/etc/apt/keyrings/docker.gpg" \
        "deb [arch=${ARCH} signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/${docker_os} ${codename} stable"
      pkg_install docker-ce docker-ce-cli containerd.io docker-compose-plugin docker-buildx-plugin
      ;;
    arch)
      pkg_install docker docker-compose docker-buildx
      ;;
    fedora)
      pkg_install dnf-plugins-core
      run_sudo dnf config-manager addrepo --from-repofile=https://download.docker.com/linux/fedora/docker-ce.repo 2>/dev/null \
        || run_sudo dnf config-manager --add-repo https://download.docker.com/linux/fedora/docker-ce.repo
      pkg_install docker-ce docker-ce-cli containerd.io docker-compose-plugin docker-buildx-plugin
      ;;
    fedora-atomic)
      pkg_install moby-engine docker-compose
      ;;
    *)
      log_warn "Docker installation not automated for ${DISTRO_FAMILY}."
      return 1
      ;;
  esac

  ensure_user_in_group "${TARGET_USER}" "docker"
  ensure_service_enabled docker.service
  log_ok "Docker Engine installed."
}

mod_admin_tools() {
  section_banner "Admin & IaC Tools (Ansible, Terraform, Packer, kubectl, talosctl)"
  # 1. Ansible
  if command_exists ansible; then
    log_skip "Ansible already installed."
  else
    case "${DISTRO_FAMILY}" in
      debian)
        if [[ "${DISTRO_FLAVOR}" == "ubuntu" ]]; then
          pkg_install software-properties-common
          run_sudo add-apt-repository --yes --update ppa:ansible/ansible
        fi
        pkg_install ansible
        ;;
      arch|fedora|fedora-atomic) pkg_install ansible ;;
      *) log_warn "Skipping Ansible on ${DISTRO_FAMILY}" ;;
    esac
  fi

  # 2. Terraform & Packer
  if ! command_exists terraform || ! command_exists packer; then
    case "${DISTRO_FAMILY}" in
      debian)
        pkg_install wget gpg lsb-release
        local codename="${DISTRO_CODENAME:-$(lsb_release -cs 2>/dev/null || echo bookworm)}"
        ensure_apt_repo "hashicorp" \
          "https://apt.releases.hashicorp.com/gpg" \
          "/usr/share/keyrings/hashicorp-archive-keyring.gpg" \
          "deb [arch=${ARCH} signed-by=/usr/share/keyrings/hashicorp-archive-keyring.gpg] https://apt.releases.hashicorp.com ${codename} main"
        pkg_install terraform packer
        ;;
      arch)
        pkg_install terraform packer
        ;;
      fedora)
        run_sudo dnf config-manager addrepo --from-repofile=https://rpm.releases.hashicorp.com/fedora/hashicorp.repo 2>/dev/null \
          || run_sudo dnf config-manager --add-repo https://rpm.releases.hashicorp.com/fedora/hashicorp.repo
        pkg_install terraform packer
        ;;
      *) log_warn "Install Terraform/Packer manually on ${DISTRO_FAMILY}." ;;
    esac
  else
    log_skip "Terraform and Packer already installed."
  fi

  # 3. kubectl
  if command_exists kubectl; then
    log_skip "kubectl already installed."
  else
    log_info "Installing kubectl (${ARCH})..."
    local k_ver
    k_ver="$(curl -fsSL https://dl.k8s.io/release/stable.txt)"
    local tmp_k="/tmp/kubectl"
    curl -fLo "${tmp_k}" "https://dl.k8s.io/release/${k_ver}/bin/linux/${ARCH}/kubectl"
    run_sudo install -m 0755 "${tmp_k}" /usr/local/bin/kubectl
    rm -f "${tmp_k}"
    log_ok "kubectl ${k_ver} installed."
  fi

  # 4. talosctl
  if command_exists talosctl; then
    log_skip "talosctl already installed."
  else
    log_info "Installing talosctl (${ARCH})..."
    local tmp_t="/tmp/talosctl"
    curl -fLo "${tmp_t}" "https://github.com/siderolabs/talos/releases/latest/download/talosctl-linux-${ARCH}"
    run_sudo install -m 0755 "${tmp_t}" /usr/local/bin/talosctl
    rm -f "${tmp_t}"
    log_ok "talosctl installed."
  fi
}

mod_esp_idf() {
  section_banner "ESP-IDF (Espressif Installation Manager)"
  if command_exists eim; then
    log_skip "ESP-IDF 'eim' is already installed."
  else
    require_distro "debian" || return 0
    pkg_install curl ca-certificates
    run_sudo install -m 0755 -d /etc/apt/keyrings
    run_sudo curl -fsSL https://dl.espressif.com/dl/eim/eim.gpg -o /etc/apt/keyrings/eim.gpg
    run_sudo chmod 0644 /etc/apt/keyrings/eim.gpg
    run_sudo curl -fsSL https://dl.espressif.com/dl/eim/eim.sources -o /etc/apt/sources.list.d/espressif.sources
    APT_UPDATED=false
    apt_update_once
    pkg_install eim
  fi
  if confirm "Run 'eim install' now to download ESP-IDF toolchain?" "Y"; then
    eim install
  fi
}

mod_k8s_script() {
  local script_name="$1"
  local label="$2"
  section_banner "Kubernetes: ${label}"
  ensure_repo_checkout
  local target="${REPO_DIR}/k8s/${script_name}"
  if [[ ! -f "${target}" ]]; then
    log_err "Script not found: ${target}"
    return 1
  fi
  local extra_args=""
  read -r -p "Optional arguments for ${script_name} (Enter for defaults, or '--help'): " extra_args
  # shellcheck disable=SC2086
  run_sudo bash "${target}" ${extra_args}
}

# ==============================================================================
# 11. CATEGORY 7: SERVER & INFRASTRUCTURE SERVICES
# ==============================================================================
mod_openssh_server() {
  section_banner "OpenSSH Server"
  case "${DISTRO_FAMILY}" in
    debian)
      pkg_install openssh-server
      ensure_service_enabled ssh.service
      ;;
    arch)
      pkg_install openssh
      ensure_service_enabled sshd.service
      ;;
    fedora|fedora-atomic)
      pkg_install openssh-server
      ensure_service_enabled sshd.service
      ;;
    termux)
      pkg_install openssh
      log_info "Start SSH in Termux with: sshd"
      ;;
  esac
}

mod_container_host_tuning() {
  section_banner "Server Tuning for Containers"
  ensure_file_from_stdin "/etc/sysctl.d/99-container-forwarding.conf" "0644" "root:root" "true" <<'EOF'
net.ipv4.ip_forward = 1
EOF
  run_sudo sysctl --system >/dev/null 2>&1 || true

  if [[ "${DISTRO_FLAVOR}" == "ubuntu" && "${HAS_SYSTEMD}" == "true" ]]; then
    local svc
    for svc in snapd.service multipathd.service apport.service; do
      if systemctl is-enabled --quiet "${svc}" 2>/dev/null; then
        run_sudo systemctl disable --now "${svc}" || true
        log_ok "Disabled unnecessary server service: ${svc}"
      else
        log_skip "Service already disabled/absent: ${svc}"
      fi
    done
  fi
}

mod_vnc_server() {
  section_banner "x11vnc Server (Systemd)"
  case "${DISTRO_FAMILY}" in
    debian|arch|fedora) pkg_install x11vnc ;;
    *) log_warn "x11vnc not supported on ${DISTRO_FAMILY}."; return 1 ;;
  esac

  local vnc_dir="${TARGET_HOME}/.vnc"
  local vnc_pass="${vnc_dir}/passwd"
  if [[ ! -f "${vnc_pass}" ]]; then
    mkdir -p "${vnc_dir}"
    log_info "Setting VNC password for ${TARGET_USER}..."
    x11vnc -storepasswd "${vnc_pass}"
    chown -R "${TARGET_USER}:${TARGET_USER}" "${vnc_dir}" 2>/dev/null || true
  else
    log_skip "VNC password file already exists: ${vnc_pass}"
  fi

  local x11vnc_bin
  x11vnc_bin="$(command -v x11vnc)"
  ensure_file_from_stdin "/etc/systemd/system/vncserver.service" "0644" "root:root" "true" <<EOF
[Unit]
Description=x11vnc Server Service
After=multi-user.target network.target

[Service]
Type=simple
ExecStart=${x11vnc_bin} -auth guess -display :0 -forever -loop -noxdamage -repeat -rfbauth ${vnc_pass} -rfbport 5900 -shared
ExecStop=/usr/bin/killall x11vnc
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF

  if [[ "${HAS_SYSTEMD}" == "true" ]]; then
    run_sudo systemctl daemon-reload
    ensure_service_enabled vncserver.service
  fi
}

mod_warpgate() {
  section_banner "Warpgate Bastion Host (SSH / RDP / HTTP / VNC)"
  local wg_ver="${WARPGATE_VERSION:-latest}"
  local wg_user="warpgate"
  local wg_data="/var/lib/warpgate"
  local wg_cfg_dir="/etc/warpgate"
  local wg_cfg="${wg_cfg_dir}/warpgate.yaml"
  local wg_bin="/usr/local/bin/warpgate"
  local http_port="${WARPGATE_HTTP_PORT:-8888}"
  local ssh_port="${WARPGATE_SSH_PORT:-2222}"
  local rdp_port="${WARPGATE_RDP_PORT:-3389}"
  local vnc_port="${WARPGATE_VNC_PORT:-5900}"

  local wg_arch=""
  case "${ARCH}" in
    amd64) wg_arch="x86_64-linux" ;;
    arm64) wg_arch="aarch64-linux" ;;
    *)     log_err "Unsupported architecture for Warpgate: ${ARCH}"; return 1 ;;
  esac

  pkg_install ca-certificates curl jq openssl

  local wg_tag=""
  if [[ "${wg_ver}" == "latest" ]]; then
    wg_tag="$(curl -fsSL https://api.github.com/repos/warp-tech/warpgate/releases/latest | jq -r '.tag_name // empty')"
  else
    wg_tag="v${wg_ver#v}"
  fi
  if [[ -z "${wg_tag}" ]]; then
    log_err "Failed to resolve Warpgate release tag."
    return 1
  fi

  ensure_user "${wg_user}" "${wg_data}" "/usr/sbin/nologin" "true"

  local installed_ver=""
  [[ -x "${wg_bin}" ]] && installed_ver="$("${wg_bin}" --version 2>/dev/null | awk '{print $NF}' || true)"
  if [[ -n "${installed_ver}" && "v${installed_ver#v}" == "${wg_tag}" ]]; then
    log_skip "Warpgate ${wg_tag} already installed at ${wg_bin}"
  else
    local tmp_dir
    tmp_dir="$(mktemp -d)"
    curl -fsSL --retry 3 -o "${tmp_dir}/warpgate" \
      "https://github.com/warp-tech/warpgate/releases/download/${wg_tag}/warpgate-${wg_tag}-${wg_arch}"
    run_sudo install -m 0755 "${tmp_dir}/warpgate" "${wg_bin}"
    rm -rf "${tmp_dir}"
    log_ok "Installed Warpgate ${wg_tag} to ${wg_bin}"
  fi

  run_sudo install -d -o "${wg_user}" -g "${wg_user}" -m 0750 "${wg_data}"
  run_sudo install -d -o "${wg_user}" -g "${wg_user}" -m 0750 "${wg_cfg_dir}"

  local generated_pass=""
  if [[ ! -f "${wg_cfg}" ]]; then
    local admin_pass="${WARPGATE_ADMIN_PASSWORD:-}"
    if [[ -z "${admin_pass}" ]]; then
      admin_pass="$(openssl rand -base64 24 | tr -d '/+=' | head -c 24)"
      generated_pass="${admin_pass}"
    fi
    run_sudo su -s /bin/sh "${wg_user}" -c \
      "${wg_bin} unattended-setup --config ${wg_cfg} --data-path ${wg_data} --http-port ${http_port} --ssh-port ${ssh_port} --admin-password '${admin_pass}' --record-sessions"

    if ! run_sudo grep -q '^rdp:' "${wg_cfg}"; then
      cat <<EOF | run_sudo tee -a "${wg_cfg}" >/dev/null

rdp:
  enable: true
  listen: "[::]:${rdp_port}"
  certificate: ${wg_data}/tls.certificate.pem
  key: ${wg_data}/tls.key.pem
EOF
    fi
    if ! run_sudo grep -q '^vnc:' "${wg_cfg}"; then
      cat <<EOF | run_sudo tee -a "${wg_cfg}" >/dev/null

vnc:
  enable: true
  listen: "[::]:${vnc_port}"
EOF
    fi
    run_sudo chown "${wg_user}:${wg_user}" "${wg_cfg}"
    run_sudo chmod 0640 "${wg_cfg}"
    log_ok "Initialized Warpgate config at ${wg_cfg}"
  else
    log_skip "Warpgate config already exists at ${wg_cfg}"
  fi

  ensure_file_from_stdin "/etc/systemd/system/warpgate.service" "0644" "root:root" "true" <<EOF
[Unit]
Description=Warpgate Bastion Host (SSH / RDP / HTTP / VNC)
Documentation=https://github.com/warp-tech/warpgate
After=network-online.target
Wants=network-online.target
StartLimitIntervalSec=0

[Service]
Type=simple
User=${wg_user}
Group=${wg_user}
WorkingDirectory=${wg_data}
ExecStart=${wg_bin} --config ${wg_cfg} run
Restart=always
RestartSec=5
AmbientCapabilities=CAP_NET_BIND_SERVICE
CapabilityBoundingSet=CAP_NET_BIND_SERVICE
NoNewPrivileges=true
ProtectSystem=strict
ReadWritePaths=${wg_data} ${wg_cfg_dir}
PrivateTmp=true
PrivateDevices=true
ProtectKernelTunables=true
ProtectKernelModules=true
ProtectControlGroups=true
LockPersonality=true
StandardOutput=journal
StandardError=journal
SyslogIdentifier=warpgate

[Install]
WantedBy=multi-user.target
EOF

  if [[ "${HAS_SYSTEMD}" == "true" ]]; then
    run_sudo systemctl daemon-reload
    ensure_service_enabled warpgate.service
  fi

  if [[ -n "${generated_pass}" ]]; then
    log_warn "Generated Warpgate admin password (save now): admin / ${generated_pass}"
  fi
}

mod_hermes_ibc_relayer() {
  section_banner "Hermes IBC Relayer (Informal Systems)"
  local h_ver="${HERMES_VERSION:-1.9.0}"
  local h_user="hermes"
  local h_home="/var/lib/hermes"
  local h_cfg_dir="/etc/hermes"
  local h_cfg="${h_cfg_dir}/config.toml"
  local h_bin="/usr/local/bin/hermes"

  local h_arch=""
  case "${ARCH}" in
    amd64) h_arch="x86_64-unknown-linux-gnu" ;;
    arm64) h_arch="aarch64-unknown-linux-gnu" ;;
    *)     log_err "Unsupported architecture for Hermes IBC: ${ARCH}"; return 1 ;;
  esac

  pkg_install ca-certificates curl tar wget
  ensure_user "${h_user}" "${h_home}" "/usr/sbin/nologin" "true"

  if [[ -x "${h_bin}" ]] && "${h_bin}" --version 2>/dev/null | grep -q "${h_ver}"; then
    log_skip "Hermes IBC v${h_ver} already installed at ${h_bin}"
  else
    local tmp_dir
    tmp_dir="$(mktemp -d)"
    curl -fsSL --retry 3 -o "${tmp_dir}/hermes.tar.gz" \
      "https://github.com/informalsystems/hermes/releases/download/v${h_ver}/hermes-v${h_ver}-${h_arch}.tar.gz"
    tar -xzf "${tmp_dir}/hermes.tar.gz" -C "${tmp_dir}"
    local found_bin
    found_bin="$(find "${tmp_dir}" -type f -name 'hermes' | head -n1)"
    run_sudo install -m 0755 "${found_bin}" "${h_bin}"
    rm -rf "${tmp_dir}"
    log_ok "Installed Hermes IBC v${h_ver} to ${h_bin}"
  fi

  run_sudo install -d -o "${h_user}" -g "${h_user}" -m 0750 "${h_home}"
  run_sudo install -d -o "${h_user}" -g "${h_user}" -m 0750 "${h_cfg_dir}"

  if [[ ! -f "${h_cfg}" ]]; then
    ensure_file_from_stdin "${h_cfg}" "0640" "${h_user}:${h_user}" "true" <<'TOML'
[global]
log_level = 'info'

[mode]
[mode.clients]
enabled = true
refresh = true
refresh_rate = 2_000_000

[mode.connections]
enabled = false

[mode.chains]
enabled = false

[mode.packets]
enabled = true
clear_interval = 100
clear_on_start = true

[rest]
enabled = true
host = '127.0.0.1'
port = 3031

[telemetry]
enabled = true
host = '127.0.0.1'
port = 3032
TOML
  else
    log_skip "Hermes IBC config already exists at ${h_cfg}"
  fi

  ensure_file_from_stdin "/etc/systemd/system/hermes.service" "0644" "root:root" "true" <<EOF
[Unit]
Description=Hermes IBC Relayer
Documentation=https://hermes.informal.systems/
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=${h_user}
Group=${h_user}
WorkingDirectory=${h_home}
Environment=HERMES_CONFIG=${h_cfg}
ExecStart=${h_bin} start --config ${h_cfg}
Restart=always
RestartSec=5
StartLimitBurst=10
StandardOutput=journal
StandardError=journal
SyslogIdentifier=hermes
NoNewPrivileges=true
ProtectSystem=strict
ReadWritePaths=${h_home} ${h_cfg_dir}
PrivateTmp=true
PrivateDevices=true
ProtectKernelTunables=true
ProtectKernelModules=true
ProtectControlGroups=true
LockPersonality=true

[Install]
WantedBy=multi-user.target
EOF

  if [[ "${HAS_SYSTEMD}" == "true" ]]; then
    run_sudo systemctl daemon-reload
    ensure_service_enabled hermes.service
  fi
}

mod_wifi_ux_monitor() {
  section_banner "Wi-Fi UX Monitor (Prometheus, Exporters, Smokeping, Grafana)"
  require_distro "debian" || return 0

  pkg_install git curl wget vim htop jq net-tools dnsutils iperf3 \
    prometheus prometheus-node-exporter prometheus-blackbox-exporter \
    smokeping speedtest-cli wavemon wireless-tools iw grafana || true

  ensure_file_from_stdin "/etc/prometheus/prometheus.yml" "0644" "root:root" "true" <<'EOF'
global:
  scrape_interval: 15s

scrape_configs:
  - job_name: 'node'
    static_configs:
      - targets: ['localhost:9100']

  - job_name: 'prometheus'
    static_configs:
      - targets: ['localhost:9090']

  - job_name: 'blackbox'
    metrics_path: /probe
    params:
      module: [icmp]
    static_configs:
      - targets:
        - 1.1.1.1
        - 8.8.8.8
        - 8.8.4.4
        - google.com
    relabel_configs:
      - source_labels: [__address__]
        target_label: __param_target
      - source_labels: [__param_target]
        target_label: instance
      - target_label: __address__
        replacement: localhost:9115

  - job_name: 'wifi_metrics'
    scrape_interval: 30s
    metrics_path: /metrics
    static_configs:
      - targets: ['localhost:9101']
EOF

  ensure_file_from_stdin "/etc/smokeping/config.d/Targets" "0644" "root:root" "true" <<'EOF'
*** Targets ***
probe = FPing

+ Local
menu = Local Router
title = Local Router Ping
host = 192.168.1.1

+ Cloudflare
menu = Cloudflare
title = Cloudflare DNS
host = 1.1.1.1

+ GoogleDNS
menu = GoogleDNS
title = Google DNS
host = 8.8.8.8
EOF

  run_sudo mkdir -p /var/log/wifi-monitor /var/lib/prometheus/node-exporter
  run_sudo chmod 755 /var/lib/prometheus/node-exporter

  ensure_file_from_stdin "/usr/local/bin/wifi_metrics.sh" "0755" "root:root" "true" <<'EOF'
#!/usr/bin/env bash
OUT="/var/lib/prometheus/node-exporter/wifi.prom"
IFACE="${WIFI_IFACE:-wlan0}"
signal="$(iw dev "${IFACE}" link 2>/dev/null | awk '/signal:/ {print $2}')"
tx_bitrate="$(iw dev "${IFACE}" link 2>/dev/null | awk '/tx bitrate:/ {print $3}')"
rx_bitrate="$(iw dev "${IFACE}" link 2>/dev/null | awk '/rx bitrate:/ {print $3}')"
{
  echo "# HELP wifi_signal_dbm Wi-Fi Signal Strength (dBm)"
  echo "# TYPE wifi_signal_dbm gauge"
  echo "wifi_signal_dbm ${signal:-0}"
  echo "# HELP wifi_tx_bitrate Wi-Fi TX Bitrate (Mbps)"
  echo "# TYPE wifi_tx_bitrate gauge"
  echo "wifi_tx_bitrate ${tx_bitrate:-0}"
  echo "# HELP wifi_rx_bitrate Wi-Fi RX Bitrate (Mbps)"
  echo "# TYPE wifi_rx_bitrate gauge"
  echo "wifi_rx_bitrate ${rx_bitrate:-0}"
} > "${OUT}.tmp" && mv "${OUT}.tmp" "${OUT}"
EOF

  ensure_cron_job "*/15 * * * * /usr/bin/speedtest-cli --json >> /var/log/wifi-monitor/speedtests.log" "true"
  ensure_cron_job "*/1 * * * * /usr/local/bin/wifi_metrics.sh" "true"

  local svc
  for svc in prometheus prometheus-node-exporter prometheus-blackbox-exporter smokeping grafana-server; do
    ensure_service_enabled "${svc}" || true
  done
  log_ok "Wi-Fi UX Monitor stack configured."
}

# ==============================================================================
# 12. CATEGORY 8: SECURITY & WIRELESS TOOLS (KALI / PENTEST)
# ==============================================================================
mod_kali_wireless() {
  section_banner "Security & Wireless Pentest Tools"
  require_distro "debian" || return 0
  pkg_install hcxtools tilix wavemon bully hashcat hcxdumptool macchanger aircrack-ng wifite blueman
  if [[ "${DISTRO_FLAVOR}" == "kali" ]]; then
    pkg_install maltego burpsuite hydra beef-xss nikto
  fi
  ensure_service_enabled bluetooth.service || true
}

mod_rtw88_driver() {
  section_banner "RTL8812AU / rtw88 Wireless Driver"
  require_distro "debian" || return 0
  pkg_install dkms build-essential git
  ensure_git_repo "https://github.com/lwfinger/rtw88.git" "${TARGET_HOME}/rtw88"
  (
    cd "${TARGET_HOME}/rtw88"
    make
    run_sudo make install
    run_sudo make install_fw
    run_sudo cp rtw88.conf /etc/modprobe.d/
  )
  log_ok "rtw88 driver built and installed."
}

mod_kismet_gqrx() {
  section_banner "Kismet & GQRX SDR"
  require_distro "debian" || return 0
  local codename="${DISTRO_CODENAME:-noble}"
  ensure_apt_repo "kismet" \
    "https://www.kismetwireless.net/repos/kismet-release.gpg.key" \
    "/usr/share/keyrings/kismet-archive-keyring.gpg" \
    "deb [signed-by=/usr/share/keyrings/kismet-archive-keyring.gpg] https://www.kismetwireless.net/repos/apt/release/${codename} ${codename} main"
  pkg_install build-essential libwebsockets-dev pkg-config zlib1g-dev \
    libnl-3-dev libnl-genl-3-dev libcap-dev libpcap-dev libnm-dev \
    libdw-dev libsqlite3-dev libprotobuf-dev libprotobuf-c-dev \
    protobuf-compiler protobuf-c-compiler libusb-1.0-0-dev \
    python3 python3-setuptools python3-protobuf python3-requests \
    python3-numpy python3-serial python3-usb python3-dev python3-paho-mqtt \
    python3-websockets libubertooth-dev libbtbb-dev gqrx-sdr kismet
}

mod_metasploit() {
  section_banner "Metasploit Framework"
  if command_exists msfconsole; then
    log_skip "Metasploit is already installed."
    return 0
  fi
  local tmp_msf
  tmp_msf="$(mktemp /tmp/msfinstall-XXXXXX)"
  curl -fsSL https://raw.githubusercontent.com/rapid7/metasploit-omnibus/master/config/templates/metasploit-framework-wrappers/msfupdate.erb -o "${tmp_msf}"
  chmod +x "${tmp_msf}"
  run_sudo bash "${tmp_msf}"
  rm -f "${tmp_msf}"
  log_ok "Metasploit Framework installed."
}

# ==============================================================================
# 13. PRESETS & STATUS REPORT
# ==============================================================================
preset_full_workstation() {
  section_banner "Preset: Full Workstation Setup (${DISTRO_NAME})"
  mod_system_upgrade
  mod_ssh_keys
  mod_basic_packages
  mod_terminal_shell
  mod_dotfiles
  mod_nerd_fonts
  mod_lazyvim
  mod_desktop_apps
  mod_brave_browser
  mod_vscode
  mod_timezone
  log_ok "Full Workstation preset complete!"
}

preset_dev_ai_essentials() {
  section_banner "Preset: Developer + AI CLI Essentials"
  mod_ssh_keys
  mod_terminal_shell
  mod_dotfiles
  mod_lazyvim
  mod_ai_cli_bundle
  log_ok "Developer + AI CLI Essentials preset complete!"
}

preset_termux() {
  section_banner "Preset: Termux Mobile Setup"
  require_distro "termux" || return 0
  mod_system_upgrade
  mod_basic_packages
  mod_terminal_shell
  mod_dotfiles
  log_ok "Termux setup complete!"
}

show_status_summary() {
  section_banner "System Detection & Installed Tools Summary"
  printf '%sSystem Info:%s\n' "${BOLD}" "${RESET}"
  printf '  Distro:          %s\n' "${DISTRO_NAME}"
  printf '  Family / Flavor: %s / %s\n' "${DISTRO_FAMILY}" "${DISTRO_FLAVOR:-n/a}"
  printf '  Architecture:    %s (%s)\n' "${ARCH}" "${ARCH_RAW}"
  printf '  Pkg Manager:     %s %s\n' "${PKG_MANAGER}" "${AUR_HELPER:+(AUR: ${AUR_HELPER})}"
  printf '  Desktop / Init:  %s / systemd=%s\n' "${DESKTOP_ENV}" "${HAS_SYSTEMD}"
  printf '  Repo Directory:  %s\n\n' "${REPO_DIR}"

  printf '%sTools & Binaries:%s\n' "${BOLD}" "${RESET}"
  local tools=(
    zsh starship tmux vim nvim lazygit rg fd
    git curl jq mosh eza btop
    docker ansible terraform packer kubectl talosctl helm cilium k3s
    claude agy codex opencode pi herdr hermes openclaw warpgate
    code brave-browser netbird forticlient eim
  )
  local t ver
  for t in "${tools[@]}"; do
    if command_exists "${t}"; then
      case "${t}" in
        tmux)    ver="$(tmux -V 2>/dev/null | head -n1 || true)" ;;
        netbird) ver="$(netbird version 2>/dev/null | head -n1 || true)" ;;
        eza)     ver="$(eza --version 2>/dev/null | grep -E '^v[0-9]' | head -n1 || true)" ;;
        *)       ver="$("${t}" --version 2>/dev/null | head -n1 | cut -c1-48 || true)" ;;
      esac
      printf '  %s[✓]%s %-15s %s%s%s\n' "${GREEN}" "${RESET}" "${t}" "${DIM}" "${ver}" "${RESET}"
    else
      printf '  %s[ ]%s %-15s\n' "${DIM}" "${RESET}" "${t}"
    fi
  done

  printf '\n%sConfigs & Keys:%s\n' "${BOLD}" "${RESET}"
  local checks=(
    "${TARGET_HOME}/.ssh/juan_key:SSH Key (juan_key)"
    "${TARGET_HOME}/.oh-my-zsh:Oh My Zsh"
    "${TARGET_HOME}/.config/nvim/lua/config/lazy.lua:LazyVim"
    "${TARGET_HOME}/.vimrc:vimrc"
    "${TARGET_HOME}/.tmux.conf:tmux.conf"
    "${TARGET_HOME}/.config/starship.toml:starship.toml"
    "${TARGET_HOME}/.gitconfig:gitconfig"
    "${TARGET_HOME}/.local/share/fonts/JetBrainsMono/.version:JetBrainsMono Nerd Font"
  )
  local item path label
  for item in "${checks[@]}"; do
    path="${item%%:*}"
    label="${item#*:}"
    if [[ -e "${path}" ]]; then
      printf '  %s[✓]%s %s\n' "${GREEN}" "${RESET}" "${label}"
    else
      printf '  %s[ ]%s %s\n' "${DIM}" "${RESET}" "${label}"
    fi
  done
}

# ==============================================================================
# 14. INTERACTIVE MENU ENGINE
# ==============================================================================
print_header() {
  clear 2>/dev/null || true
  printf '%s╔══════════════════════════════════════════════════════════════════════╗%s\n' "${CYAN}${BOLD}" "${RESET}"
  printf '%s║           init_setup — Unified Idempotent Linux Installer           ║%s\n' "${CYAN}${BOLD}" "${RESET}"
  printf '%s╚══════════════════════════════════════════════════════════════════════╝%s\n' "${CYAN}${BOLD}" "${RESET}"
  printf '  %sOS:%s %-32s  %sArch:%s %s\n' "${BOLD}" "${RESET}" "${DISTRO_NAME:0:32}" "${BOLD}" "${RESET}" "${ARCH}"
  printf '  %sFamily:%s %-14s %sPkg:%s %-10s %sUser:%s %s\n' \
    "${BOLD}" "${RESET}" "${DISTRO_FAMILY}" \
    "${BOLD}" "${RESET}" "${PKG_MANAGER}${AUR_HELPER:+/${AUR_HELPER}}" \
    "${BOLD}" "${RESET}" "${TARGET_USER}"
  if [[ "${DRY_RUN}" == "true" ]]; then
    printf '  %s[DRY-RUN MODE ENABLED — changes will be previewed]%s\n' "${YELLOW}${BOLD}" "${RESET}"
  fi
  printf '%s──────────────────────────────────────────────────────────────────────%s\n' "${DIM}" "${RESET}"
}

# Generic submenu runner supporting multi-select (e.g. "1 3 5", "1,3,5", "a" for all)
# Args: title, followed by "label|func_call|compat_families" entries
run_submenu() {
  local title="$1"
  shift
  local entries=("$@")

  while true; do
    print_header
    printf '%s  %s%s\n\n' "${MAGENTA}${BOLD}" "${title}" "${RESET}"

    local i=1 entry label func compat tag
    for entry in "${entries[@]}"; do
      IFS='|' read -r label func compat <<< "${entry}"
      tag=""
      if [[ -n "${compat}" && ",${compat}," != *",${DISTRO_FAMILY},"* ]]; then
        tag=" ${DIM}[${compat} only]${RESET}"
      fi
      printf '  %s%2d)%s %s%b\n' "${CYAN}" "${i}" "${RESET}" "${label}" "${tag}"
      ((i++))
    done

    printf '\n  %s a)%s Run all compatible items in this menu\n' "${GREEN}" "${RESET}"
    printf '  %s 0)%s Back to Main Menu\n\n' "${YELLOW}" "${RESET}"

    local selection=""
    read -r -p "${BOLD}Select option(s) (e.g. 1 3 or 1,3 or a or 0): ${RESET}" selection || return 0
    selection="${selection//,/ }"

    if [[ -z "${selection}" || "${selection}" == "0" || "${selection,,}" == "b" || "${selection,,}" == "q" ]]; then
      return 0
    fi

    local indices=()
    if [[ "${selection,,}" == "a" || "${selection,,}" == "all" ]]; then
      local idx=1
      for entry in "${entries[@]}"; do
        IFS='|' read -r label func compat <<< "${entry}"
        if [[ -z "${compat}" || ",${compat}," == *",${DISTRO_FAMILY},"* ]]; then
          indices+=("${idx}")
        fi
        ((idx++))
      done
    else
      local tok
      for tok in ${selection}; do
        if [[ "${tok}" =~ ^[0-9]+$ ]] && (( tok >= 1 && tok <= ${#entries[@]} )); then
          indices+=("${tok}")
        else
          log_warn "Ignoring invalid selection: ${tok}"
        fi
      done
    fi

    if [[ ${#indices[@]} -eq 0 ]]; then
      pause_prompt
      continue
    fi

    local chosen
    for chosen in "${indices[@]}"; do
      entry="${entries[$((chosen - 1))]}"
      IFS='|' read -r label func compat <<< "${entry}"
      if [[ -n "${compat}" && ",${compat}," != *",${DISTRO_FAMILY},"* ]]; then
        log_warn "Skipping '${label}' (requires: ${compat}; current: ${DISTRO_FAMILY})"
        continue
      fi
      # Run module without killing the interactive menu on error
      if ! eval "${func}"; then
        log_err "Module failed: ${label}"
      fi
    done

    pause_prompt
  done
}

menu_system_base() {
  run_submenu "1. System Base & Profiles" \
    "Full System Upgrade|mod_system_upgrade|" \
    "Minimal Server Bootstrap (Locale, User, Base, SSH, TZ)|mod_minimal_server_bootstrap|debian,arch,fedora,fedora-atomic" \
    "Core & Basic Packages (Dev, Net, Monitoring, Zsh)|mod_basic_packages|debian,arch,fedora,fedora-atomic,termux" \
    "SSH Keys (juan_key Ed25519) & Legacy SSH Config|mod_ssh_keys|" \
    "Configure Timezone (${TIMEZONE})|mod_timezone|debian,arch,fedora,fedora-atomic" \
    "Clean & Refresh Pacman Keys|mod_pacman_cleankeys|arch" \
    "Linux Kernel from Debian Trixie Backports|mod_debian_kernel7|debian" \
    "NixOS Live ISO Disk Partition & Install (DESTRUCTIVE)|mod_nixos_disk_install|nixos"
}

menu_terminal_dotfiles() {
  run_submenu "2. Terminal, Shell & Dotfiles" \
    "Terminal & Shell (Zsh, Oh My Zsh, Plugins, Starship, Nettools)|mod_terminal_shell|" \
    "Dotfiles Symlinks (vim, tmux+TPM, kitty, alacritty, foot, git, starship)|mod_dotfiles|" \
    "Nerd Fonts (JetBrainsMono) & Powerline Fonts|mod_nerd_fonts|debian,arch,fedora,fedora-atomic" \
    "LazyVim + Neovim + Lazygit + Ripgrep + fd|mod_lazyvim|"
}

menu_desktop_apps() {
  run_submenu "3. Desktop Environments & Apps" \
    "Desktop Apps Suite (Flatpaks / Remmina / Yubico / Media)|mod_desktop_apps|debian,arch,fedora,fedora-atomic" \
    "Brave Browser|mod_brave_browser|debian,arch,fedora,fedora-atomic" \
    "Visual Studio Code|mod_vscode|debian,arch,fedora,fedora-atomic" \
    "Virt-Manager & QEMU/KVM Virtualization|mod_virt_manager|debian,arch,fedora,fedora-atomic" \
    "GNOME Tweaks, Extensions & Shortcuts|mod_gnome_tweaks|debian,arch,fedora,fedora-atomic" \
    "Hyprland Window Manager Stack|mod_hyprland|arch,fedora,fedora-atomic,debian" \
    "NoMachine NX Client|mod_nomachine|debian" \
    "Arduino IDE v2 & Arduino CLI|mod_arduino_ide|debian,arch,fedora,fedora-atomic" \
    "Laptop Power Management (TLP, PowerTop, auto-cpufreq)|mod_laptop_power|arch,debian,fedora,fedora-atomic" \
    "ClamAV Antivirus|mod_clamav|arch,debian,fedora,fedora-atomic" \
    "Cliamp & Superwhisper|mod_cliamp_superwhisper|fedora-atomic,fedora,debian,arch"
}

menu_vpns() {
  run_submenu "4. VPN Clients" \
    "NetBird VPN Client|mod_vpn_netbird|debian,arch,fedora,fedora-atomic" \
    "FortiClient VPN|mod_vpn_forticlient|debian,arch" \
    "ProtonVPN Client|mod_vpn_protonvpn|debian,arch,fedora,fedora-atomic"
}

menu_ai_tools() {
  run_submenu "5. AI & Agent Tools" \
    "All AI CLIs (Claude, Antigravity agy, Codex, OpenCode, Pi, Herdr)|mod_ai_cli_bundle|" \
    "Claude Code CLI|mod_ai_claude|" \
    "Google Antigravity CLI (agy)|mod_ai_agy|" \
    "Google Antigravity 2.0 Desktop App + CLI|mod_antigravity_desktop|debian,arch,fedora,fedora-atomic" \
    "Codex CLI|mod_ai_codex|" \
    "OpenCode CLI|mod_ai_opencode|" \
    "Pi CLI (pi.dev)|mod_ai_pi|" \
    "Herdr|mod_ai_herdr|" \
    "Nous Research Hermes AI Agent Harness|mod_nous_hermes_agent|debian,arch,fedora,fedora-atomic" \
    "OpenClaw AI Agent Gateway (Service)|mod_openclaw|debian,arch,fedora"
}

menu_devops_embedded() {
  run_submenu "6. DevOps, Cloud, Kubernetes & Embedded" \
    "Docker Engine & Compose Plugin|mod_docker|debian,arch,fedora,fedora-atomic" \
    "Admin & IaC Tools (Ansible, Terraform, Packer, kubectl, talosctl)|mod_admin_tools|debian,arch,fedora,fedora-atomic" \
    "ESP-IDF (Espressif EIM)|mod_esp_idf|debian" \
    "Kubernetes: K3s Lightweight Cluster|mod_k8s_script install-k3s.sh 'K3s'|debian" \
    "Kubernetes: Control Plane Node (kubeadm)|mod_k8s_script install-k8s-control-plane.sh 'Control Plane'|debian" \
    "Kubernetes: Worker Node (kubeadm)|mod_k8s_script install-k8s-worker-node.sh 'Worker Node'|debian" \
    "Kubernetes: Helm 3 Package Manager|mod_k8s_script install-helm.sh 'Helm 3'|debian,fedora,arch" \
    "Kubernetes: Cilium eBPF CNI|mod_k8s_script install-cilium.sh 'Cilium CNI'|debian"
}

menu_server_services() {
  run_submenu "7. Server & Infrastructure Services" \
    "OpenSSH Server|mod_openssh_server|" \
    "Container Host Tuning (ip_forward, disable Ubuntu bloat)|mod_container_host_tuning|debian,arch,fedora" \
    "x11vnc Server (Systemd)|mod_vnc_server|debian,arch,fedora" \
    "Warpgate Bastion Host (SSH/RDP/HTTP/VNC)|mod_warpgate|debian,arch,fedora" \
    "Hermes IBC Relayer (Informal Systems)|mod_hermes_ibc_relayer|debian,arch,fedora" \
    "Wi-Fi UX Monitor (Prometheus, Smokeping, Grafana)|mod_wifi_ux_monitor|debian"
}

menu_security_wireless() {
  run_submenu "8. Security & Wireless Tools (Kali / Pentest)" \
    "Kali & Wireless Pentest Tools (aircrack-ng, hashcat, wifite, etc.)|mod_kali_wireless|debian" \
    "RTL8812AU / rtw88 Wireless Driver (DKMS/Make)|mod_rtw88_driver|debian" \
    "Kismet & GQRX SDR|mod_kismet_gqrx|debian" \
    "Metasploit Framework|mod_metasploit|debian,arch,fedora"
}

menu_presets() {
  run_submenu "9. Quick Presets (Distro-Adapted Bundles)" \
    "Full Workstation Setup (Upgrade, SSH, Core, Shell, Dotfiles, Fonts, LazyVim, Apps)|preset_full_workstation|debian,arch,fedora,fedora-atomic" \
    "Minimal Server Setup (Upgrade, Locale, User, Base, SSH, Timezone)|mod_minimal_server_bootstrap|debian,arch,fedora,fedora-atomic" \
    "Developer + AI CLI Essentials (SSH, Shell, Dotfiles, LazyVim, AI CLIs)|preset_dev_ai_essentials|" \
    "Termux Mobile Setup (Upgrade, Packages, Zsh/OMZ, Starship, Dotfiles)|preset_termux|termux"
}

main_menu() {
  while true; do
    print_header
    printf '%s  Main Menu%s\n\n' "${BOLD}" "${RESET}"
    printf '  %s 1)%s System Base & Profiles\n' "${CYAN}" "${RESET}"
    printf '  %s 2)%s Terminal, Shell & Dotfiles\n' "${CYAN}" "${RESET}"
    printf '  %s 3)%s Desktop Environments & Apps\n' "${CYAN}" "${RESET}"
    printf '  %s 4)%s VPN Clients (NetBird, FortiClient, ProtonVPN)\n' "${CYAN}" "${RESET}"
    printf '  %s 5)%s AI & Agent Tools (Claude, Antigravity, Codex, OpenCode, Pi, Hermes, OpenClaw)\n' "${CYAN}" "${RESET}"
    printf '  %s 6)%s DevOps, Cloud, Kubernetes & Embedded (Docker, IaC, K3s/K8s, ESP-IDF)\n' "${CYAN}" "${RESET}"
    printf '  %s 7)%s Server & Infrastructure Services (SSH, VNC, Warpgate, Hermes IBC, Wi-Fi Monitor)\n' "${CYAN}" "${RESET}"
    printf '  %s 8)%s Security & Wireless Tools (Kali, rtw88, Kismet, Metasploit)\n' "${CYAN}" "${RESET}"
    printf '  %s 9)%s Quick Presets (Workstation / Minimal Server / Dev+AI / Termux)\n' "${GREEN}" "${RESET}"
    printf '  %s10)%s System Status & Installed Versions Summary\n' "${MAGENTA}" "${RESET}"
    printf '\n  %s 0)%s Exit\n\n' "${YELLOW}" "${RESET}"

    local choice=""
    read -r -p "${BOLD}Choose a category [0-10]: ${RESET}" choice || break
    case "${choice}" in
      1)  menu_system_base ;;
      2)  menu_terminal_dotfiles ;;
      3)  menu_desktop_apps ;;
      4)  menu_vpns ;;
      5)  menu_ai_tools ;;
      6)  menu_devops_embedded ;;
      7)  menu_server_services ;;
      8)  menu_security_wireless ;;
      9)  menu_presets ;;
      10) show_status_summary; pause_prompt ;;
      0|q|Q|exit)
        break
        ;;
      *)
        log_warn "Invalid choice: ${choice}"
        sleep 1
        ;;
    esac
  done

  if [[ "${OSTREE_NEEDS_REBOOT}" == "true" || -f /var/run/reboot-required ]]; then
    printf '\n'
    log_warn "A system reboot is recommended to apply kernel or rpm-ostree updates."
    if confirm "Reboot now?" "N"; then
      run_sudo reboot
    fi
  fi
  log_ok "Goodbye!"
}

# ==============================================================================
# 15. CLI ARGUMENT PARSING & ENTRYPOINT
# ==============================================================================
usage() {
  cat <<EOF
Usage: $(basename "$0") [OPTIONS]

Unified, idempotent, multi-distro interactive installer for init_setup.

Options:
  --status            Show detected distro and installed tools/configs summary
  --list              List all callable module/preset function names
  --run <module>      Run a specific module or preset non-interactively (repeatable)
  --dry-run           Preview actions without modifying the system where supported
  -h, --help          Show this help message

Examples:
  ./install.sh                                  # Launch interactive menu
  ./install.sh --status                         # Inspect detected OS and installed state
  ./install.sh --run mod_ssh_keys --run mod_dotfiles
  ./install.sh --dry-run --run preset_dev_ai_essentials
EOF
}

list_modules() {
  declare -F | awk '{print $3}' | grep -E '^(mod_|preset_)' | sort
}

main() {
  detect_system

  local run_queue=()
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --status)
        show_status_summary
        exit 0
        ;;
      --list)
        list_modules
        exit 0
        ;;
      --run)
        if [[ $# -lt 2 ]]; then
          log_err "--run requires a module name (see --list)."
          exit 1
        fi
        run_queue+=("$2")
        shift 2
        ;;
      --dry-run)
        DRY_RUN=true
        shift
        ;;
      -h|--help)
        usage
        exit 0
        ;;
      *)
        log_err "Unknown option: $1"
        usage
        exit 1
        ;;
    esac
  done

  if [[ ${#run_queue[@]} -gt 0 ]]; then
    local mod
    for mod in "${run_queue[@]}"; do
      if declare -F "${mod}" >/dev/null 2>&1; then
        "${mod}"
      else
        log_err "Unknown module: ${mod} (use --list to see valid modules)"
        exit 1
      fi
    done
    exit 0
  fi

  main_menu
}

main "$@"

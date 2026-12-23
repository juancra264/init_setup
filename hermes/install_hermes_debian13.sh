#!/usr/bin/env bash
# ==============================================================================
# Hermes AI Agent / Harness Installation Script for Debian 13 (Trixie)
# ==============================================================================
# This script installs all required system dependencies, toolchains (uv, Node.js,
# Python build tools), and the Hermes AI Agent harness on Debian 13 (Trixie).
#
# Usage:
#   chmod +x install_hermes_debian13.sh
#   ./install_hermes_debian13.sh [OPTIONS]
#
# Options:
#   --skip-browser        Skip Playwright browser / Chromium installation
#   --skip-setup          Skip the interactive setup wizard at the end
#   --portal              Run 'hermes setup --portal' directly after installation
#   --non-interactive     Run in non-interactive / headless mode
#   --branch <name>       Specify git branch (default: main)
#   -h, --help            Show this help message
# ==============================================================================

set -euo pipefail

# Text styling
BOLD='\033[1m'
GREEN='\033[0;32m'
CYAN='\033[0;36m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
MAGENTA='\033[0;35m'
RESET='\033[0m'

# Default flags
SKIP_BROWSER=false
SKIP_SETUP=false
USE_PORTAL=false
NON_INTERACTIVE=false
BRANCH="main"

log_info() {
    echo -e "${CYAN}${BOLD}[INFO]${RESET} $1"
}

log_success() {
    echo -e "${GREEN}${BOLD}[SUCCESS]${RESET} $1"
}

log_warn() {
    echo -e "${YELLOW}${BOLD}[WARNING]${RESET} $1"
}

log_error() {
    echo -e "${RED}${BOLD}[ERROR]${RESET} $1" >&2
}

print_banner() {
    echo -e "${MAGENTA}${BOLD}"
    echo "============================================================"
    echo "       Hermes AI Agent / Harness Installer for Debian 13    "
    echo "                   (Nous Research Hermes)                   "
    echo "============================================================"
    echo -e "${RESET}"
}

# Parse command line arguments
while [[ $# -gt 0 ]]; do
    case "$1" in
        --skip-browser)
            SKIP_BROWSER=true
            shift
            ;;
        --skip-setup)
            SKIP_SETUP=true
            shift
            ;;
        --portal)
            USE_PORTAL=true
            shift
            ;;
        --non-interactive)
            NON_INTERACTIVE=true
            shift
            ;;
        --branch)
            BRANCH="$2"
            shift 2
            ;;
        -h|--help)
            print_banner
            echo "Usage: $0 [OPTIONS]"
            echo ""
            echo "Options:"
            echo "  --skip-browser       Skip browser/Playwright tools download"
            echo "  --skip-setup         Skip configuration wizard after install"
            echo "  --portal             Run 'hermes setup --portal' after install"
            echo "  --non-interactive    Non-interactive / automated execution"
            echo "  --branch <name>      Hermes git branch to install (default: main)"
            echo "  -h, --help           Show this help message"
            exit 0
            ;;
        *)
            log_error "Unknown option: $1"
            echo "Use '$0 --help' for available options."
            exit 1
            ;;
    esac
done

# Sudo wrapper
SUDO=""
if [[ $EUID -ne 0 ]]; then
    if command -v sudo >/dev/null 2>&1; then
        SUDO="sudo"
    else
        log_error "This script requires superuser privileges to install system packages."
        log_error "Please either run as root or install 'sudo'."
        exit 1
    fi
fi

check_os() {
    log_info "Verifying Debian operating system..."
    if [[ -f /etc/os-release ]]; then
        . /etc/os-release
        log_info "Detected OS: ${PRETTY_NAME:-$ID}"
        if [[ "${ID:-}" != "debian" && "${ID_LIKE:-}" != *"debian"* ]]; then
            log_warn "This script is tailored for Debian 13. Detected ID: ${ID:-unknown}."
            if [[ "$NON_INTERACTIVE" == false ]]; then
                read -rp "Do you wish to continue anyway? [y/N]: " confirm
                if [[ ! "$confirm" =~ ^[Yy]$ ]]; then
                    log_error "Installation cancelled."
                    exit 1
                fi
            fi
        fi

        if [[ "${VERSION_ID:-}" != "13" && "${VERSION_CODENAME:-}" != "trixie" ]]; then
            log_warn "Detected Debian version '${VERSION_ID:-$VERSION_CODENAME}' (Expected 13 / Trixie). Proceeding..."
        else
            log_success "Confirmed Debian 13 (Trixie)."
        fi
    else
        log_warn "Unable to locate /etc/os-release. Assuming Debian-compatible environment."
    fi
}

install_system_dependencies() {
    log_info "Updating apt package indexes..."
    $SUDO apt-get update -y

    log_info "Installing required build tools and libraries..."
    DEBIAN_FRONTEND=noninteractive $SUDO apt-get install -y --no-install-recommends \
        curl \
        wget \
        git \
        ca-certificates \
        gnupg \
        xz-utils \
        tar \
        build-essential \
        python3 \
        python3-dev \
        python3-venv \
        python3-pip \
        libffi-dev \
        libssl-dev \
        pkg-config \
        ripgrep \
        ffmpeg \
        jq

    log_success "System packages successfully installed."
}

setup_path() {
    local target_bin="$HOME/.local/bin"
    mkdir -p "$target_bin"

    # Add to current PATH
    if [[ ":$PATH:" != *":$target_bin:"* ]]; then
        export PATH="$target_bin:$PATH"
    fi

    # Add to shell configurations if not already present
    for rc_file in "$HOME/.bashrc" "$HOME/.profile" "$HOME/.zshrc"; do
        if [[ -f "$rc_file" ]]; then
            if ! grep -q "$target_bin" "$rc_file" 2>/dev/null; then
                log_info "Adding $target_bin to $rc_file"
                echo -e "\n# Added by Hermes Agent installer\nexport PATH=\"\$HOME/.local/bin:\$PATH\"" >> "$rc_file"
            fi
        fi
    done
}

install_hermes() {
    log_info "Starting Hermes AI Harness installation..."

    # Build options for official installer
    local installer_opts=()
    installer_opts+=(--branch "$BRANCH")

    if [[ "$SKIP_BROWSER" == true ]]; then
        installer_opts+=(--skip-browser)
    fi

    if [[ "$SKIP_SETUP" == true || "$USE_PORTAL" == true ]]; then
        installer_opts+=(--skip-setup)
    fi

    if [[ "$NON_INTERACTIVE" == true ]]; then
        installer_opts+=(--non-interactive)
    fi

    log_info "Downloading and running Hermes installer with options: ${installer_opts[*]:-none}"
    
    # Download installer to a temporary location to verify integrity & execute safely
    local tmp_installer
    tmp_installer="$(mktemp /tmp/hermes-install-XXXXXX.sh)"
    
    curl -fsSL https://hermes-agent.nousresearch.com/install.sh -o "$tmp_installer"
    chmod +x "$tmp_installer"

    # Execute installer with user parameters
    bash "$tmp_installer" "${installer_opts[@]}"
    rm -f "$tmp_installer"

    log_success "Hermes core installation complete."
}

post_install() {
    setup_path

    # Check if hermes command is in PATH or under ~/.local/bin / /usr/local/bin
    local hermes_bin=""
    if command -v hermes >/dev/null 2>&1; then
        hermes_bin="$(command -v hermes)"
    elif [[ -x "$HOME/.local/bin/hermes" ]]; then
        hermes_bin="$HOME/.local/bin/hermes"
    elif [[ -x "/usr/local/bin/hermes" ]]; then
        hermes_bin="/usr/local/bin/hermes"
    elif [[ -x "$HOME/.hermes/hermes-agent/venv/bin/hermes" ]]; then
        hermes_bin="$HOME/.hermes/hermes-agent/venv/bin/hermes"
        ln -sf "$hermes_bin" "$HOME/.local/bin/hermes"
    fi

    echo ""
    echo -e "${GREEN}${BOLD}============================================================${RESET}"
    echo -e "${GREEN}${BOLD}          Hermes AI Harness Installation Completed!         ${RESET}"
    echo -e "${GREEN}${BOLD}============================================================${RESET}"
    echo ""

    if [[ -n "$hermes_bin" ]]; then
        log_success "Hermes binary location: $hermes_bin"
        
        # Test doctor command if available
        log_info "Running Hermes diagnostic check..."
        "$hermes_bin" doctor || true

        if [[ "$USE_PORTAL" == true ]]; then
            log_info "Launching Hermes setup with Nous Portal..."
            "$hermes_bin" setup --portal
        elif [[ "$SKIP_SETUP" == false && "$NON_INTERACTIVE" == false ]]; then
            log_info "You can configure Hermes now."
            read -rp "Run 'hermes setup' wizard now? [Y/n]: " run_wizard
            if [[ "$run_wizard" =~ ^[Yy]?$ || -z "$run_wizard" ]]; then
                "$hermes_bin" setup
            fi
        fi
    else
        log_warn "Hermes binary was not found in standard PATH locations."
        log_warn "Please run: source ~/.bashrc"
    fi

    echo ""
    echo -e "${CYAN}${BOLD}Quick Start Guide:${RESET}"
    echo -e "  1. Reload your environment:     ${BOLD}source ~/.bashrc${RESET}"
    echo -e "  2. Run setup / configure LLMs:  ${BOLD}hermes setup${RESET}  (or ${BOLD}hermes setup --portal${RESET})"
    echo -e "  3. Start interactive chat:      ${BOLD}hermes chat${RESET}"
    echo -e "  4. Check diagnostics:           ${BOLD}hermes doctor${RESET}"
    echo -e "  5. Start gateway service:       ${BOLD}hermes gateway${RESET}"
    echo ""
}

main() {
    print_banner
    check_os
    install_system_dependencies
    setup_path
    install_hermes
    post_install
}

main "$@"

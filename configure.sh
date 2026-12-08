#!/bin/bash
# shellcheck disable=SC1091

set -o errexit -o pipefail -o noclobber

# ==============================================================================
# CONFIGURATION & CONSTANTS
# ==============================================================================

# Script directory (Portable realpath) - this is the dotfiles directory
SCRIPT_DIR=$( cd -- "$( dirname -- "${BASH_SOURCE[0]}" )" &> /dev/null && pwd )
DOTFILES_DIR="${DOTFILES_DIR:-$HOME/.dotfiles}"
HOME_DIR="$HOME"
LOCAL_BIN="$HOME_DIR/.local/bin"

source "$SCRIPT_DIR/scripts/lib/release-apps.sh"

# Colors for logging
RED='\033[0;31m'
GREEN='\033[0;32m'
BLUE='\033[0;34m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

# User configuration (can be set via environment variables)
USER_NAME="${GIT_USER_NAME:-}"
USER_EMAIL="${GIT_USER_EMAIL:-}"

# ==============================================================================
# HELPER FUNCTIONS
# ==============================================================================

log() {
    echo -e "${BLUE}>>> ${NC}$1"
}

warn() {
    echo -e "${YELLOW}>>> WARNING: ${NC}$1"
}

error() {
    echo -e "${RED}>>> ERROR: ${NC}$1"
    exit 1
}

ensure_dir() {
    if [ ! -d "$1" ]; then
        mkdir -p "$1"
    fi
}

# Create a local stub file that sources/includes dotfiles config.
# Preserves existing file if it already sources dotfiles.
create_stub() {
    local dest="$1"
    local content="$2"
    local marker="$3"  # string to grep for to detect existing stub

    ensure_dir "$(dirname "$dest")"

    if [ -f "$dest" ]; then
        if grep -qF "$marker" "$dest" 2>/dev/null; then
            log "Stub $dest already configured."
            return
        fi
        warn "$dest exists but doesn't source dotfiles. Backing up to ${dest}.bak"
        cp "$dest" "${dest}.bak"
    fi

    # `>|` overrides `set -o noclobber` so we can replace the backed-up file.
    printf '%s\n' "$content" >| "$dest"
    log "Created stub $dest"
}

# Symlink for directories
link_dir() {
    local src="$1"
    local dest="$2"

    rm -rf "$dest"
    ln -s "$src" "$dest"
    log "Symlinked $dest → $src"
}

# ==============================================================================
# USER INFO COLLECTION
# ==============================================================================

# Ask for a value on the terminal, offering a default that Enter accepts.
# Reads /dev/tty so prompts still work when this script is piped into bash.
prompt_value() {
    local label="$1" default="$2" reply
    if [ -n "$default" ]; then
        read -rp "$label [$default]: " reply < /dev/tty
    else
        read -rp "$label: " reply < /dev/tty
    fi
    echo "${reply:-$default}"
}

collect_user_info() {
    # GIT_USER_NAME / GIT_USER_EMAIL win; otherwise start from the identity
    # git already has, so a re-run never replaces it with something else.
    local current_name current_email
    current_name="${USER_NAME:-$(git config --global user.name 2>/dev/null || true)}"
    current_email="${USER_EMAIL:-$(git config --global user.email 2>/dev/null || true)}"

    if [ -n "$USER_NAME" ] && [ -n "$USER_EMAIL" ]; then
        log "Using git identity from environment: $USER_NAME <$USER_EMAIL>"
        return
    fi

    # CI has no terminal and no identity to keep, so use a placeholder.
    if [ -n "$CI" ]; then
        USER_NAME="${current_name:-CI User}"
        USER_EMAIL="${current_email:-ci@localhost}"
        log "Using git identity (CI): $USER_NAME <$USER_EMAIL>"
        return
    fi

    # No terminal to ask on: keep whatever git has rather than invent one.
    if ! { : < /dev/tty; } 2>/dev/null; then
        USER_NAME="$current_name"
        USER_EMAIL="$current_email"
        if [ -z "$USER_NAME" ] || [ -z "$USER_EMAIL" ]; then
            warn "No terminal to ask for your git identity; leaving it unset."
            warn "  Set GIT_USER_NAME and GIT_USER_EMAIL, or run configure.sh in a terminal."
        fi
        return
    fi

    echo "============================================================="
    echo -e "${GREEN}User Configuration${NC}"
    echo "============================================================="
    echo "Your name and email for git commits and GPG keys."
    echo "Press Enter to keep the value in brackets. Set GIT_USER_NAME and"
    echo "GIT_USER_EMAIL to skip these prompts."
    echo "============================================================="
    echo ""

    USER_NAME="$(prompt_value "Full name" "$current_name")"
    [ -n "$USER_NAME" ] || error "Name is required."
    USER_EMAIL="$(prompt_value "Email address" "$current_email")"
    [ -n "$USER_EMAIL" ] || error "Email is required."

    echo ""
    log "Configuration: $USER_NAME <$USER_EMAIL>"
    echo ""
}

# ==============================================================================
# OS DETECTION & SYSTEM UPDATES
# ==============================================================================

detect_os() {
    case "$(uname -s)" in
        Linux*)
            if [ -f /etc/NIXOS ]; then
                OS="NixOS"
            else
                OS="Linux"
            fi
            ;;
        Darwin*)    OS="Mac";;
        *)          error "Unsupported OS: $(uname -s)" ;;
    esac
}

install_sys_packages() {
    log "Detected OS: $OS. Updating system and installing base dependencies..."

    if [ "$OS" = "NixOS" ]; then
        log "NixOS detected — system packages are managed by Nix. Skipping."
        ensure_dir "$LOCAL_BIN"
        export PATH="$LOCAL_BIN:$PATH"
        return
    elif [ "$OS" = "Mac" ]; then
        if ! command -v brew &> /dev/null; then
            error "Homebrew is not installed. Please install it first (https://brew.sh/)."
        fi
        # Updates and formula migrations belong to update-all. Even brew update
        # can rebuild unrelated installed tools when a formula moves to a cask.
        export HOMEBREW_NO_AUTO_UPDATE=1
        log "Installing required Homebrew packages (use update-all for upgrades)..."

        # Install Python, Pipx, and Utils
        # Reuse installed formulae; brew install otherwise upgrades them and
        # their dependents, which can trigger lengthy source builds on macOS 14.
        local brew_packages=(python pipx zsh tmux git gnupg pinentry-mac nano fzf fnm)
        # macOS already ships curl with the HTTPS support needed here.
        if ! command -v curl &> /dev/null; then
            brew_packages+=(curl)
        fi
        HOMEBREW_NO_INSTALL_UPGRADE=1 HOMEBREW_NO_INSTALLED_DEPENDENTS_CHECK=1 \
            brew install "${brew_packages[@]}"
        brew install --cask ghostty

        # Add pipx to path immediately for this session
        export PATH="$PATH:$HOME_DIR/Library/Python/3.9/bin"

    elif command -v pacman &> /dev/null; then
        log "Arch Linux detected..."
        sudo pacman -Syu --noconfirm

        # Install base packages
        sudo pacman -S --noconfirm --needed python python-pip python-pipx zsh tmux curl git gnupg tar nano unzip

    elif command -v apk &> /dev/null; then
        log "Alpine Linux detected..."
        sudo apk update && sudo apk upgrade

        # Install base packages (Alpine uses musl, some packages have different names)
        sudo apk add python3 py3-pip py3-pipx zsh tmux curl git gnupg tar nano bash shadow unzip

    elif [ -f /etc/rocky-release ] || command -v dnf &> /dev/null; then
        log "Rocky/Fedora detected..."
        sudo dnf update -y

        if [ -f /etc/rocky-release ]; then
            sudo dnf install -y epel-release
            sudo /usr/bin/crb enable
        fi

        # Rocky's base image includes curl-minimal, which conflicts with curl
        # but already supports the HTTPS downloads used by this script.
        if ! command -v curl &> /dev/null; then
            sudo dnf install -y curl
        fi
        # Node 26+ (installed through fnm) needs libatomic, which Rocky's base
        # image does not include.
        sudo dnf install -y python3-pip zsh tmux git gpg tar nano openssh-clients libatomic unzip
        # EPEL 9 no longer ships pipx, so install it from PyPI.
        if ! command -v pipx &> /dev/null; then
            python3 -m pip install --user --no-warn-script-location pipx
        fi

    elif command -v apt-get &> /dev/null; then
        log "Debian/Ubuntu detected..."
        sudo apt-get update && sudo apt-get upgrade -y
        sudo apt-get install -y python3 python3-pip python3-venv pipx zsh tmux curl git gpg tar nano unzip
    else
        error "No supported package manager found (supported: brew, pacman, apk, dnf, apt-get)."
    fi

    # Ensure pipx path is set for the script execution
    ensure_dir "$LOCAL_BIN"
    export PATH="$LOCAL_BIN:$PATH"
    pipx ensurepath
}

# ==============================================================================
# PYTHON TOOLS (PIPX)
# ==============================================================================

install_python_tools() {
    if [ "$OS" = "NixOS" ]; then
        log "NixOS detected — Python tools are managed by Nix. Skipping."
        return
    fi

    log "Installing Python tools via pipx..."

    # Check if pipx works, if not, warn.
    if ! command -v pipx &> /dev/null; then
        warn "pipx not found in path. Attempting fallback or ensuring path."
    fi

    pipx install pre-commit
}

# ==============================================================================
# NODE.JS & TOOLS
# ==============================================================================

setup_node() {
    if [ "$OS" = "NixOS" ]; then
        log "NixOS detected — Node.js is managed by Nix. Skipping."
        return
    fi

    log "Setting up Node.js (fnm), pnpm, and Claude CLI..."

    # 1. Install fnm if missing (Homebrew already installs it on macOS).
    # The installer needs unzip, which install_sys_packages provides.
    if ! command -v fnm &> /dev/null; then
        log "Installing fnm..."
        curl -fsSL https://fnm.vercel.app/install | bash -s -- --install-dir "$LOCAL_BIN" --skip-shell
    else
        log "fnm already installed."
    fi

    # 2. Load fnm into this session so node and npm resolve below
    eval "$(fnm env --shell bash)"

    # 3. Install the latest LTS and make it the default, also when a newer LTS ships
    log "Installing latest LTS Node.js..."
    fnm install --lts
    fnm default lts-latest
    fnm use lts-latest

    if [ -d "$HOME_DIR/.nvm" ]; then
        warn "nvm is no longer used. Reinstall any global npm packages you need under fnm, then remove ~/.nvm."
    fi

    # 4. Install Global Tools
    log "Installing global npm packages: pnpm..."
    npm install -g --allow-scripts=pnpm pnpm

    # 5. Install Claude Code (skip in CI - external dependency)
    if [ -n "$CI" ]; then
        log "Skipping Claude Code installation in CI environment."
    elif [ -x "$HOME_DIR/.local/bin/claude" ]; then
        # The native install updates itself; a second copy would shadow or be shadowed by it.
        log "Claude Code native installation found; skipping."
    elif [ "$OS" = "Mac" ]; then
        log "Installing Claude Code via Homebrew Cask..."
        brew install --cask claude-code
    else
        log "Installing Claude Code via script (Linux fallback)..."
        curl -fsSL https://claude.ai/install.sh | bash
    fi
}

# ==============================================================================
# ZSH & DOTFILES
# ==============================================================================

setup_zed_cli() {
    [ "$OS" = "Mac" ] || return 0

    local cli
    for cli in /Applications/Zed.app/Contents/MacOS/cli "$HOME_DIR/Applications/Zed.app/Contents/MacOS/cli"; do
        if [ -x "$cli" ]; then
            local dest="$LOCAL_BIN/zed"
            if [ -e "$dest" ] && [ ! -L "$dest" ]; then
                warn "$dest already exists; leaving it unchanged."
                return
            fi
            ensure_dir "$LOCAL_BIN"
            ln -sfn "$cli" "$dest"
            log "Linked Zed CLI at $dest"
            return
        fi
    done

    log "Zed is not installed; skipping CLI setup."
}

setup_dotfiles() {
    log "Setting up dotfiles..."

    # Create completions directory (ZSH only)
    ensure_dir "$HOME_DIR/.zsh/completions"

    # Create .zshrc stub that sources the shared dotfiles config
    ZSHRC_STUB="# Source shared dotfiles configuration
source \"\${DOTFILES_DIR:-\$HOME/.dotfiles}/.zshrc\"

# Machine-specific overrides below"

    # The marker must match text in the stub, which writes ${DOTFILES_DIR:-$HOME/.dotfiles}.
    create_stub "$HOME_DIR/.zshrc" "$ZSHRC_STUB" "# Source shared dotfiles configuration"

    # Link Oh My Zsh directory
    if [ -d "$SCRIPT_DIR/ohmyzsh" ]; then
        link_dir "$SCRIPT_DIR/ohmyzsh" "$HOME_DIR/.oh-my-zsh"
    else
        log "Cloning Oh My Zsh..."
        git clone https://github.com/ohmyzsh/ohmyzsh.git "$HOME_DIR/.oh-my-zsh"
    fi

    # Install Plugins
    ZSH_CUSTOM="${ZSH_CUSTOM:-$HOME_DIR/.oh-my-zsh/custom}"

    log "Installing ZSH plugins/themes..."

    # Helper to clone only if not exists
    clone_plugin() {
        local url=$1
        local dest=$2
        if [ ! -d "$dest" ]; then
            git clone --depth=1 "$url" "$dest"
        else
            log "Plugin at $dest already exists."
        fi
    }

    # Link powerlevel10k from dotfiles submodule instead of cloning
    ensure_dir "$ZSH_CUSTOM/themes"
    if [ -d "$SCRIPT_DIR/powerlevel10k" ]; then
        link_dir "$SCRIPT_DIR/powerlevel10k" "$ZSH_CUSTOM/themes/powerlevel10k"
    else
        clone_plugin "https://github.com/romkatv/powerlevel10k" "$ZSH_CUSTOM/themes/powerlevel10k"
    fi

    clone_plugin "https://github.com/zsh-users/zsh-autosuggestions" "$ZSH_CUSTOM/plugins/zsh-autosuggestions"
    clone_plugin "https://github.com/zsh-users/zsh-syntax-highlighting.git" "$ZSH_CUSTOM/plugins/zsh-syntax-highlighting"
}

# ==============================================================================
# GPG SETUP
# ==============================================================================

setup_gpg() {
    log "Configuring GPG..."
    ensure_dir "$HOME_DIR/.gnupg"
    chmod 700 "$HOME_DIR/.gnupg"

    if [ "$OS" = "Mac" ]; then
        log "Setting up GPG for macOS with pinentry-mac..."

        # Configure gpg-agent to use pinentry-mac
        PINENTRY_PATH="$(command -v pinentry-mac)"
        if [ -n "$PINENTRY_PATH" ]; then
            echo "pinentry-program $PINENTRY_PATH" >| "$HOME_DIR/.gnupg/gpg-agent.conf"
            log "Configured pinentry-mac at: $PINENTRY_PATH"
        else
            warn "pinentry-mac not found. GPG signing may not work correctly."
        fi

        # Restart gpg-agent to pick up new config
        killall gpg-agent 2>/dev/null || true
    fi

    # Set correct permissions on gnupg directory
    chmod 600 "$HOME_DIR/.gnupg/"* 2>/dev/null || true

    # Skip interactive GPG key setup in CI or non-interactive mode
    if [ -n "$CI" ] || [ ! -t 0 ]; then
        log "Skipping GPG key generation (non-interactive mode)."
        return
    fi

    # Check if user already has a GPG key
    if gpg --list-secret-keys --keyid-format LONG 2>/dev/null | grep -q "sec"; then
        log "Existing GPG key found. Skipping key generation."
        return
    fi

    # Interactive GPG key generation
    echo "============================================================="
    echo -e "${GREEN}GPG Key Setup${NC}"
    echo "============================================================="
    echo "No GPG signing key found. To enable signed commits, you need to:"
    echo ""
    echo "  1. Generate a GPG key by running:"
    echo -e "     ${YELLOW}gpg --full-generate-key${NC}"
    echo ""
    echo "  2. Get your key ID by running:"
    echo -e "     ${YELLOW}gpg --list-secret-keys --keyid-format LONG${NC}"
    echo "     (Look for the ID after 'sec   ed25519/' or 'sec   rsa4096/')"
    echo ""
    echo "  3. Configure git to use your key:"
    echo -e "     ${YELLOW}git config --global user.signingkey <YOUR_KEY_ID>${NC}"
    echo ""
    echo "  4. Export your public key to add to GitHub:"
    echo -e "     ${YELLOW}gpg --armor --export <YOUR_KEY_ID> | pbcopy${NC}"
    echo ""
    echo "============================================================="
    echo ""
    read -p "Would you like to generate a GPG key now? [y/N] " -n 1 -r
    echo ""

    if [[ $REPLY =~ ^[Yy]$ ]]; then
        log "Generating GPG key for: $USER_NAME <$USER_EMAIL>"

        # Generate key using batch mode with collected user info
        gpg --batch --gen-key <<EOF
Key-Type: eddsa
Key-Curve: ed25519
Key-Usage: sign
Subkey-Type: ecdh
Subkey-Curve: cv25519
Subkey-Usage: encrypt
Name-Real: $USER_NAME
Name-Email: $USER_EMAIL
Expire-Date: 0
%commit
EOF

        echo ""
        log "Listing your GPG keys..."
        gpg --list-secret-keys --keyid-format LONG

        # Extract the key ID automatically
        GPG_KEY_ID=$(gpg --list-secret-keys --keyid-format LONG "$USER_EMAIL" 2>/dev/null | grep "sec" | head -1 | sed -E 's/.*\/([A-F0-9]+).*/\1/')

        if [ -n "$GPG_KEY_ID" ]; then
            git config --global user.signingkey "$GPG_KEY_ID"
            log "Configured git to use signing key: $GPG_KEY_ID"

            echo ""
            read -p "Copy public key to clipboard for GitHub? [y/N] " -n 1 -r
            echo ""
            if [[ $REPLY =~ ^[Yy]$ ]]; then
                if [ "$OS" = "Mac" ]; then
                    gpg --armor --export "$GPG_KEY_ID" | pbcopy
                    log "Public key copied to clipboard. Add it to GitHub at: https://github.com/settings/keys"
                else
                    gpg --armor --export "$GPG_KEY_ID" | xclip -selection clipboard 2>/dev/null || \
                    gpg --armor --export "$GPG_KEY_ID" | xsel --clipboard 2>/dev/null || \
                    { log "Public key:"; gpg --armor --export "$GPG_KEY_ID"; }
                fi
            fi
        else
            warn "Could not automatically detect GPG key ID. Run 'gpg --list-secret-keys --keyid-format LONG' to find it."
        fi
    else
        log "Skipping GPG key generation. You can run 'gpg --full-generate-key' later."
    fi
}

# ==============================================================================
# SSH & GIT
# ==============================================================================

setup_ssh_git() {
    log "Configuring SSH and Git..."
    ensure_dir "$HOME_DIR/.ssh"

    # Create gitconfig stub (include shared config, local settings go after)
    GITCONFIG_STUB="[include]
	path = ~/.dotfiles/.gitconfig"

    create_stub "$HOME_DIR/.gitconfig" "$GITCONFIG_STUB" ".dotfiles/.gitconfig"

    # Set user info (writes to local ~/.gitconfig, overriding shared defaults)
    if [ -n "$USER_NAME" ] && [ -n "$USER_EMAIL" ]; then
        git config --global user.name "$USER_NAME"
        git config --global user.email "$USER_EMAIL"
        log "Set git user: $USER_NAME <$USER_EMAIL>"
    fi

    # Set GPG program path dynamically (works across all platforms)
    GPG_PATH="$(command -v gpg)"
    if [ -n "$GPG_PATH" ]; then
        git config --global gpg.program "$GPG_PATH"
        log "Set gpg.program to: $GPG_PATH"
    fi

    # Create SSH config stub (Include must come before Host blocks)
    SSHCONFIG_STUB="Include ~/.dotfiles/ssh_config

# Machine-specific hosts below"

    create_stub "$HOME_DIR/.ssh/config" "$SSHCONFIG_STUB" ".dotfiles/ssh_config"

    # Authorized keys from GitHub are handled by setup_ssh_key_sync() with deduplication

    # Generate Host Key if missing
    if [ ! -f "$HOME_DIR/.ssh/id_ed25519" ]; then
        log "Generating new SSH key..."
        ssh-keygen -t ed25519 -f "$HOME_DIR/.ssh/id_ed25519" -C "josiah@$(hostname)" -N ""
        eval "$(ssh-agent -s)"
        ssh-add "$HOME_DIR/.ssh/id_ed25519"
        cat "$HOME_DIR/.ssh/id_ed25519.pub" >> "$HOME_DIR/.ssh/authorized_keys"
    fi
}

# ==============================================================================
# SSH KEY SYNC CRON
# ==============================================================================

setup_ssh_key_sync() {
    log "Setting up SSH key sync cronjob..."

    # Install the sync script
    if [ -f "$SCRIPT_DIR/scripts/sync-ssh-keys.sh" ]; then
        cp "$SCRIPT_DIR/scripts/sync-ssh-keys.sh" "$LOCAL_BIN/sync-ssh-keys"
        chmod +x "$LOCAL_BIN/sync-ssh-keys"
        log "Installed sync-ssh-keys to $LOCAL_BIN/"
    else
        warn "sync-ssh-keys.sh not found in scripts/. Skipping SSH key sync setup."
        return
    fi

    # Ensure log directory exists
    ensure_dir "$HOME_DIR/.local/log"

    # Define cron job (every 6 hours)
    CRON_JOB="0 */6 * * * $LOCAL_BIN/sync-ssh-keys >> $HOME_DIR/.local/log/ssh-key-sync.log 2>&1"
    CRON_MARKER="# dotfiles-ssh-key-sync"

    # Skip cron setup in CI or if crontab not available
    if [ -n "$CI" ]; then
        log "Skipping cron setup (CI environment detected)."
    elif ! command -v crontab &> /dev/null; then
        log "Skipping cron setup (crontab not available)."
    elif crontab -l 2>/dev/null | grep -q "$CRON_MARKER"; then
        log "SSH key sync cron job already installed."
    else
        # Add cron job
        (crontab -l 2>/dev/null || true; echo "$CRON_JOB $CRON_MARKER") | crontab -
        log "Installed SSH key sync cron job (runs every 6 hours)."
    fi

    # Run sync immediately (uses the new deduplicating script)
    log "Running initial SSH key sync..."
    "$LOCAL_BIN/sync-ssh-keys" || warn "Initial sync failed (network issue?)"
}

# ==============================================================================
# RUST TOOLS
# ==============================================================================

setup_rust() {
    if [ "$OS" = "NixOS" ]; then
        log "NixOS detected — Rust tools are managed by Nix. Skipping."
        return
    fi

    log "Setting up Rust tooling..."

    ensure_dir "$LOCAL_BIN"

    # Install Rustup and Rust
    if ! command -v cargo &> /dev/null; then
        log "Installing Rust via rustup..."
        curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y
        . "$HOME_DIR/.cargo/env"
    fi

    # Install stable toolchain with rust-src
    log "Installing stable toolchain with rust-src..."
    rustup toolchain install stable
    rustup default stable
    rustup component add rust-src

    # Install nightly toolchain with rust-src
    log "Installing nightly toolchain with rust-src..."
    rustup toolchain install nightly
    rustup component add rust-src --toolchain nightly

    # Install binstall
    if ! command -v cargo-binstall &> /dev/null; then
        curl -L --proto '=https' --tlsv1.2 -sSf https://raw.githubusercontent.com/cargo-bins/cargo-binstall/main/install-from-binstall-release.sh | bash
    fi

    # Define tools: "PackageName:BinaryName"
    # If binary name is same as package, just put "PackageName"
    tools=(
        "bat"
        "cargo-autoinherit"
        "cargo-expand"
        "cargo-semver-checks"
        "cargo-tarpaulin"
        "cargo-udeps"
        "cargo-workspaces"
        "ripgrep:rg"
        "tokei"
        "cargo-mutants"
        "just"
        "cargo-deny"
        "cargo-insta"
        "cargo-release"
    )

    for item in "${tools[@]}"; do
        # Split by colon
        PACKAGE="${item%%:*}"
        BINARY="${item##*:}"

        log "Installing Rust tool: $PACKAGE..."

        # cargo-mutants' GNU release requires a newer glibc than Ubuntu 22.04
        # and Rocky 9. Use its static musl build on Linux.
        if [ "$PACKAGE" = "cargo-mutants" ] && [ "$OS" = "Linux" ]; then
            local rust_host
            rust_host="$(rustc -vV | sed -n 's/^host: //p')"
            local attempt
            for attempt in 1 2 3; do
                if cargo binstall --no-confirm --targets "${rust_host/-gnu/-musl}" \
                    --disable-strategies compile --maximum-resolution-timeout 90 "$PACKAGE"; then
                    break
                fi
                [ "$attempt" -lt 3 ] || error "Could not download $PACKAGE after three attempts."
                warn "Retrying $PACKAGE download..."
                sleep 5
            done
        else
            cargo binstall --no-confirm "$PACKAGE"
        fi

        # Move binary to local bin to survive rustup uninstall
        if [ -f "$HOME_DIR/.cargo/bin/$BINARY" ]; then
            mv -f "$HOME_DIR/.cargo/bin/$BINARY" "$LOCAL_BIN/$BINARY"
        else
            warn "Could not find installed binary for $PACKAGE at $HOME_DIR/.cargo/bin/$BINARY"
            continue
        fi

        # Generate completions (ZSH ONLY)
        # Note: We execute the moved binary from LOCAL_BIN
        local EXE="$LOCAL_BIN/$BINARY"

        case "$PACKAGE" in
            bat)
                "$EXE" --completion zsh >| "$HOME_DIR/.zsh/completions/_bat"
                ;;
            ripgrep)
                "$EXE" --generate=complete-zsh >| "$HOME_DIR/.zsh/completions/_rg"
                ;;
            cargo-mutants)
                "$EXE" mutants --completions zsh >| "$HOME_DIR/.zsh/completions/_mutants"
                ;;
            just)
                "$EXE" --completions zsh >| "$HOME_DIR/.zsh/completions/_just"
                ;;
        esac
    done

    # Generate rustup and cargo completions
    log "Generating rustup and cargo shell completions..."
    rustup completions zsh >| "$HOME_DIR/.zsh/completions/_rustup"
    rustup completions zsh cargo >| "$HOME_DIR/.zsh/completions/_cargo"

    # Clean up cargo-binstall (no longer needed after installs)
    cargo uninstall cargo-binstall || true

    log "Rust setup complete. Installed toolchains:"
    rustup show
}

# ==============================================================================
# DISK SAVER
# ==============================================================================

setup_disk_saver() {
    if [ "$OS" = "NixOS" ]; then
        log "Skipping disk-saver (managed by Nix)."
        return
    fi

    install_disk_saver "$LOCAL_BIN/disk-saver"
    log "disk-saver installed. Run 'disk-saver config init' to configure it, then 'disk-saver schedule install' to enable cleanup."
}

# ==============================================================================
# FIREFOX LINK ROUTER
# ==============================================================================

# Create a Firefox profile at Profiles/<label> if it doesn't already exist.
# Firefox's -CreateProfile takes a single "<name> <dir>" string and splits on
# the first space, so the spaces in the "Application Support" path are fine as
# long as <label> itself has none. Guarding on the directory keeps this
# idempotent and never disturbs a profile that's already there.
ensure_ff_profile() {
    local label="$1"
    local ff_bin="$2"
    local dir="$3/$label"

    if [ -d "$dir" ]; then
        log "Firefox profile '$label' already exists."
        return
    fi

    log "Creating Firefox profile '$label' at $dir..."
    "$ff_bin" -CreateProfile "$label $dir" > /dev/null 2>&1 \
        || warn "Could not create Firefox profile '$label'."
}

# Install firefox-link-router (https://github.com/josiahbull/ff-router): a
# macOS-only "default browser" that opens each link in the right Firefox
# profile. It has no meaning on other systems (there is no LaunchServices
# default-browser to take over), so elsewhere we only note that it exists.
setup_ff_router() {
    if [ "$OS" != "Mac" ]; then
        warn "Not installing firefox-link-router: it is macOS-only."
        warn "  It could be installed here if you want per-profile link routing —"
        warn "  see https://github.com/josiahbull/ff-router."
        return
    fi

    # The installer supports piped setup; only CI should skip GUI registration.
    if [ -n "$CI" ]; then
        log "Skipping firefox-link-router (CI)."
        return
    fi

    log "Setting up firefox-link-router..."

    local ff_app="/Applications/Firefox.app"
    local ff_bin="$ff_app/Contents/MacOS/firefox"
    local profiles_dir="$HOME_DIR/Library/Application Support/Firefox/Profiles"
    local shared_config="$SCRIPT_DIR/.ff-router.toml"
    local config_dest="$HOME_DIR/.ff-router.toml"

    # ff-router routes to Firefox profiles, so Firefox itself is a prerequisite.
    if [ ! -d "$ff_app" ]; then
        log "Installing Firefox (required by firefox-link-router)..."
        if ! brew install --cask firefox; then
            error "Could not install Firefox (required by firefox-link-router)."
        fi
    fi

    # Create the profiles the config routes to, if they aren't set up already.
    ensure_dir "$profiles_dir"
    ensure_ff_profile "home" "$ff_bin" "$profiles_dir"
    ensure_ff_profile "work" "$ff_bin" "$profiles_dir"
    ensure_ff_profile "default" "$ff_bin" "$profiles_dir"

    # Install a local stub that pulls in the shared config via `extends`. The
    # shared file ($shared_config) lives in this repo, so general updates are
    # made there, committed, and pulled on every machine; per-machine tweaks go
    # in the stub below the extends line and are never committed. create_stub
    # only writes when the file isn't already a stub (backing up a pre-existing
    # real config), so local overrides survive re-runs — same pattern as the
    # .gitconfig / ssh_config stubs above.
    if [ -f "$shared_config" ]; then
        FFROUTER_STUB="# firefox-link-router config (local, per-machine, untracked).
# Shared defaults come from the dotfiles repo via \`extends\`; edit
# ~/.dotfiles/.ff-router.toml for changes you want on every machine, commit,
# and pull. Put machine-specific overrides below the extends line.
extends = \"~/.dotfiles/.ff-router.toml\"

# Machine-specific overrides below (optional), e.g.:
# [[rule]]
# profile = \"work\"
# globs = [\"*://*.internal.example/*\"]"

        create_stub "$config_dest" "$FFROUTER_STUB" ".dotfiles/.ff-router.toml"
    else
        warn "Shared ff-router config missing at $shared_config; leaving ~/.ff-router.toml as-is."
    fi

    # Obtain the installer, then run it non-interactively. It downloads the
    # matching ff-router release binary, assembles "Firefox Router.app" into
    # ~/Applications, registers it with Launch Services, installs the login
    # LaunchAgent, and asks macOS to make it the default browser (a GUI prompt
    # you must accept).
    #
    # FF_ROUTER_INSTALLER and FF_ROUTER_BIN can select local development builds.
    install_ff_router

}

# Install Tinycast (https://tinycast.dev/), a launcher, and apply the settings
# in tinycast.plist. Run `tinycast-settings export` to save changes made in the
# app back to the repo.
setup_tinycast() {
    if [ "$OS" != "Mac" ]; then
        return
    fi

    # The cask requires Apple Silicon and macOS 26 or later.
    if [ "$(uname -m)" != "arm64" ] || [ "$(sw_vers -productVersion | cut -d. -f1)" -lt 26 ]; then
        warn "Not installing Tinycast: it needs Apple Silicon and macOS 26 or later."
        return
    fi

    if [ ! -d "/Applications/Tinycast.app" ]; then
        log "Installing Tinycast..."
        if ! brew install --cask tinycast; then
            warn "Could not install Tinycast; skipping its settings."
            return
        fi
    fi

    log "Applying Tinycast settings..."
    "$SCRIPT_DIR/scripts/tinycast-settings" apply
}

# ==============================================================================
# MAIN EXECUTION
# ==============================================================================

main() {
    # Check args
    if [ "$#" -ne 0 ]; then
        echo "Usage: $0"
        exit 1
    fi

    # Sanity checks
    if [ ! -d "$HOME" ]; then
        error "\$HOME does not exist."
    fi

    log "Starting installation from: $SCRIPT_DIR"

    detect_os
    collect_user_info
    install_sys_packages
    install_python_tools
    setup_node
    setup_dotfiles
    setup_zed_cli
    setup_gpg
    setup_ssh_git
    setup_ssh_key_sync
    setup_rust
    setup_disk_saver
    setup_ff_router
    setup_tinycast

    # Change Shell (skip in CI/non-interactive - requires PAM authentication)
    if [ "$OS" = "NixOS" ]; then
        log "Skipping shell change (managed by NixOS configuration)."
    elif [ -z "$CI" ] && [ -t 0 ] && [ "$SHELL" != "$(command -v zsh)" ]; then
        log "Changing shell to zsh..."
        chsh -s "$(command -v zsh)"
    elif [ -n "$CI" ] || [ ! -t 0 ]; then
        log "Skipping shell change (non-interactive mode)."
    fi

    log "Installation Complete! Please restart your terminal."
}

main "$@"

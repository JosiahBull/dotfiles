# shellcheck disable=SC1090,SC2034,SC1091,SC2148,SC2296,SC2296

# Dotfiles location
export DOTFILES_DIR="${DOTFILES_DIR:-$HOME/.dotfiles}"

export fpath=("$HOME/.zsh/completions" "${fpath[@]}")

alias nzrc='nano $DOTFILES_DIR/.zshrc'
alias szrc="source ~/.zshrc"
alias nsrc='nano $DOTFILES_DIR/ssh_config'

if [[ -r "${XDG_CACHE_HOME:-$HOME/.cache}/p10k-instant-prompt-${(%):-%n}.zsh" ]]; then
  source "${XDG_CACHE_HOME:-$HOME/.cache}/p10k-instant-prompt-${(%):-%n}.zsh"
fi

export ZSH="$HOME/.oh-my-zsh"
HISTSIZE=100000
SAVEHIST=100000

ZSH_THEME="powerlevel10k/powerlevel10k"

PROMPT_EOL_MARK=""
HYPHEN_INSENSITIVE="true"
DISABLE_AUTO_UPDATE="true"
ENABLE_CORRECTION="true"
COMPLETION_WAITING_DOTS="true"

ZSH_AUTOSUGGEST_HIGHLIGHT_STYLE='fg=#999'
ZSH_AUTOSUGGEST_STRATEGY=(completion)

plugins=(
    git
    grc
    cp
    urltools
    tmux
    universalarchive
    sudo
    rsync
    zsh-syntax-highlighting
    rust
)

source "$ZSH/oh-my-zsh.sh"

# Source p10k from dotfiles directory
[[ -f "$DOTFILES_DIR/.p10k.zsh" ]] && source "$DOTFILES_DIR/.p10k.zsh"
ZSH_AUTOSUGGEST_USE_ASYNC="true"

setopt nocorrectall; setopt correct

# Scripts from dotfiles, then local bin
export PATH="$DOTFILES_DIR/scripts:$DOTFILES_DIR/scripts/partly:$HOME/.local/bin:$PATH"

GPG_TTY="$(tty)"
export GPG_TTY

if [ -f "$HOME/.cargo/env" ]; then
  . "$HOME/.cargo/env"
fi

# fnm puts the default Node on PATH (a few ms, unlike nvm) and switches
# versions on cd into a project with .nvmrc, .node-version or package.json engines.
if command -v fnm &> /dev/null; then
  eval "$(fnm env --use-on-cd --version-file-strategy=recursive --shell zsh)"
fi

# After PATH is set, since aliases check which tools are installed.
source "$DOTFILES_DIR/.zsh_aliases"

export NODE_OPTIONS="--max-old-space-size=8192 --no-deprecation"
export CLAUDE_CODE_MAX_OUTPUT_TOKENS=64000

if command -v direnv &> /dev/null; then
  eval "$(direnv hook zsh)"
fi

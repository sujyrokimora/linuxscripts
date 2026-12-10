#!/usr/bin/env bash
#
# setup_python.sh — install any Python version alongside the system Python
# (using uv) and optionally create a virtual environment with it.
#
# Usage:
#   ./setup_python.sh <version> [options]
#
# Examples:
#   ./setup_python.sh 3.10                     # just install Python 3.10
#   ./setup_python.sh 3.10 --venv              # + create .venv with 3.10 and install requirements.txt
#   ./setup_python.sh 3.14 --venv .venv314     # + create .venv314 with 3.14
#   ./setup_python.sh 3.12 --venv --no-req     # create .venv but skip requirements.txt
#
# Options:
#   --venv [DIR]   Create a virtual environment (default DIR: .venv) in the current folder
#   --no-req       Don't install requirements.txt into the venv
#   --force        Recreate the venv if it already exists
#   -h, --help     Show this help
#
# The system Python is never touched.

set -euo pipefail

usage() { sed -n '3,22p' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-0}"; }

info() { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33mWarning:\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31mError:\033[0m %s\n' "$*" >&2; exit 1; }

# ---------- parse arguments ----------
[[ $# -eq 0 ]] && usage 1

VERSION=""
VENV_DIR=""
INSTALL_REQ=1
FORCE=0

while [[ $# -gt 0 ]]; do
    case "$1" in
        -h|--help) usage 0 ;;
        --venv)
            if [[ $# -gt 1 && "$2" != -* ]]; then VENV_DIR="$2"; shift
            else VENV_DIR=".venv"; fi ;;
        --no-req) INSTALL_REQ=0 ;;
        --force)  FORCE=1 ;;
        -*) die "Unknown option: $1 (see --help)" ;;
        *)
            [[ -n "$VERSION" ]] && die "Only one version at a time (got '$VERSION' and '$1')"
            VERSION="$1" ;;
    esac
    shift
done

[[ -z "$VERSION" ]] && die "No Python version given, e.g. ./setup_python.sh 3.10"
[[ "$VERSION" =~ ^3\.[0-9]+(\.[0-9]+)?$ ]] || die "'$VERSION' doesn't look like a Python version (e.g. 3.10 or 3.10.14)"

# ---------- make sure uv is installed ----------
export PATH="$HOME/.local/bin:$PATH"

if ! command -v uv >/dev/null 2>&1; then
    info "uv not found, installing it..."
    if command -v pacman >/dev/null 2>&1; then
        sudo pacman -S --needed --noconfirm uv
    elif command -v curl >/dev/null 2>&1; then
        curl -LsSf https://astral.sh/uv/install.sh | sh
    elif command -v wget >/dev/null 2>&1; then
        wget -qO- https://astral.sh/uv/install.sh | sh
    else
        die "Need curl or wget to install uv"
    fi
    command -v uv >/dev/null 2>&1 || die "uv installed but not on PATH; open a new terminal and retry"
fi
info "Using $(uv --version)"

# ---------- install Python ----------
info "Installing Python $VERSION (skipped if already installed)..."
uv python install "$VERSION"

PY_PATH="$(uv python find --system "$VERSION")"
info "Python $VERSION is at: $PY_PATH"

# ---------- optional venv ----------
if [[ -n "$VENV_DIR" ]]; then
    if [[ -d "$VENV_DIR" ]]; then
        if [[ $FORCE -eq 1 ]]; then
            warn "Removing existing $VENV_DIR (--force)"
            rm -rf -- "$VENV_DIR"
        else
            die "$VENV_DIR already exists. Use --force to recreate it, or pick another name: --venv .venv${VERSION//./}"
        fi
    fi

    info "Creating virtual environment $VENV_DIR with Python $VERSION..."
    uv venv --python "$VERSION" "$VENV_DIR"

    if [[ $INSTALL_REQ -eq 1 ]]; then
        if [[ -f requirements.txt ]]; then
            info "Installing requirements.txt into $VENV_DIR..."
            VIRTUAL_ENV="$PWD/$VENV_DIR" uv pip install -r requirements.txt
        else
            warn "No requirements.txt in $(pwd), skipping package install"
        fi
    fi
fi

# ---------- summary ----------
echo
info "Done."
printf "  %-17s%s\n" "Python $VERSION:" "$PY_PATH"
if [[ -n "$VENV_DIR" ]]; then
    echo "  Activate:        source $VENV_DIR/bin/activate"
    echo "  PyCharm:         Add Interpreter → Add Local Interpreter → Select existing → $PWD/$VENV_DIR/bin/python"
else
    echo "  New venv:        uv venv --python $VERSION .venv"
    echo "  PyCharm:         use the path above as the base interpreter"
fi
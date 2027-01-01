#!/bin/bash
# Sets up a PyWSGIRef site on PythonAnywhere that syncs with GitHub.
#
# Before running:
#   1. Create the web app: Web tab > Add a new web app > Manual configuration
#   2. Put this file and wsgi.py in the same folder on PythonAnywhere
#
# Usage:
#   bash setup.sh           start, or continue where you left off
#   bash setup.sh --reset   forget saved answers and the saved token first
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TEMPLATE="$HERE/wsgi.py"
SETTINGS="$HOME/.pywsgiref_setup"
CREDENTIALS="$HOME/.git-credentials"
HELPER="store --file=$CREDENTIALS"
MARKER="# Created by setup.sh"

fail() {
    echo "ERROR: $*" >&2
    echo "Your answers are saved. Run 'bash setup.sh' again to continue." >&2
    exit 1
}

# --- Saved answers (the token is stored separately, in $CREDENTIALS) ---
get() { sed -n "s/^$1=//p" "$SETTINGS" | tail -n1; }

put() {
    local others
    others="$(grep -v "^$1=" "$SETTINGS" || true)"
    { [ -z "$others" ] || printf '%s\n' "$others"; printf '%s=%s\n' "$1" "$2"; } > "$SETTINGS"
}

# ask KEY "Question" "default" check_function
# Skips questions that were already answered, unless EDIT=1.
ask() {
    local key="$1" question="$2" default="$3" check="$4" saved answer
    saved="$(get "$key")"
    if [ -n "$saved" ] && [ "$EDIT" = 0 ]; then return; fi
    default="${saved:-$default}"
    while true; do
        read -rp "$question${default:+ [$default]}: " answer || fail "Stopped."
        # CLEAN is set by the check function
        if "$check" "${answer:-$default}"; then put "$key" "$CLEAN"; return; fi
    done
}

check_slug() {
    CLEAN="${1#https://github.com/}"; CLEAN="${CLEAN%/}"; CLEAN="${CLEAN%.git}"
    [[ "$CLEAN" =~ ^[A-Za-z0-9-]+/[A-Za-z0-9._-]+$ ]] || { echo "  Enter it as owner/name"; return 1; }
}
check_user() {
    CLEAN="$1"
    [[ "$CLEAN" =~ ^[A-Za-z0-9_-]+$ ]] || { echo "  That is not a valid GitHub username"; return 1; }
}
check_email() {
    CLEAN="$1"
    [[ "$CLEAN" =~ ^[^[:space:]@]+@[^[:space:]@]+$ ]] || { echo "  That is not a valid email"; return 1; }
}
check_main() {
    CLEAN="${1%.py}.py"
    [[ "$CLEAN" =~ ^[A-Za-z_][A-Za-z0-9_]*\.py$ ]] \
        || { echo "  Use a file in the repo's top folder, with only letters, numbers and _ in its name"; return 1; }
}
check_python() {
    CLEAN="${1#python}"
    command -v "python$CLEAN" >/dev/null || { echo "  python$CLEAN is not installed here"; return 1; }
    "python$CLEAN" -c 'import sys; sys.exit(sys.version_info < (3, 11))' \
        || { echo "  PyWSGIRef needs Python 3.11 or newer"; return 1; }
}
check_data() {
    CLEAN="$1"
    [ "$CLEAN" = "." ] || CLEAN="${CLEAN%/}"
    [[ "$CLEAN" =~ ^[A-Za-z0-9._/-]+$ && "$CLEAN" != /* && "$CLEAN" != *..* ]] \
        || { echo "  Use a folder inside the repo, such as data"; return 1; }
}
check_wsgi() {
    CLEAN="$1"
    [ -f "$CLEAN" ] || { echo "  That file does not exist"; return 1; }
}

# --- GitHub token ---
has_token() {
    printf 'protocol=https\nhost=github.com\nusername=%s\n\n' "$GH_USER" \
        | git credential-store --file="$CREDENTIALS" get | grep -q '^password='
}
ask_token() {
    local token hint=""
    if has_token; then hint=" (Enter keeps the saved one)"; fi
    while true; do
        read -rsp "GitHub token, hidden while you type$hint: " token || fail "Stopped."
        echo
        if [ -n "$token" ]; then break; fi
        if [ -n "$hint" ]; then return; fi
        echo "  A token is required"
    done
    printf 'protocol=https\nhost=github.com\nusername=%s\npassword=%s\n\n' "$GH_USER" "$token" \
        | git credential-store --file="$CREDENTIALS" store
}
# Runs git with the saved login
git_login() {
    git -c credential.helper= -c credential.helper="$HELPER" \
        -c "credential.https://github.com.username=$GH_USER" "$@"
}

# --- Start ---
if [ "${1:-}" = "--reset" ]; then
    OLD_USER="$([ -f "$SETTINGS" ] && get GH_USER || true)"
    if [ -n "$OLD_USER" ] && [ -f "$CREDENTIALS" ]; then
        printf 'protocol=https\nhost=github.com\nusername=%s\n\n' "$OLD_USER" \
            | git credential-store --file="$CREDENTIALS" erase
    fi
    : > "$SETTINGS"
    echo "Saved answers cleared."
fi
touch "$SETTINGS" "$CREDENTIALS"
chmod 600 "$SETTINGS" "$CREDENTIALS"
export GIT_TERMINAL_PROMPT=0

[ -f "$TEMPLATE" ] || fail "wsgi.py must be in the same folder as setup.sh."

# --- Offer to reuse earlier answers ---
EDIT=0
if [ -s "$SETTINGS" ]; then
    echo "Found answers from an earlier run:"
    for ITEM in "SLUG:GitHub repo" "GH_USER:GitHub username" "GH_EMAIL:Email" \
                "MAIN_FILE:Main file" "PY_VERSION:Python version" "DATA:Folder to save"; do
        VALUE="$(get "${ITEM%%:*}")"
        printf '  %-16s %s\n' "${ITEM#*:}" "${VALUE:-(not answered yet)}"
    done
    read -rp "Keep them? [Y/n] " ANSWER || fail "Stopped."
    if [[ "$ANSWER" =~ ^[Nn] ]]; then EDIT=1; fi
fi

# --- Questions ---
ask SLUG "GitHub repo (owner/name)" "" check_slug
ask GH_USER "GitHub username" "" check_user
GH_USER="$(get GH_USER)"
if [ "$EDIT" = 1 ] || [ "$(get TOKEN_PROBLEM)" = yes ] || ! has_token; then
    ask_token
    put TOKEN_PROBLEM no
fi
ask GH_EMAIL "Email for commits" "" check_email
ask MAIN_FILE "Main Python file, such as projekt.py" "main.py" check_main
ask PY_VERSION "Python version of the web app" "3.13" check_python
ask DATA "Folder to save to GitHub, or . for everything" "data" check_data

SLUG="$(get SLUG)"
GH_EMAIL="$(get GH_EMAIL)"
MAIN_FILE="$(get MAIN_FILE)"
PYTHON="python$(get PY_VERSION)"
DATA="$(get DATA)"

# --- Find the web app's WSGI file ---
shopt -s nullglob
WSGI_FILES=(/var/www/*_wsgi.py)
shopt -u nullglob
case ${#WSGI_FILES[@]} in
    0) fail "No web app found. Create one on the Web tab first (Manual configuration)." ;;
    1) WSGI_FILE="${WSGI_FILES[0]}" ;;
    *) printf '  %s\n' "${WSGI_FILES[@]}"
       ask WSGI_FILE "Which WSGI file should be used?" "${WSGI_FILES[0]}" check_wsgi
       WSGI_FILE="$(get WSGI_FILE)" ;;
esac

# --- Warn if saved data would be public ---
if [ "$(get PUBLIC_OK)" != "$SLUG" ] \
    && curl -fsS -m 15 -o /dev/null "https://api.github.com/repos/$SLUG" 2>/dev/null; then
    echo "WARNING: $SLUG is PUBLIC. Anyone can read the data your site saves."
    read -rp "Continue anyway? [y/N] " ANSWER || fail "Stopped."
    [[ "$ANSWER" =~ ^[Yy] ]] || fail "Stopped. Make the repo private first."
    put PUBLIC_OK "$SLUG"
fi

# --- Download the repo, or reuse the existing copy ---
REPO="$HOME/${SLUG#*/}"
URL="https://github.com/$SLUG.git"
if [ -d "$REPO/.git" ]; then
    CURRENT="$(git -C "$REPO" config --get remote.origin.url || true)"
    CURRENT="${CURRENT%/}"
    [ "${CURRENT%.git}" = "${URL%.git}" ] \
        || fail "$REPO belongs to a different repo ($CURRENT). Rename that folder first."
    echo "Repo already downloaded, checking for updates..."
    git_login -C "$REPO" pull --ff-only \
        || echo "Could not update yet, continuing with the existing copy."
elif [ -e "$REPO" ]; then
    fail "$REPO already exists but is not a Git repo. Rename it first."
else
    if ! git_login clone "$URL" "$REPO"; then
        put TOKEN_PROBLEM yes
        fail "Could not download the repo. Check its name and the token."
    fi
fi

git -C "$REPO" config user.name "$GH_USER"
git -C "$REPO" config user.email "$GH_EMAIL"
git -C "$REPO" config --replace-all credential.helper ""
git -C "$REPO" config --add credential.helper "$HELPER"
git -C "$REPO" config "credential.https://github.com.username" "$GH_USER"

# --- Create main.py if the site lives in another file ---
[ -f "$REPO/$MAIN_FILE" ] \
    || fail "$MAIN_FILE is not in the repo. Push it to GitHub, or run again and answer n to change the name."

if [ "$MAIN_FILE" != "main.py" ]; then
    MAIN_PY="$REPO/main.py"
    CONTENT="$MARKER
from ${MAIN_FILE%.py} import application"
    if [ -f "$MAIN_PY" ] && [ "$(cat "$MAIN_PY")" = "$CONTENT" ]; then
        echo "main.py already points to $MAIN_FILE"
    else
        if [ -f "$MAIN_PY" ] && ! grep -qxF "$MARKER" "$MAIN_PY"; then
            read -rp "The repo already has its own main.py. Replace it? [y/N] " ANSWER || fail "Stopped."
            [[ "$ANSWER" =~ ^[Yy] ]] || fail "main.py was not changed."
            BACKUP="$HOME/main_backup_$(date +%Y%m%d_%H%M%S).py"
            cp "$MAIN_PY" "$BACKUP"
            echo "Old main.py saved as $BACKUP"
        fi
        printf '%s\n' "$CONTENT" > "$MAIN_PY"
        echo "Created main.py, which loads application from $MAIN_FILE"
    fi
    git -C "$REPO" add main.py
    git -C "$REPO" diff --cached --quiet -- main.py \
        || git -C "$REPO" commit -q -m "Load application from $MAIN_FILE" -- main.py
fi

# --- Keep junk and secrets out of GitHub ---
IGNORE="$REPO/.gitignore"
touch "$IGNORE"
[ -z "$(tail -c1 "$IGNORE")" ] || echo >> "$IGNORE"
for PATTERN in "__pycache__/" "*.log" ".env"; do
    grep -qxF -- "$PATTERN" "$IGNORE" || echo "$PATTERN" >> "$IGNORE"
done
git -C "$REPO" add .gitignore
git -C "$REPO" diff --cached --quiet -- .gitignore \
    || git -C "$REPO" commit -q -m "Update .gitignore" -- .gitignore

if [ "$DATA" != "." ] && git -C "$REPO" check-ignore -q "$DATA/test"; then
    fail "$DATA/ is listed in .gitignore, so it would never be saved. Remove that line on GitHub."
fi

# --- Install packages ---
if "$PYTHON" -c "import PyWSGIRef" 2>/dev/null; then
    echo "PyWSGIRef is already installed"
else
    "$PYTHON" -m pip install --user PyWSGIRef
fi
if [ -f "$REPO/requirements.txt" ]; then
    "$PYTHON" -m pip install --user -r "$REPO/requirements.txt"
fi

# --- Build the WSGI file and test it before installing it ---
NEW_WSGI="$(mktemp)"
trap 'rm -f "$NEW_WSGI"' EXIT
sed -e "s|^REPO = .*|REPO = \"$REPO\"|" \
    -e "s|^DATA = \"[^\"]*\"|DATA = \"$DATA\"|" "$TEMPLATE" > "$NEW_WSGI"

echo "Testing the site..."
RESULT=0
timeout "${TEST_TIMEOUT:-120}" "$PYTHON" "$NEW_WSGI" < /dev/null || RESULT=$?
if [ "$RESULT" = 124 ]; then
    fail "$MAIN_FILE never finished loading. Move setUpServer(...) and serve_forever() under: if __name__ == \"__main__\":"
elif [ "$RESULT" != 0 ]; then
    fail "The site did not start. See the error above. $MAIN_FILE must define 'application'."
fi
if [ "$(git -C "$REPO" rev-parse HEAD)" != "$(git -C "$REPO" rev-parse '@{u}')" ]; then
    put TOKEN_PROBLEM yes
    fail "The site starts, but syncing failed. Check that the token has Contents: Read and write."
fi

if cmp -s "$NEW_WSGI" "$WSGI_FILE"; then
    echo "The WSGI file is already up to date"
else
    BACKUP="$HOME/wsgi_backup_$(date +%Y%m%d_%H%M%S).py"
    cp "$WSGI_FILE" "$BACKUP"
    cat "$NEW_WSGI" > "$WSGI_FILE"
    echo "Your old WSGI file was saved as $BACKUP"
fi

echo
echo "Done. Click Reload on the Web tab to start the site."

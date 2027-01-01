#!/bin/bash
# Sets up a PyWSGIRef site on PythonAnywhere that syncs with GitHub.
#
# Before running:
#   1. Create the web app: Web tab > Add a new web app > Manual configuration
#   2. Put this file and wsgi.py in the same folder on PythonAnywhere
# Then run:  bash setup.sh
set -euo pipefail

fail() { echo "ERROR: $*" >&2; exit 1; }

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TEMPLATE="$HERE/wsgi.py"
CREDENTIALS="$HOME/.git-credentials"
HELPER="store --file=$CREDENTIALS"

[ -f "$TEMPLATE" ] || fail "wsgi.py must be in the same folder as setup.sh"

# --- Find the web app's WSGI file ---
shopt -s nullglob
WSGI_FILES=(/var/www/*_wsgi.py)
shopt -u nullglob
case ${#WSGI_FILES[@]} in
    0) fail "No web app found. Create one on the Web tab first (Manual configuration)." ;;
    1) WSGI_FILE="${WSGI_FILES[0]}" ;;
    *) printf '  %s\n' "${WSGI_FILES[@]}"
       read -rp "Which WSGI file should be used? " WSGI_FILE
       [ -f "$WSGI_FILE" ] || fail "$WSGI_FILE does not exist" ;;
esac

# --- Ask for the settings ---
read -rp "GitHub repo (owner/name): " SLUG
SLUG="${SLUG#https://github.com/}"
SLUG="${SLUG%/}"
SLUG="${SLUG%.git}"
[[ "$SLUG" =~ ^[A-Za-z0-9-]+/[A-Za-z0-9._-]+$ ]] || fail "Enter the repo as owner/name"

read -rp "GitHub username: " GH_USER
read -rp "Email for commits: " GH_EMAIL
read -rsp "GitHub token (hidden while you type): " GH_TOKEN
echo
[ -n "$GH_USER" ] && [ -n "$GH_EMAIL" ] && [ -n "$GH_TOKEN" ] \
    || fail "Username, email and token are all required"

read -rp "Python version of the web app [3.13]: " PY_VERSION
PYTHON="python${PY_VERSION:-3.13}"
command -v "$PYTHON" >/dev/null || fail "$PYTHON is not installed here"
"$PYTHON" -c 'import sys; sys.exit(sys.version_info < (3, 11))' \
    || fail "PyWSGIRef needs Python 3.11 or newer"

read -rp "Folder to save to GitHub, or . for everything [data]: " DATA
DATA="${DATA:-data}"
[[ "$DATA" =~ ^[A-Za-z0-9._/-]+$ && "$DATA" != /* && "$DATA" != *..* ]] \
    || fail "Use a folder inside the repo, such as data"

# --- Warn if saved data would be public ---
if curl -fsS -m 15 -o /dev/null "https://api.github.com/repos/$SLUG" 2>/dev/null; then
    echo "WARNING: $SLUG is PUBLIC. Anyone can read the data your site saves."
    read -rp "Continue anyway? [y/N] " ANSWER
    [[ "$ANSWER" =~ ^[Yy]$ ]] || fail "Stopped. Make the repo private, then run this again."
fi

# --- Store the GitHub login ---
touch "$CREDENTIALS"
chmod 600 "$CREDENTIALS"
printf 'protocol=https\nhost=github.com\nusername=%s\npassword=%s\n\n' "$GH_USER" "$GH_TOKEN" \
    | git -c credential.helper= -c credential.helper="$HELPER" credential approve

# --- Download the repo ---
export GIT_TERMINAL_PROMPT=0
REPO="$HOME/${SLUG#*/}"
URL="https://github.com/$SLUG.git"
if [ -d "$REPO/.git" ]; then
    echo "Using the existing copy in $REPO"
    git -C "$REPO" remote set-url origin "$URL"
elif [ -e "$REPO" ]; then
    fail "$REPO already exists but is not a Git repo. Rename it and try again."
else
    git -c credential.helper= -c credential.helper="$HELPER" clone "$URL" "$REPO" \
        || fail "Could not download the repo. Check its name and the token."
fi
[ -f "$REPO/main.py" ] || fail "The repo has no main.py"

git -C "$REPO" config user.name "$GH_USER"
git -C "$REPO" config user.email "$GH_EMAIL"
git -C "$REPO" config --replace-all credential.helper ""
git -C "$REPO" config --add credential.helper "$HELPER"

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
    fail "$DATA/ is listed in .gitignore, so it would never be saved. Remove that line on GitHub and run this again."
fi

# --- Install packages ---
"$PYTHON" -m pip install --user --upgrade PyWSGIRef
if [ -f "$REPO/requirements.txt" ]; then
    "$PYTHON" -m pip install --user -r "$REPO/requirements.txt"
fi

# --- Build the WSGI file and test it before installing it ---
NEW_WSGI="$(mktemp)"
trap 'rm -f "$NEW_WSGI"' EXIT
sed -e "s|^REPO = .*|REPO = \"$REPO\"|" \
    -e "s|^DATA = \"[^\"]*\"|DATA = \"$DATA\"|" "$TEMPLATE" > "$NEW_WSGI"

echo "Testing the site..."
"$PYTHON" "$NEW_WSGI" || fail "The site did not start. See the error above."
[ "$(git -C "$REPO" rev-parse HEAD)" = "$(git -C "$REPO" rev-parse '@{u}')" ] \
    || fail "The site starts, but syncing failed. Check that the token has Contents: Read and write."

BACKUP="$HOME/wsgi_backup_$(date +%Y%m%d_%H%M%S).py"
cp "$WSGI_FILE" "$BACKUP"
cat "$NEW_WSGI" > "$WSGI_FILE"

echo
echo "Done. Click Reload on the Web tab to start the site."
echo "Your old WSGI file was saved as $BACKUP"

"""PythonAnywhere WSGI file for a PyWSGIRef site stored on GitHub.

Each time the site starts, this file:
  1. commits data saved on the server
  2. pulls the latest code from GitHub
  3. pushes the saved data to GitHub
  4. starts the site from main.py

If syncing fails, the site still starts with the code it already has.
setup.sh fills in the two settings below.
"""
import os
import subprocess
import sys

REPO = "/home/USERNAME/REPO"
DATA = "data"  # folder to save to GitHub, or "." for every changed file


def git(*args):
    """Run a git command in the repo. Returns True if it worked."""
    try:
        result = subprocess.run(
            ["git", "-C", REPO, *args],
            timeout=20,
            env={**os.environ, "GIT_TERMINAL_PROMPT": "0"},
        )
        return result.returncode == 0
    except subprocess.TimeoutExpired:
        print("git timed out:", args[0], file=sys.stderr)
        return False


def sync():
    """Commit server data, pull new code, then push."""
    os.makedirs(os.path.join(REPO, DATA), exist_ok=True)
    git("add", "--", DATA)
    if not git("diff", "--cached", "--quiet"):
        git("commit", "-m", "Save server data")

    if not git("pull", "--rebase"):
        git("rebase", "--abort")
        print("Sync failed, starting with the existing code", file=sys.stderr)
    elif not git("push"):
        print("Push failed, data is only saved on the server", file=sys.stderr)


sync()

os.chdir(REPO)  # makes relative paths start in the repo folder
sys.path.insert(0, REPO)
from main import application  # noqa: E402

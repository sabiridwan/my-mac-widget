#!/bin/bash
#
# Push this folder to https://github.com/sabiridwan/my-mac-widget
#
#   ./push-to-github.sh                 commit everything and push
#   ./push-to-github.sh "my message"    with your own commit message
#
# Run this on your Mac — it needs network access and your GitHub credentials.
#
set -euo pipefail

cd "$(dirname "$0")"

# SSH, so it authenticates with the ~/.ssh key rather than whatever account
# the git credential helper happens to hold a token for.
REMOTE="git@github.com:sabiridwan/my-mac-widget.git"
MESSAGE="${1:-}"

command -v git >/dev/null 2>&1 || {
  echo "git not found. Install the Xcode Command Line Tools: xcode-select --install"
  exit 1
}

if [[ ! -d .git ]]; then
  echo "Initialising repository ..."
  git init -q -b main 2>/dev/null || { git init -q; git symbolic-ref HEAD refs/heads/main; }
fi

# Only set origin if it is missing — never overwrite a remote you have
# deliberately pointed somewhere else.
if ! git remote get-url origin >/dev/null 2>&1; then
  git remote add origin "$REMOTE"
fi

git add -A

if git diff --cached --quiet; then
  echo "Nothing new to commit."
else
  if [[ -n "$MESSAGE" ]]; then
    git commit -q -m "$MESSAGE"
  elif git rev-parse --verify HEAD >/dev/null 2>&1; then
    # Already imported once — the long message below only fits the first commit.
    git commit -q -m "Update System Stats Widget"
  else
    git commit -q -F - <<'COMMIT_MSG'
Add System Stats Widget for macOS

A single-file AppKit widget showing live CPU and RAM usage, a rolling CPU
history graph, and the processes using the most resources.

- Near-transparent panel with four transparency levels; white text with a
  dark halo so it stays readable over any desktop
- Rounded shape drawn as a path (no NSVisualEffectView, no layer clipping)
- Drag the middle to move, drag any edge or corner to resize; taller shows
  more process rows
- Minimise to a slim CPU/RAM bar via chevron, double-click or menu
- Process list sortable by CPU or memory, sampled from `ps`, with an app's
  helper processes folded into the parent
- Keep Awake toggle: IOPMAssertion for lid-open, plus the kernel
  SleepDisabled flag for lid-closed, with an 8 hour timer, 10% battery
  floor, Low Power Mode cutoff and revert on quit/crash
- install.sh packages it as a LaunchAgent app so it starts at login and
  optionally sets up the narrow sudoers rule for closed-lid mode

Position, size, transparency and minimised state persist between launches.

Co-Authored-By: Claude Opus 5 <noreply@anthropic.com>
Claude-Session: https://claude.ai/code/session_01Hj5ErmBkquHxaS3DJ4zGiJ
COMMIT_MSG
  fi
  echo "Committed."
fi

echo "Pushing to $(git remote get-url origin) ..."
git push -u origin main

echo
echo "Done: https://github.com/sabiridwan/my-mac-widget"

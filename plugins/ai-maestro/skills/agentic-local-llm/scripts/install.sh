#!/usr/bin/env bash
# Install the agentic-local-llm skill for the current user. Safe to run again.
#   scripts/install.sh              install or update
#   scripts/install.sh --uninstall  remove the skill and the local-llm link
# Never asks for or prints the gateway key.
# Re-run under bash if started with sh or dash (this script uses bash features)
if [ -z "${BASH_VERSION:-}" ]; then exec bash "$0" "$@"; fi
set -euo pipefail

SKILLS_DIR="${CLAUDE_SKILLS_DIR:-$HOME/.claude/skills}"
BIN_DIR="${LOCAL_BIN_DIR:-$HOME/.local/bin}"
NAME="agentic-local-llm"
TARGET="$SKILLS_DIR/$NAME"
SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

if [ "${1:-}" = "--help" ] || [ "${1:-}" = "-h" ]; then sed -n '2,5p' "$0" | sed 's/^# \{0,1\}//'; exit 0; fi

if [ "${1:-}" = "--uninstall" ]; then
  [ -L "$BIN_DIR/local-llm" ] && rm -f "$BIN_DIR/local-llm" && echo "removed $BIN_DIR/local-llm"
  [ -d "$TARGET" ] && rm -rf "$TARGET" && echo "removed $TARGET"
  echo "Your stored key is untouched. Remove it with: aim-secret delete LOCAL_AI_GATEWAY_KEY"
  exit 0
fi

# 1. Python 3.8 or newer
if ! command -v python3 >/dev/null 2>&1 || ! python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3, 8) else 1)'; then
  echo "install: python3 (3.8 or newer) is required and was not found." >&2; exit 1
fi

# 2. Copy the skill (skip when installing from the install location itself)
mkdir -p "$SKILLS_DIR" "$BIN_DIR"
if [ "$SRC" != "$TARGET" ]; then
  mkdir -p "$TARGET"
  for item in SKILL.md LICENSE CHANGELOG.md README.md reference scripts; do
    [ -e "$SRC/$item" ] || continue
    rm -rf "$TARGET/$item"; cp -R "$SRC/$item" "$TARGET/$item"
  done
fi
chmod +x "$TARGET/scripts/local-llm" "$TARGET/scripts/local_llm.py" "$TARGET/scripts/install.sh"
echo "skill:   $TARGET"

# 3. Put local-llm on the PATH
ln -sfn "$TARGET/scripts/local-llm" "$BIN_DIR/local-llm"
echo "command: $BIN_DIR/local-llm"
case ":$PATH:" in *":$BIN_DIR:"*) ;; *) echo "note:    $BIN_DIR is not on your PATH. Add: export PATH=\"$BIN_DIR:\$PATH\"" ;; esac

# 4. What is still needed
echo
if [ -n "${LOCAL_AI_GATEWAY_URL:-}" ]; then
  echo "gateway: LOCAL_AI_GATEWAY_URL is set ($LOCAL_AI_GATEWAY_URL)"
else
  echo "gateway: LOCAL_AI_GATEWAY_URL is not set. Set it once where the agent runs, to the address of your"
  echo "         gateway (ask whoever runs it), for example in the agent's environment or shell profile:"
  echo "           export LOCAL_AI_GATEWAY_URL=http://gateway.example:9000"
fi
if command -v aim-secret >/dev/null 2>&1; then
  if aim-secret has LOCAL_AI_GATEWAY_KEY >/dev/null 2>&1; then
    echo "key:     LOCAL_AI_GATEWAY_KEY is stored in your vault."
  else
    echo "key:     no LOCAL_AI_GATEWAY_KEY in your vault yet. A person stores it (the agent never sees it):"
    echo "           aim-secret set LOCAL_AI_GATEWAY_KEY        (typed at a hidden prompt)"
    echo "         or an agent can ask for it:  aim-secret request LOCAL_AI_GATEWAY_KEY --note \"local inference gateway\""
  fi
else
  echo "key:     aim-secret not found. Without it, set LOCAL_AI_GATEWAY_KEY in the environment yourself."
fi
echo
echo "Check:   local-llm status"

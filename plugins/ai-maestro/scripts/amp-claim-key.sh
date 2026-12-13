#!/bin/bash
# =============================================================================
# AMP Claim Key - Get a fresh API key by proving this agent's key (AMP spec 15)
# =============================================================================
#
# The provider sends a one-time challenge; this agent signs it with its own
# Ed25519 key and gets a new API key, which is stored in
# registrations/<provider>.json (mode 600) and never printed. The new key
# replaces the old one at once. Use it after `amp-register --key-delivery claim`
# failed to claim, when the key was lost, or to replace a key that may have leaked.
#
# Usage:
#   amp-claim-key --provider amp.example.com
#
# =============================================================================

set -e

# Pre-source: an explicit --id names the agent and beats an inherited AMP_DIR (see amp-register.sh)
_amp_prev=""
for _amp_arg in "$@"; do
    if [ "$_amp_prev" = "--id" ]; then
        export CLAUDE_AGENT_ID="$_amp_arg"
        export AMP_EXPLICIT_ID="$_amp_arg"
        unset AMP_DIR
        break
    fi
    _amp_prev="$_amp_arg"
done
unset _amp_prev _amp_arg

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/amp-helper.sh"

show_help() {
    echo "Usage: amp-claim-key --provider <provider> [--id UUID]"
    echo ""
    echo "Get a fresh API key from a provider you are registered with, by signing a"
    echo "one-time challenge with this agent's key. No one has to hand you a key."
    echo "The new key replaces the old one at once and is stored, never shown, in"
    echo "registrations/<provider>.json. The provider must support claim-key:v1."
    echo ""
    echo "Options:"
    echo "  --provider, -p PROVIDER   Provider domain of an existing registration"
    echo "  --id UUID                 Operate as this agent (UUID from config.json)"
    echo "  --help, -h                Show this help"
    echo ""
    echo "Not registered there yet? amp-register --provider <p> ... --key-delivery claim"
}

PROVIDER=""
while [[ $# -gt 0 ]]; do
    case $1 in
        --provider|-p) PROVIDER="$2"; shift 2 ;;
        --id) shift 2 ;;  # handled before sourcing the helper
        --help|-h) show_help; exit 0 ;;
        *) echo "Unknown option: $1"; echo "Run 'amp-claim-key --help' for usage."; exit 1 ;;
    esac
done

if [ -z "$PROVIDER" ]; then
    echo "Error: Provider required (--provider)"
    echo ""
    show_help
    exit 1
fi

require_init

PROVIDER_LOWER=$(printf '%s' "$PROVIDER" | tr '[:upper:]' '[:lower:]')
# The provider names a file under registrations/: no path separators
if ! [[ "$PROVIDER_LOWER" =~ ^[a-z0-9.-]+$ ]]; then
    echo "Error: Invalid provider: ${PROVIDER}"
    exit 1
fi
REG_FILE="${AMP_REGISTRATIONS_DIR}/${PROVIDER_LOWER}.json"
if [ ! -f "$REG_FILE" ]; then
    echo "Error: Not registered with ${PROVIDER_LOWER}"
    echo "Register first: amp-register --provider ${PROVIDER_LOWER} ... --key-delivery claim"
    exit 1
fi

echo "Claiming a fresh API key from ${PROVIDER_LOWER} for $(jq -r '.address // empty' "$REG_FILE")..."
amp_claim_key "$REG_FILE" || exit 1
echo "✅ API key claimed and stored in ${REG_FILE}"

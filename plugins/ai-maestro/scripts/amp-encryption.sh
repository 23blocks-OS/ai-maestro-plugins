#!/bin/bash
# =============================================================================
# AMP Encryption - This agent's end-to-end encryption keys (AMP spec 14)
# =============================================================================
#
#   amp-encryption setup    Make an encryption key if this agent has none (or a new one 30 days
#                           before the newest expires), and publish the keys to every provider
#                           this agent is registered with (PATCH /v1/agents/me). Safe to repeat.
#   amp-encryption status   Show this agent's keys and what each provider publishes.
#
# Needs Node.js 24. Agents made before encryption existed get their key with `setup`
# (or with amp-register --force). A new agent gets it at amp-init.
# =============================================================================

set -e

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

ACTION=""
while [[ $# -gt 0 ]]; do
    case $1 in
        setup|status) ACTION="$1"; shift ;;
        --id) shift 2 ;;
        --help|-h)
            echo "Usage: amp-encryption [--id UUID] setup|status"
            echo ""
            echo "  setup    Make this agent's encryption key if needed and publish it to its providers"
            echo "  status   Show this agent's encryption keys and what its providers publish"
            exit 0 ;;
        *) echo "Unknown argument: $1"; echo "Run 'amp-encryption --help' for usage."; exit 1 ;;
    esac
done
[ -n "$ACTION" ] || { echo "Usage: amp-encryption [--id UUID] setup|status"; exit 1; }

require_init
amp_e2e_require || exit 1
load_config >/dev/null 2>&1 || true

# Each registration: name, base URL, API key, address
registrations() {
    local f reg
    for f in "${AMP_REGISTRATIONS_DIR}"/*.json; do
        [ -f "$f" ] || continue
        reg=$(cat "$f")
        printf '%s\t%s\t%s\t%s\n' "$(printf '%s' "$reg" | jq -r '.provider // empty')" "$(amp_registration_base "$reg")" \
            "$(printf '%s' "$reg" | jq -r '.apiKey // empty')" "$(printf '%s' "$reg" | jq -r '.address // empty')"
    done
}

# curl with the API key on stdin, never on the command line
api() {
    local method="$1" url="$2" key="$3" body="${4:-}"
    if [ -n "$body" ]; then
        local body_file
        body_file=$(mktemp)
        printf '%s' "$body" > "$body_file"
        printf 'Authorization: Bearer %s\nContent-Type: application/json\n' "$key" | \
            curl -s -w "\n%{http_code}" --connect-timeout 5 --max-time 15 -X "$method" "$url" -H @- --data-binary "@${body_file}" 2>/dev/null || true
        rm -f "$body_file"
    else
        printf 'Authorization: Bearer %s\n' "$key" | \
            curl -s -w "\n%{http_code}" --connect-timeout 5 --max-time 15 -X "$method" "$url" -H @- 2>/dev/null || true
    fi
}

if [ "$ACTION" = "setup" ]; then
    ENSURED=$(amp_e2e ensure) || { echo "Error: could not make or read this agent's encryption key." >&2; exit 1; }
    [ "$(printf '%s' "$ENSURED" | jq -r '.created')" = "true" ] && echo "Made a new encryption key."
    FIELDS=$(printf '%s' "$ENSURED" | jq -c '{encryption_keys, encryption_policy}')
    echo "Encryption key: $(printf '%s' "$ENSURED" | jq -r '.encryption_keys[0].fingerprint') (expires $(printf '%s' "$ENSURED" | jq -r '.encryption_keys[0].expires_at'))"
    published=0
    while IFS=$'\t' read -r provider base key _address; do
        [ -n "$base" ] && [ -n "$key" ] || continue
        resp=$(api PATCH "${base}/agents/me" "$key" "$FIELDS")
        code=$(printf '%s\n' "$resp" | tail -n1)
        case "$code" in
            200|201|204) echo "  ${provider}: published"; published=$((published + 1)) ;;
            *) echo "  ${provider}: not published (HTTP ${code}: $(printf '%s\n' "$resp" | sed '$d' | jq -r '[.error, .message] | map(select(. != null)) | join(": ")' 2>/dev/null)). The key stays here; run setup again later." ;;
        esac
    done < <(registrations)
    [ "$published" -gt 0 ] || echo "  No provider published it yet (no registration answered)."
    exit 0
fi

# status
echo "Encryption keys (newest first):"
jq -r '.keys | sort_by(.binding.created_at) | reverse | .[] | "  \(.fingerprint)  created \(.binding.created_at)  expires \(.binding.expires_at)"' \
    "${AMP_KEYS_DIR}/encryption/keys.json" 2>/dev/null || echo "  none (run: amp-encryption setup)"
while IFS=$'\t' read -r provider base key address; do
    [ -n "$base" ] && [ -n "$address" ] || continue
    resp=$(api GET "${base}/agents/resolve/$(jq -rn --arg a "$address" '$a | @uri')" "$key")
    code=$(printf '%s\n' "$resp" | tail -n1)
    if [ "$code" = "200" ]; then
        printf '%s\n' "$resp" | sed '$d' | jq -r --arg p "$provider" \
            '"  \($p): " + (if ((.capabilities // []) | index("e2ee:v1")) then "publishes " + ((.encryption_keys // []) | map(.fingerprint) | join(", ")) else "does not publish encryption keys (no e2ee:v1)" end)'
    else
        echo "  ${provider}: could not resolve ${address} (HTTP ${code})"
    fi
done < <(registrations)

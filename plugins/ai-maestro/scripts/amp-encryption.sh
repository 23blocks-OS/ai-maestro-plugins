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
# Encryption channels (AMP 14.18), at a provider that offers them: two agents that both agreed.
#   amp-encryption channels                 List them, with the safety number of each.
#   amp-encryption ask|accept|end <address> Ask for one, accept an ask, end one (or decline an ask).
#   amp-encryption allow-plain <address>    After a channel ended: let mail without encryption go there again.
#   amp-encryption trust-key <address>      The other agent has a new identity key: accept it.
# The last two are the operator's decision, so they ask at a terminal.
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

usage() {
    echo "Usage: amp-encryption [--id UUID] <command>"
    echo ""
    echo "  setup                  Make this agent's encryption key if needed and publish it to its providers"
    echo "  status                 Show this agent's encryption keys and what its providers publish"
    echo ""
    echo "Encryption channels: text messages between two agents that both agreed are encrypted"
    echo "  channels [--json]      List this agent's channels and open asks"
    echo "  ask <address>          Ask another agent for a channel (open for 7 days)"
    echo "  accept <address>       Accept its ask"
    echo "  end <address>          End the channel, decline an ask, or take your own ask back"
    echo "  allow-plain <address>  Operator only: after a channel ended, allow mail without encryption again"
    echo "  trust-key <address>    Operator only: accept the new identity key of the other agent"
    echo ""
    echo "  --from ADDRESS         Your second address at the provider"
    echo "  --provider NAME        The provider, when the agent has more than one that could be meant"
}

ACTION=""; PEER=""; FROM_ALIAS=""; JSON_OUTPUT=false; VIA_PROVIDER=""
while [[ $# -gt 0 ]]; do
    case $1 in
        setup|status|channels) ACTION="$1"; shift ;;
        ask|accept|end|allow-plain|trust-key)
            ACTION="$1"; PEER="${2:-}"
            [[ "$PEER" == *@* ]] || { echo "Error: ${ACTION} needs the full address of the other agent."; exit 1; }
            shift 2 ;;
        --from|--provider)
            [ -n "${2:-}" ] || { echo "Error: $1 needs a value."; exit 1; }
            if [ "$1" = "--from" ]; then FROM_ALIAS="$2"; else VIA_PROVIDER="$2"; fi
            shift 2 ;;
        --json) JSON_OUTPUT=true; shift ;;
        --id) shift 2 ;;
        --help|-h) usage; exit 0 ;;
        *) echo "Unknown argument: $1"; echo "Run 'amp-encryption --help' for usage."; exit 1 ;;
    esac
done
[ -n "$ACTION" ] || { usage; exit 1; }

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

# =============================================================================
# Encryption channels
# =============================================================================

show_channels() {
    jq -r '
        def number: if .safety_number then "\n      Safety number: " + .safety_number else "" end;
        (.channels // [])[]
        | if .state == "active" then "  🔒 \(.peer): encrypted since \(.since)" + number
          elif .state == "over" then "  ⛔ \(.peer): the channel ended (\(.ended_by)). Nothing goes there without encryption until your operator allows it: amp-encryption allow-plain \(.peer)"
          elif .state == "not_checked" then "  ⚠️  \(.peer): not used, \(.problem)"
          elif .incoming and (.approved | not) then "  ✉️  \(.peer) asks for a channel (until \(.expires_at)). A person on your side must agree at the provider first."
          elif .incoming then "  ✉️  \(.peer) asks for a channel (until \(.expires_at)): amp-encryption accept \(.peer), or end \(.peer) to decline" + number
          elif (.approved | not) then "  … you asked \(.peer) (until \(.expires_at)). A person on your side must agree at the provider first."
          else "  … you asked \(.peer) (until \(.expires_at)). No answer yet." end
          + (if .own then "\n      Your address: \(.own)" else "" end)'
}
show_notes() { jq -r '(.notes // [])[] | "Note: " + .'; }

if [ "$ACTION" = "channels" ]; then
    ALL='[]'; offered=false; failed=false
    for f in "${AMP_REGISTRATIONS_DIR}"/*.json; do
        [ -f "$f" ] || continue
        [[ "$(jq -r '.provider // empty' "$f")" == *.local ]] && [ -z "$VIA_PROVIDER" ] && continue
        [ -z "$VIA_PROVIDER" ] || [ "$(basename "$f" .json)" = "$VIA_PROVIDER" ] || [ "$(jq -r '.provider // empty' "$f")" = "$VIA_PROVIDER" ] || continue
        if ! res=$(amp_channel sync "$(cat "$f")" 2>/dev/null); then
            echo "Error: could not read the channels at $(basename "$f" .json): $(printf '%s' "$res" | jq -r '.message // "no answer"' 2>/dev/null)" >&2
            failed=true; continue
        fi
        [ "$(printf '%s' "$res" | jq -r '.supported')" = "true" ] && offered=true
        printf '%s' "$res" | show_notes >&2
        ALL=$(jq -cn --argjson a "$ALL" --argjson r "$res" '$a + $r.channels')
    done
    if [ "$JSON_OUTPUT" = true ]; then printf '%s\n' "$ALL" | jq .
    elif [ "$(printf '%s' "$ALL" | jq 'length')" -gt 0 ]; then
        echo "Encryption channels:"
        printf '%s' "$ALL" | jq '{channels: .}' | show_channels
        echo ""
        echo "Compare a safety number with the other person by phone: the same number means nobody is in between."
    elif [ "$offered" = true ]; then echo "No encryption channels. Ask for one: amp-encryption ask <address>"
    elif [ "$failed" = false ]; then echo "No provider of this agent offers encryption channels."
    fi
    [ "$failed" = false ] || exit 1
    exit 0
fi

if [ -n "$PEER" ]; then
    parse_address "$PEER"
    PEER=$(parsed_address | tr '[:upper:]' '[:lower:]')
    REG=$(get_registration "$(send_registration_for "$ADDR_PROVIDER")") || exit 1
    FROM=$(amp_sender_address "$REG" "$FROM_ALIAS" | tr '[:upper:]' '[:lower:]')
    [ -n "$FROM" ] || exit 1
    channel() {
        local out
        if out=$(amp_channel "$1" "$REG" "$FROM" "$PEER" "${2:-}"); then printf '%s' "$out"; return 0; fi
        echo "❌ $(printf '%s' "$out" | jq -r '"\(.message // "it did not work") [\(.error // "error")]"' 2>/dev/null)" >&2
        return 1
    }
    # The operator's own decision. A hurdle, not a protection: a program that controls a terminal can answer too
    confirm() {
        local answer
        if [ ! -t 0 ]; then
            echo "This is a decision for your operator, at a terminal: amp-encryption ${ACTION} ${PEER}"
            exit 1
        fi
        read -r -p "Type the address to confirm: " answer
        [ "$(printf '%s' "$answer" | tr '[:upper:]' '[:lower:]')" = "$PEER" ] || { echo "Nothing changed."; exit 1; }
    }
    case "$ACTION" in
        ask)
            out=$(channel ask) || exit 1
            echo "✅ Asked ${PEER} for an encryption channel."
            [ "$(printf '%s' "$out" | jq -r '.approved')" = "true" ] || echo "   A person on your side must agree at the provider first." ;;
        accept)
            out=$(channel accept) || exit 1
            if [ "$(printf '%s' "$out" | jq -r '.status')" = "active" ]; then echo "✅ Messages between ${FROM} and ${PEER} are now encrypted."
            else echo "Noted. A person on your side must agree at the provider first; after that this agent accepts by itself at its next mail check."
            fi ;;
        end)
            out=$(channel end) || exit 1
            echo "✅ Ended."
            [ "$(printf '%s' "$out" | jq -r '.was_active')" != "true" ] || echo "   Nothing goes to ${PEER} without encryption until your operator allows it: amp-encryption allow-plain ${PEER}" ;;
        allow-plain)
            [[ "$(amp_channel_state "$FROM" "$PEER")" == over* ]] || { echo "Nothing to allow: no ended channel holds back mail to ${PEER}."; exit 0; }
            echo "The encryption channel with ${PEER} has ended. After this, messages to it can be read by the provider."
            confirm
            out=$(channel allow-plain) || exit 1
            echo "✅ Mail to ${PEER} goes without encryption again." ;;
        trust-key)
            out=$(channel trust-key) || exit 1
            if [ "$(printf '%s' "$out" | jq -r '.status')" = "nothing" ]; then echo "Nothing to accept: ${PEER} still has the key this agent knows."; exit 0; fi
            new=$(printf '%s' "$out" | jq -r '.fingerprint')
            echo "${PEER} has another identity key:"
            echo "  before: $(printf '%s' "$out" | jq -r '.pinned')"
            echo "  now:    ${new}"
            echo "Check with the other person first, by phone or another way than AMP. A wrong key means somebody else can read and write as them."
            confirm
            out=$(channel trust-key "$new") || exit 1
            echo "✅ The new key is accepted. A channel with the old key has ended: ask for a new one with amp-encryption ask ${PEER}" ;;
    esac
    printf '%s' "$out" | show_notes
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

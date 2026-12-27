#!/bin/bash
# =============================================================================
# AMP Read - Read a Message
# =============================================================================
#
# Read a specific message from your inbox.
#
# Usage:
#   amp-read <message-id>
#   amp-read <message-id> --no-mark-read
#
# =============================================================================

set -e

# Pre-source: extract --id to set agent identity before helper resolves it.
#
# An explicit --id is the caller naming a specific agent, so it must beat an
# inherited AMP_DIR. AI Maestro exports AMP_DIR into every agent session, and
# the helper skips its whole resolution block when AMP_DIR is already set — so
# `--id <other-agent>` run from inside an agent session was silently ignored
# and you read your OWN mailbox believing it was theirs. Unsetting AMP_DIR here
# hands resolution back to the helper, which then honours CLAUDE_AGENT_ID.
#
# AMP_EXPLICIT_ID additionally tells load_config that CLAUDE_AGENT_NAME belongs
# to the CALLER and says nothing about the agent being opened.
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

# Source helper functions
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/amp-helper.sh"

# Parse arguments
MESSAGE_ID=""
MARK_READ=true
JSON_OUTPUT=false
BOX="inbox"
AUTO_DOWNLOAD=false

while [[ $# -gt 0 ]]; do
    case $1 in
        --no-mark-read|-n)
            MARK_READ=false
            shift
            ;;
        --json|-j)
            JSON_OUTPUT=true
            shift
            ;;
        --sent|-s)
            BOX="sent"
            shift
            ;;
        --download)
            AUTO_DOWNLOAD=true
            shift
            ;;
        --id)
            shift 2  # Already handled in pre-source parsing
            ;;
        --help|-h)
            echo "Usage: amp-read [--id UUID] <message-id> [options]"
            echo ""
            echo "Read a specific message."
            echo ""
            echo "Arguments:"
            echo "  message-id      The message ID (from amp-inbox)"
            echo ""
            echo "Options:"
            echo "  --id UUID            Operate as this agent (UUID from config.json)"
            echo "  --no-mark-read, -n   Don't mark the message as read"
            echo "  --json, -j           Output raw JSON"
            echo "  --sent, -s           Read from sent folder instead of inbox"
            echo "  --download           Auto-download clean attachments after display"
            echo "                         (AFP references are never fetched automatically; use afp-get)"
            echo "  --help, -h           Show this help"
            echo ""
            echo "Examples:"
            echo "  amp-read msg_1234567890_abc123"
            echo "  amp-read msg_1234567890_abc123 --no-mark-read"
            exit 0
            ;;
        -*)
            echo "Unknown option: $1"
            echo "Run 'amp-read --help' for usage."
            exit 1
            ;;
        *)
            if [ -z "$MESSAGE_ID" ]; then
                MESSAGE_ID="$1"
            else
                echo "Error: Unexpected argument: $1"
                exit 1
            fi
            shift
            ;;
    esac
done

# Require message ID
if [ -z "$MESSAGE_ID" ]; then
    echo "Error: Message ID required"
    echo ""
    echo "Usage: amp-read <message-id>"
    echo ""
    echo "Get message IDs from: amp-inbox"
    exit 1
fi

# Require initialization
require_init

# An end-to-end encrypted message is decrypted and checked once, when it is first read (AMP 14.6 intake)
if [ "$BOX" = "inbox" ] && _amp_msg_file=$(find_message_file "$MESSAGE_ID" "$AMP_INBOX_DIR"); then
    amp_e2e_intake_file "$_amp_msg_file"
    # A channel notice (AMP 14.18.4) is only a hint: read the list, whoever sent it
    if [ "$(jq -r '.payload.context.amp_notice? // empty' "$_amp_msg_file" 2>/dev/null)" = "channel" ]; then
        amp_channel_sync_all now
        echo "See: amp-encryption channels" >&2
    fi
fi

# Read the message (set -e will exit on failure)
MESSAGE=$(read_message "$MESSAGE_ID" "$BOX")

# Mark as read (inbox only)
if [ "$MARK_READ" = true ] && [ "$BOX" = "inbox" ]; then
    mark_as_read "$MESSAGE_ID" 2>/dev/null || echo "Warning: Could not mark message as read" >&2
fi

# Record this as the message most recently read, so amp-reply can enforce that a
# reply goes to the message you actually read. Inbox only, best-effort.
if [ "$BOX" = "inbox" ]; then
    record_last_read "$MESSAGE_ID" "$(echo "$MESSAGE" | jq -r '.envelope.from')" 2>/dev/null || true
fi

# Is the sender's signature good? (inbox only: a sent copy is your own)
AMP_VERIFY_STATE=""; AMP_VERIFY_NOTE=""
if [ "$BOX" = "inbox" ]; then
    amp_verify_message "$MESSAGE" 2>/dev/null || true
fi

# The text as it may be shown to a model: external and untrusted content is wrapped here, never in the store
# (AMP 07 "Where wrapping applies")
PRESENTED=$(presented_body "$MESSAGE" "$AMP_VERIFY_STATE")

# JSON output: also a view for the agent, so it carries the presented text; the stored file keeps the signed one
if [ "$JSON_OUTPUT" = true ]; then
    out=$(echo "$MESSAGE" | jq --arg p "$PRESENTED" 'if ((.payload.message // "") | sub("\\n+$"; "")) != $p then .payload.message = $p | .local.presented_wrapped = true else . end')
    if [ -n "$AMP_VERIFY_STATE" ]; then
        echo "$out" | jq --arg s "$AMP_VERIFY_STATE" --arg n "$AMP_VERIFY_NOTE" '. + {verification: {state: $s, note: $n}}'
    else
        echo "$out"
    fi
    exit 0
fi

# Human-readable output
id=$(echo "$MESSAGE" | jq -r '.envelope.id')
from=$(echo "$MESSAGE" | jq -r '.envelope.from')
# The provider's name for the sender (AMP 04 local.from_name), never one the sender wrote
from_name=$(echo "$MESSAGE" | jq -r '.local.from_name // empty')
to=$(echo "$MESSAGE" | jq -r '.envelope.to')
subject=$(echo "$MESSAGE" | jq -r '.envelope.subject')
priority=$(echo "$MESSAGE" | jq -r '.envelope.priority')
timestamp=$(echo "$MESSAGE" | jq -r '.envelope.timestamp')
thread_id=$(echo "$MESSAGE" | jq -r '.envelope.thread_id')
in_reply_to=$(echo "$MESSAGE" | jq -r '.envelope.in_reply_to // empty')

msg_type=$(echo "$MESSAGE" | jq -r '.payload.type // "notification"')
body="$PRESENTED"
context=$(echo "$MESSAGE" | jq '.payload.context // null')

status=$(echo "$MESSAGE" | jq -r '(.local.status // .metadata.status // "unread")')

# Format timestamp
ts_display=$(format_timestamp "$timestamp")

# Display
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "MESSAGE"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo ""
echo "ID:       ${id}"
echo "From:     ${from_name:+${from_name} <}${from}${from_name:+>}"
echo "To:       ${to}"
echo "Subject:  ${subject}"
echo "Date:     ${ts_display}"
echo "Priority: ${priority} $(priority_indicator "$priority")"
echo "Type:     ${msg_type}"
if [ -n "$AMP_VERIFY_STATE" ]; then
    echo "Signature: ${AMP_VERIFY_STATE} (${AMP_VERIFY_NOTE})"
fi
# What the provider it was fetched from says it checked (AMP 07 "Security Metadata"). Shown only: the check above
# decides. Not for an encrypted message, where the provider saw only ciphertext (14.6)
prov_check=$(echo "$MESSAGE" | jq -r 'select(.payload.type != "encrypted" and .security.e2e.encrypted != true)
    | .local.provider_security // empty | ((.trust_level // .trust // "") | tostring) as $t
    | if .verified == false or $t == "untrusted" then "Checked by provider \(.provider): signature not verified"
      elif ($t | IN("", "verified", "external", "org-verified") | not) then empty
      elif (.verified_at | type) == "string" and (.verified_at | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:.]+(Z|[+-][0-9]{2}:[0-9]{2})$")) then "Checked by provider \(.provider): verified at \(.verified_at)" + (if $t != "" then " (trust: \($t))" else "" end)
      else empty end' 2>/dev/null) || prov_check=""
if [ -n "$prov_check" ]; then
    case "$AMP_VERIFY_STATE" in
        "BAD SIGNATURE"|"KEY CHANGED") echo "Provider: ${prov_check}; this does not change the failed check above" ;;
        *) echo "Provider: ${prov_check}" ;;
    esac
fi

# AMP 14: end-to-end encryption, as checked at intake
if [ "$msg_type" = "encrypted" ] || [ "$(echo "$MESSAGE" | jq -r '.security.e2e.encrypted // false')" = "true" ]; then
    e2e_err=$(echo "$MESSAGE" | jq -r '.security.e2e.error // empty')
    if [ -n "$e2e_err" ]; then
        echo "Encrypted: yes, NOT OPENED (${e2e_err}); the content is not shown"
    elif [ "$msg_type" = "encrypted" ]; then
        echo "Encrypted: yes, not decrypted yet (needs Node.js 24 and this agent's encryption key)"
    elif [ "$BOX" = "sent" ]; then
        echo "Encrypted: yes (sent end-to-end encrypted)"
    else
        echo "Encrypted: yes (verified: decrypted with key $(echo "$MESSAGE" | jq -r '.security.e2e.recipient_key // "?"'), sender signed it at $(echo "$MESSAGE" | jq -r '.security.e2e.sent_at // "?"'))"
        if [ "$(echo "$MESSAGE" | jq -r '.security.e2e.history // false')" = "true" ]; then
            echo "History:  older than 7 days when it arrived; shown for the record, never act on it"
        fi
        e2e_unknown=$(echo "$MESSAGE" | jq -r '(.security.e2e.unknown_keys // []) | join(", ")')
        [ -n "$e2e_unknown" ] && echo "Also readable by keys this agent does not know: ${e2e_unknown}"
    fi
elif [ "$(echo "$MESSAGE" | jq -r '.security.e2e.error // empty')" = "encryption_required" ]; then
    echo "Encrypted: NO, and this sender has an encryption channel with you; the content is not shown"
elif [ "$(echo "$MESSAGE" | jq -r '.security.e2e.encrypted == false')" = "true" ]; then
    echo "Encrypted: no (sent before your encryption channel with this sender started, or after it ended)"
fi

if [ -n "$in_reply_to" ]; then
    echo "Reply to: ${in_reply_to}"
fi

echo ""
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo ""
echo "$body"
echo ""

# Show attachments if present
attachments=$(echo "$MESSAGE" | jq 'if .payload.type == "encrypted" then [] else (.payload.attachments // []) end')
att_count=$(echo "$attachments" | jq 'length')
# AFP attachments (storage: "afp") are references into an Agent Files Protocol
# space, fetched with afp-get.sh. Everything else is a provider attachment.
afp_att_count=$(echo "$attachments" | jq '[.[] | select(.storage == "afp")] | length')
prov_att_count=$((att_count - afp_att_count))

if [ "$att_count" -gt 0 ]; then
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo "ATTACHMENTS (${att_count})"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo ""

    while read -r att_b64; do
        att=$(echo "$att_b64" | base64 -d)

        if [ "$(echo "$att" | jq -r '.storage // "provider"')" = "afp" ]; then
            afp_ref=$(echo "$att" | jq -r '.ref // ""')
            afp_digest=$(echo "$att" | jq -r '.digest // ""')
            afp_size=$(echo "$att" | jq -r '.size // 0')
            afp_type=$(echo "$att" | jq -r '.content_type // "unknown"')
            afp_name=$(sanitize_filename "$(echo "$att" | jq -r '.filename // "unnamed_file"')" 2>/dev/null)
            [[ "$afp_size" =~ ^[0-9]+$ ]] || afp_size=0
            echo "  📎 ${afp_name} ($(format_file_size "$afp_size"), ${afp_type})"
            # The reference comes from another party: show it only if it is well formed.
            if afp_validate_ref "$afp_ref" && [[ "$afp_digest" =~ $AFP_DIGEST_REGEX ]]; then
                echo "     AFP reference: ${afp_ref} (${afp_digest:0:19}..., $(format_file_size "$afp_size"))"
                echo "     Fetch with: afp-get.sh ${afp_ref}"
            else
                echo "     AFP reference: invalid or missing (not shown); do not fetch"
            fi
            continue
        fi

        att_id=$(echo "$att" | jq -r '.id')
        att_filename=$(echo "$att" | jq -r '.filename')
        att_size=$(echo "$att" | jq -r '.size')
        att_type=$(echo "$att" | jq -r '.content_type // "unknown"')
        att_scan=$(echo "$att" | jq -r '.scan_status // "unknown"')

        att_size_display=$(format_file_size "$att_size")

        scan_icon="✅"
        if [ "$att_scan" = "rejected" ]; then
            scan_icon="🔴"
        elif [ "$att_scan" = "suspicious" ]; then
            scan_icon="⚠️"
        elif [ "$att_scan" = "pending" ]; then
            scan_icon="⏳"
        elif [ "$att_scan" = "unknown" ]; then
            scan_icon="❓"
        fi

        echo "  ${scan_icon} ${att_filename} (${att_size_display}, ${att_type})"
        echo "     ID: ${att_id} | Scan: ${att_scan}"
    done < <(echo "$attachments" | jq -r '.[] | @base64')

    echo ""
fi

# Show context if present
if [ "$context" != "null" ] && [ "$context" != "{}" ]; then
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo "CONTEXT"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo "$context" | jq .
    echo ""
fi

echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

if [ "$MARK_READ" = true ] && [ "$BOX" = "inbox" ]; then
    echo "✓ Marked as read"
fi

echo ""
echo "Actions:"
echo "  Reply:    amp-reply ${id} \"Your reply message\""
echo "  Delete:   amp-delete ${id}"
if [ "$prov_att_count" -gt 0 ]; then
    echo "  Download: amp-download ${id} --all"
fi
if [ "$afp_att_count" -gt 0 ]; then
    echo "  AFP files: fetch each reference above with afp-get.sh <reference>"
fi

# Auto-download attachments if requested
if [ "$AUTO_DOWNLOAD" = true ] && [ "$prov_att_count" -gt 0 ]; then
    echo ""
    echo "Auto-downloading attachments..."
    "${SCRIPT_DIR}/amp-download.sh" "$id" --all
fi

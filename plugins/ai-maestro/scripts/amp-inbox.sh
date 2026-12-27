#!/bin/bash
# =============================================================================
# AMP Inbox - Check Messages
# =============================================================================
#
# List messages in your inbox.
#
# Usage:
#   amp-inbox              # Show unread messages
#   amp-inbox --all        # Show all messages
#   amp-inbox --count      # Just show count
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
STATUS_FILTER="unread"
COUNT_ONLY=false
JSON_OUTPUT=false
LIMIT=20

while [[ $# -gt 0 ]]; do
    case $1 in
        --all|-a)
            STATUS_FILTER="all"
            shift
            ;;
        --unread|-u)
            STATUS_FILTER="unread"
            shift
            ;;
        --read|-r)
            STATUS_FILTER="read"
            shift
            ;;
        --count|-c)
            COUNT_ONLY=true
            shift
            ;;
        --json|-j)
            JSON_OUTPUT=true
            shift
            ;;
        --limit|-l)
            LIMIT="$2"
            if [[ ! "$LIMIT" =~ ^[0-9]+$ ]] || [ "$LIMIT" -eq 0 ]; then
                echo "Error: --limit must be a positive integer"
                exit 1
            fi
            shift 2
            ;;
        --id)
            shift 2  # Already handled in pre-source parsing
            ;;
        --help|-h)
            echo "Usage: amp-inbox [--id UUID] [options]"
            echo ""
            echo "List messages in your inbox."
            echo ""
            echo "Options:"
            echo "  --id UUID       Operate as this agent (UUID from config.json)"
            echo "  --all, -a       Show all messages (default: unread only)"
            echo "  --unread, -u    Show only unread messages"
            echo "  --read, -r      Show only read messages"
            echo "  --count, -c     Show message count only"
            echo "  --json, -j      Output as JSON"
            echo "  --limit, -l N   Limit to N messages (default: 20)"
            echo "  --help, -h      Show this help"
            echo ""
            echo "Examples:"
            echo "  amp-inbox                # Check unread messages"
            echo "  amp-inbox --all          # Show all messages"
            echo "  amp-inbox --count        # Just show count"
            exit 0
            ;;
        *)
            echo "Unknown option: $1"
            echo "Run 'amp-inbox --help' for usage."
            exit 1
            ;;
    esac
done

# Require initialization
require_init

# Get messages
# End-to-end encrypted messages are decrypted and checked at intake (AMP 14.6), so the list shows real subjects
amp_e2e_intake_pending
amp_channel_sync_all
if ! MESSAGES=$(list_inbox "$STATUS_FILTER") || ! COUNT=$(echo "$MESSAGES" | jq -e 'length'); then
    echo "Error: the inbox could not be read. It is NOT empty: ${AMP_INBOX_DIR}" >&2
    exit 1
fi

# Apply limit
MESSAGES=$(echo "$MESSAGES" | jq ".[:${LIMIT}]")
SHOWN=$(echo "$MESSAGES" | jq 'length')

# Count only mode
if [ "$COUNT_ONLY" = true ]; then
    echo "$COUNT"
    exit 0
fi

# JSON output mode
if [ "$JSON_OUTPUT" = true ]; then
    echo "$MESSAGES"
    exit 0
fi

# Human-readable output
if [ "$COUNT" -eq 0 ]; then
    if [ "$STATUS_FILTER" = "unread" ]; then
        echo "📭 No unread messages"
    else
        echo "📭 No messages"
    fi
    echo ""
    echo "Your address: ${AMP_ADDRESS}"
    exit 0
fi

# Header
if [ "$STATUS_FILTER" = "unread" ]; then
    echo "📬 You have ${COUNT} unread message(s)"
else
    echo "📬 ${COUNT} message(s)"
fi
echo ""

# Display messages
while read -r msg_b64; do
    msg=$(echo "$msg_b64" | base64 -d)

    id=$(echo "$msg" | jq -r '.envelope.id')
    from=$(echo "$msg" | jq -r '.envelope.from')
    # The provider's name for the sender (AMP 04 local.from_name), never one the sender wrote
    from_name=$(echo "$msg" | jq -r '.local.from_name // empty')
    subject=$(echo "$msg" | jq -r '.envelope.subject')
    priority=$(echo "$msg" | jq -r '.envelope.priority')
    timestamp=$(echo "$msg" | jq -r '.envelope.timestamp')
    status=$(echo "$msg" | jq -r '.local.status // .metadata.status // "unread"')
    msg_type=$(echo "$msg" | jq -r '.payload.type // "notification"')

    # Format timestamp
    ts_display=$(format_timestamp "$timestamp")

    # Get indicators
    priority_icon=$(priority_indicator "$priority")
    status_icon=$(status_indicator "$status")

    # Check for attachments
    afp_att_count=$(echo "$msg" | jq '[.payload.attachments // [] | .[] | select(.storage == "afp")] | length')
    att_count=$(( $(echo "$msg" | jq '.payload.attachments // [] | length') - afp_att_count ))
    att_indicator=""
    if [ "$att_count" -gt 0 ]; then
        att_indicator=" [${att_count} file(s)]"
    fi
    if [ "$afp_att_count" -gt 0 ]; then
        att_indicator="${att_indicator} [${afp_att_count} AFP ref(s)]"
    fi

    # Truncate subject if too long
    if [ ${#subject} -gt 50 ]; then
        subject="${subject:0:47}..."
    fi

    echo "${status_icon} ${priority_icon} [${id}]"
    echo "   From: ${from_name:+${from_name} <}${from}${from_name:+>}"
    # Which of the agent's addresses it was sent to, when that is not the main one
    # (an agent registered in several tenants has one address in each).
    to_addr=$(echo "$msg" | jq -r '.envelope.to // empty')
    if [ -n "$to_addr" ] && [[ "$to_addr" == *@* ]] && [ -n "${AMP_ADDRESS:-}" ] && \
       [ "$(echo "$to_addr" | tr '[:upper:]' '[:lower:]')" != "$(echo "$AMP_ADDRESS" | tr '[:upper:]' '[:lower:]')" ]; then
        echo "   To: ${to_addr}"
    fi
    echo "   Subject: ${subject}${att_indicator}"
    echo "   Date: ${ts_display} | Type: ${msg_type}"
    AMP_VERIFY_OFFLINE=1 amp_verify_message "$msg" 2>/dev/null || true
    echo "   Signature: ${AMP_VERIFY_STATE:-UNVERIFIED}"
    echo ""
done < <(echo "$MESSAGES" | jq -r '.[] | @base64')

# Show if there are more
if [ "$SHOWN" -lt "$COUNT" ]; then
    echo "---"
    echo "Showing ${SHOWN} of ${COUNT} messages. Use --limit to see more."
fi

echo "---"
echo "To read a message: amp-read <message-id>"
echo "To reply: amp-reply <message-id> \"Your reply\""

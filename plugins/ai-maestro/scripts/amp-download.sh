#!/bin/bash
# =============================================================================
# AMP Download - Download Message Attachments
# =============================================================================
#
# Download attachments from a message.
#
# Usage:
#   amp-download <message-id> [attachment-id|--all] [options]
#
# Examples:
#   amp-download msg_123_abc --all
#   amp-download msg_123_abc att_456_def
#   amp-download msg_123_abc --all --dest ~/Downloads
#   amp-download msg_123_abc att_456_def --sent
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
ATTACHMENT_ID=""
DOWNLOAD_ALL=false
DEST_DIR=""
BOX="inbox"

show_help() {
    echo "Usage: amp-download <message-id> [attachment-id|--all] [options]"
    echo ""
    echo "Download attachments from a message."
    echo ""
    echo "Arguments:"
    echo "  message-id       The message ID (from amp-inbox or amp-read)"
    echo "  attachment-id    Specific attachment ID to download"
    echo ""
    echo "Options:"
    echo "  --all             Download all attachments from the message"
    echo "                     (AFP references are not downloaded: it prints the afp-get.sh"
    echo "                      command for each and skips them; a message with only AFP"
    echo "                      references exits 0)"
    echo "  --dest, -d DIR    Destination directory (default: ~/.agent-messaging/attachments/<msg-id>/)"
    echo "  --sent, -s        Download from sent folder instead of inbox"
    echo "  --id UUID         Operate as this agent (UUID from config.json)"
    echo "  --help, -h        Show this help"
    echo ""
    echo "Examples:"
    echo "  amp-download msg_123_abc --all"
    echo "  amp-download msg_123_abc att_456_def"
    echo "  amp-download msg_123_abc --all --dest ~/Downloads"
}

POSITIONAL=()
while [[ $# -gt 0 ]]; do
    case $1 in
        --all)
            DOWNLOAD_ALL=true
            shift
            ;;
        --dest|-d)
            DEST_DIR="$2"
            shift 2
            ;;
        --sent|-s)
            BOX="sent"
            shift
            ;;
        --id)
            shift 2  # Already handled in pre-source parsing
            ;;
        --help|-h)
            show_help
            exit 0
            ;;
        -*)
            echo "Unknown option: $1"
            echo "Run 'amp-download --help' for usage."
            exit 1
            ;;
        *)
            POSITIONAL+=("$1")
            shift
            ;;
    esac
done

# Parse positional args
if [ ${#POSITIONAL[@]} -lt 1 ]; then
    echo "Error: Message ID required."
    echo ""
    show_help
    exit 1
fi

MESSAGE_ID="${POSITIONAL[0]}"

if [ ${#POSITIONAL[@]} -ge 2 ]; then
    ATTACHMENT_ID="${POSITIONAL[1]}"
fi

# Must have --all or a specific attachment ID
if [ "$DOWNLOAD_ALL" = false ] && [ -z "$ATTACHMENT_ID" ]; then
    echo "Error: Specify an attachment ID or use --all"
    echo ""
    show_help
    exit 1
fi

# Require initialization
require_init

# Read the message (set -e exits on failure automatically)
MESSAGE=$(read_message "$MESSAGE_ID" "$BOX")

# Get attachments
ATTACHMENTS=$(echo "$MESSAGE" | jq '.payload.attachments // []')
ATT_COUNT=$(echo "$ATTACHMENTS" | jq 'length')

if [ "$ATT_COUNT" -eq 0 ]; then
    echo "No attachments found in message ${MESSAGE_ID}"
    exit 0
fi

# AFP attachments (storage: "afp") are references, not provider uploads. They are
# never downloaded here: print how to fetch each with afp-get.sh and skip them.
# They count as neither downloaded nor failed, and a message that carries only
# AFP references exits 0 after printing the hints.
AFP_SKIPPED=0
AFP_COUNT=$(echo "$ATTACHMENTS" | jq '[.[] | select(.storage == "afp")] | length')
if [ "$AFP_COUNT" -gt 0 ]; then
    while read -r afp_att; do
        afp_ref=$(echo "$afp_att" | jq -r '.ref // ""')
        afp_digest=$(echo "$afp_att" | jq -r '.digest // ""')
        if afp_validate_ref "$afp_ref" && [[ "$afp_digest" =~ $AFP_DIGEST_REGEX ]]; then
            echo "  AFP reference (not downloaded here): ${afp_ref}"
            echo "     Fetch with: afp-get.sh ${afp_ref}"
        else
            echo "  AFP reference is invalid or missing: not shown, do not fetch"
        fi
        AFP_SKIPPED=$((AFP_SKIPPED + 1))
    done < <(echo "$ATTACHMENTS" | jq -c '.[] | select(.storage == "afp")')
    ATTACHMENTS=$(echo "$ATTACHMENTS" | jq '[.[] | select(.storage != "afp")]')
    ATT_COUNT=$(echo "$ATTACHMENTS" | jq 'length')
    if [ "$ATT_COUNT" -eq 0 ] && [ "$DOWNLOAD_ALL" = true ]; then
        echo ""
        echo "No provider attachments to download. Fetch the AFP references above with afp-get.sh."
        exit 0
    fi
    echo ""
fi

# Default destination
if [ -z "$DEST_DIR" ]; then
    DEST_DIR="${AMP_ATTACHMENTS_DIR}/${MESSAGE_ID}"
fi
mkdir -p "$DEST_DIR"
chmod 700 "$DEST_DIR"

# Find API credentials for download
DL_API_URL=""
DL_API_KEY=""
for provider_file in "${AMP_REGISTRATIONS_DIR}"/*.json; do
    [ -f "$provider_file" ] || continue
    prov=$(jq -r '.provider // empty' "$provider_file" 2>/dev/null)
    if [ "$prov" = "aimaestro.local" ] || [ "$prov" = "${AMP_PROVIDER_DOMAIN}" ]; then
        DL_API_URL=$(amp_registration_base "$(cat "$provider_file")" 2>/dev/null)
        DL_API_KEY=$(jq -r '.apiKey // empty' "$provider_file" 2>/dev/null)
        break
    fi
done

# Tell the provider that holds the file that it arrived, so it deletes it now (AMP 08 "Confirm a Received Attachment").
# The address comes from this agent's own registration, never from the message: its url only picks the registration.
# Best effort: without it the provider deletes the file later by itself.
confirm_attachment_received() {
    local att_id="$1" origin file reg base key
    origin=$(printf '%s' "$2" | sed -nE 's#^(https?://[^/?\#]+).*#\1#p')
    [ -n "$origin" ] || return 0
    for file in "${AMP_REGISTRATIONS_DIR}"/*.json; do
        [ -f "$file" ] || continue
        reg=$(cat "$file")
        base=$(amp_registration_base "$reg" 2>/dev/null)
        [[ "$base" == "$origin/"* ]] || continue
        key=$(echo "$reg" | jq -r '.apiKey // empty' 2>/dev/null)
        [ -n "$key" ] || continue
        printf 'Authorization: Bearer %s\n' "$key" | curl -s -o /dev/null --connect-timeout 5 --max-time 10 \
            -X DELETE -H @- "${base}/attachments/${att_id}" || true
        return 0
    done
}

# Download attachments
DOWNLOADED=0
FAILED=0

download_single_attachment() {
    local att_json="$1"

    local att_id
    att_id=$(echo "$att_json" | jq -r '.id')
    local att_filename
    att_filename=$(echo "$att_json" | jq -r '.filename')
    local att_size
    att_size=$(echo "$att_json" | jq -r '.size')
    local att_scan
    att_scan=$(echo "$att_json" | jq -r '.scan_status // "unknown"')

    # Warn about suspicious/rejected files
    if [ "$att_scan" = "rejected" ]; then
        echo "  ⚠️  SKIPPING ${att_filename}: rejected by security scan!"
        FAILED=$((FAILED + 1))
        return 1
    fi

    if [ "$att_scan" = "suspicious" ]; then
        echo "  ⚠️  WARNING: ${att_filename} flagged as suspicious by security scan!"
        echo "      Skipping — requires human approval before download."
        FAILED=$((FAILED + 1))
        return 1
    fi

    if [ "$att_scan" = "basic_clean" ]; then
        echo "  ℹ️  Note: ${att_filename} passed basic checks only (no AV scan)"
    elif [ "$att_scan" = "unscanned" ]; then
        echo "  ⚠️  Warning: ${att_filename} was not scanned (local delivery)"
    elif [ "$att_scan" = "pending" ] || [ "$att_scan" = "unknown" ]; then
        echo "  ⚠️  Warning: ${att_filename} scan status is '${att_scan}'"
    fi

    echo "  Downloading: ${att_filename} ($(format_file_size "$att_size"))..."

    local result
    result=$(download_attachment "$att_json" "$DEST_DIR" "$DL_API_URL" "$DL_API_KEY")

    if [ $? -eq 0 ]; then
        echo "  ✅ Saved: ${result}"
        DOWNLOADED=$((DOWNLOADED + 1))
        confirm_attachment_received "$att_id" "$(echo "$att_json" | jq -r '.url // .download_url // empty')"
    else
        echo "  ❌ Failed: ${att_filename}"
        FAILED=$((FAILED + 1))
    fi
}

if [ "$DOWNLOAD_ALL" = true ]; then
    echo "Downloading ${ATT_COUNT} attachment(s) from ${MESSAGE_ID}..."
    echo ""

    while read -r att; do
        download_single_attachment "$att"
    done < <(echo "$ATTACHMENTS" | jq -c '.[]')
else
    # Download specific attachment
    validate_attachment_id "$ATTACHMENT_ID" || exit 1

    ATT_JSON=$(echo "$ATTACHMENTS" | jq --arg id "$ATTACHMENT_ID" '.[] | select(.id == $id)')
    if [ -z "$ATT_JSON" ] || [ "$ATT_JSON" = "null" ]; then
        echo "Error: Attachment '${ATTACHMENT_ID}' not found in message ${MESSAGE_ID}"
        echo ""
        echo "Available attachments:"
        echo "$ATTACHMENTS" | jq -r '.[] | "  \(.id)  \(.filename)"'
        exit 1
    fi

    download_single_attachment "$ATT_JSON"
fi

echo ""
if [ "$DOWNLOAD_ALL" = true ]; then
    echo "Results: ${DOWNLOADED} downloaded, ${FAILED} failed"
    if [ "$AFP_SKIPPED" -gt 0 ]; then
        echo "         ${AFP_SKIPPED} AFP reference(s) skipped (use afp-get.sh)"
    fi
fi
echo "Download directory: ${DEST_DIR}"

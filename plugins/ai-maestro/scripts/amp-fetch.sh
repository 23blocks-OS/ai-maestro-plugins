#!/bin/bash
# =============================================================================
# AMP Fetch - Fetch Messages from Providers
# =============================================================================
#
# Pull new messages from registered providers using the standard AMP API:
#   GET  /messages/pending       — fetch pending messages
#   DELETE /messages/pending/:id — acknowledge receipt
#
# All providers use the same endpoints. No provider-specific logic.
#
# Usage:
#   amp-fetch                    # Fetch from all providers
#   amp-fetch --provider crabmail.ai   # Fetch from specific provider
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
PROVIDER=""
VERBOSE=false
MARK_AS_FETCHED=true

show_help() {
    echo "Usage: amp-fetch [options]"
    echo ""
    echo "Fetch new messages from registered providers."
    echo ""
    echo "Options:"
    echo "  --provider, -p PROVIDER   Fetch from specific provider only"
    echo "  --verbose, -v             Show detailed output"
    echo "  --no-mark                 Don't mark messages as fetched on provider"
    echo "  --id UUID                 Operate as this agent (UUID from config.json)"
    echo "  --help, -h                Show this help"
    echo ""
    echo "Examples:"
    echo "  amp-fetch                     # Fetch from all registered providers"
    echo "  amp-fetch -p crabmail.ai      # Fetch from Crabmail only"
    echo "  amp-fetch --verbose           # Show details"
}

while [[ $# -gt 0 ]]; do
    case $1 in
        --provider|-p)
            PROVIDER="$2"
            shift 2
            ;;
        --verbose|-v)
            VERBOSE=true
            shift
            ;;
        --no-mark)
            MARK_AS_FETCHED=false
            shift
            ;;
        --id)
            shift 2  # Already handled in pre-source parsing
            ;;
        --help|-h)
            show_help
            exit 0
            ;;
        *)
            echo "Unknown option: $1"
            echo "Run 'amp-fetch --help' for usage."
            exit 1
            ;;
    esac
done

# Require initialization
require_init

# Acknowledge receipt on the provider (AMP standard: DELETE /v1/messages/pending/:id). Only once the message is on
# disk here, so a failed write leaves it at the provider for the next fetch.
ack_message() {
    [ "$MARK_AS_FETCHED" = true ] || return 0
    # msg_id is validated to [a-zA-Z0-9_-] so safe in path segment
    curl -s --connect-timeout 3 -X DELETE "${API_BASE}/messages/pending/${1}" \
        -H "Authorization: Bearer ${API_KEY}" \
        >/dev/null 2>&1 || true
}

# The tenant to compare a fetched message's sender with (determine_trust_level): the sender's own when the whole
# domain equals that of this agent's address at the provider, otherwise a value no address can have, so the message is
# external. A provider other than a *.local one must also say "verified" itself (its security block): it knows
# when a sender no longer counts as a member of the workspace; without that word the message stays external.
# Args: sender address, this agent's address at the provider, provider, the provider's security block (JSON or empty)
amp_fetch_tenant() {
    local from own provider="$3" prov_sec="$4"
    from=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')
    own=$(printf '%s' "$2" | tr '[:upper:]' '[:lower:]')
    if [[ "$from" == *"@"* ]] && [[ "$own" == *"@"* ]] && [ "${from##*@}" = "${own##*@}" ]; then
        if [[ "$provider" == *.local ]] || \
           [ "$(printf '%s' "$prov_sec" | jq -r '.trust // .trust_level // empty' 2>/dev/null)" = "verified" ]; then
            parse_address "$from"
            printf '%s' "${ADDR_TENANT:-default}"
            return 0
        fi
    fi
    printf '/other'
}

# Get list of providers to fetch from
if [ -n "$PROVIDER" ]; then
    PROVIDER_LOWER=$(echo "$PROVIDER" | tr '[:upper:]' '[:lower:]')
    REG_FILE="${AMP_REGISTRATIONS_DIR}/${PROVIDER_LOWER}.json"
    if [ ! -f "$REG_FILE" ]; then
        echo "Error: Not registered with ${PROVIDER}"
        echo ""
        echo "Register first: amp-register --provider ${PROVIDER}"
        exit 1
    fi
    PROVIDERS=("$PROVIDER_LOWER")
else
    # Find all registered providers
    PROVIDERS=()
    if [ -d "$AMP_REGISTRATIONS_DIR" ]; then
        for reg_file in "${AMP_REGISTRATIONS_DIR}"/*.json; do
            if [ -f "$reg_file" ]; then
                provider_name=$(basename "$reg_file" .json)
                PROVIDERS+=("$provider_name")
            fi
        done
    fi
fi

if [ ${#PROVIDERS[@]} -eq 0 ]; then
    echo "No providers registered."
    echo ""
    echo "Register with a provider first:"
    echo "  amp-register --provider crabmail.ai --tenant <your-tenant>"
    exit 0
fi

# Fetch from each provider
TOTAL_NEW=0

for provider in "${PROVIDERS[@]}"; do
    REG_FILE="${AMP_REGISTRATIONS_DIR}/${provider}.json"
    REGISTRATION=$(cat "$REG_FILE")

    API_URL=$(echo "$REGISTRATION" | jq -r '.apiUrl')
    API_KEY=$(echo "$REGISTRATION" | jq -r '.apiKey')
    EXTERNAL_ADDRESS=$(echo "$REGISTRATION" | jq -r '.address')

    # Use explicit fetchUrl from registration if available, otherwise the provider's API base
    # (AMP standard: GET /v1/messages/pending; a local provider's apiUrl already ends in /v1)
    API_BASE=$(amp_registration_base "$REGISTRATION")
    FETCH_ENDPOINT=$(echo "$REGISTRATION" | jq -r '.fetchUrl // empty')
    if [ -z "$FETCH_ENDPOINT" ]; then
        FETCH_ENDPOINT="${API_BASE}/messages/pending"
    fi

    if [ "$VERBOSE" = true ]; then
        echo "Fetching from ${provider}..."
        echo "  API: ${API_URL}"
        echo "  Fetch: ${FETCH_ENDPOINT}"
        echo "  Address: ${EXTERNAL_ADDRESS}"
    fi

    # Fetch messages from provider. A provider that cannot be reached is reported (HTTP 000) and the next
    # one is still polled: under set -e a failing curl used to end the whole run here.
    RESPONSE=$(curl -s -w "\n%{http_code}" --connect-timeout 5 --max-time 15 \
        -X GET "${FETCH_ENDPOINT}" \
        -H "Authorization: Bearer ${API_KEY}" \
        -H "Accept: application/json" 2>&1) || true

    HTTP_CODE=$(echo "$RESPONSE" | tail -n1)
    BODY=$(echo "$RESPONSE" | sed '$d')

    if [ "$HTTP_CODE" = "200" ]; then
        # The mailbox may have moved to another workspace of this provider: at once for mail to an address not known here
        if [[ "$provider" != *.local ]]; then
            if echo "$BODY" | jq -e --argjson own "$(amp_own_addresses_json)" \
                'any(.messages[]?.envelope.to | strings | ascii_downcase; . as $t | $own | index($t) | not)' >/dev/null 2>&1; then
                amp_registration_refresh "$REG_FILE" now
            else
                amp_registration_refresh "$REG_FILE"
            fi
            EXTERNAL_ADDRESS=$(jq -r '.address' "$REG_FILE")
            # Encryption channels (AMP 14.18): a notice of the provider is only a hint to read the list now
            if echo "$BODY" | jq -e 'any(.messages[]?.payload.context?; .amp_notice? == "channel")' >/dev/null 2>&1; then
                amp_channel_sync "$REG_FILE" now
            else
                amp_channel_sync "$REG_FILE"
            fi
        fi

        # Parse messages
        MESSAGE_COUNT=$(echo "$BODY" | jq '.messages | length' 2>/dev/null || echo "0")

        if [ "$MESSAGE_COUNT" = "0" ] || [ "$MESSAGE_COUNT" = "null" ]; then
            if [ "$VERBOSE" = true ]; then
                echo "  No new messages"
            fi
            continue
        fi

        if [ "$VERBOSE" = true ]; then
            echo "  Found ${MESSAGE_COUNT} new message(s)"
        fi

        # Process each message (use process substitution to avoid subshell variable scope issue)
        while read -r msg; do
            # Get message ID
            msg_id=$(echo "$msg" | jq -r '.envelope.id // .id')

            # Validate message ID format (security) - use strict format or server-assigned UUIDs
            if ! validate_message_id "$msg_id" 2>/dev/null && [[ ! "$msg_id" =~ ^[a-zA-Z0-9][a-zA-Z0-9_-]{3,63}$ ]]; then
                if [ "$VERBOSE" = true ]; then
                    echo "    Skipping invalid message ID: ${msg_id}"
                fi
                continue
            fi

            # Already delivered here (by this script or another client of the mailbox, AMP 12): ack it, do not write or announce it again
            if amp_already_delivered "${msg_id}" >/dev/null; then
                if [ "$VERBOSE" = true ]; then
                    echo "    Skipping ${msg_id} (already delivered)"
                fi
                ack_message "$msg_id"
                continue
            fi

            # What the provider says it checked (AMP 07 "Security Metadata", 04 "Stored Message Format"): kept
            # apart and only shown, never taken as this receiver's own check
            prov_sec=$(echo "$msg" | jq -c '(.security // .local.security) | objects' 2>/dev/null) || prov_sec=""
            # security is this receiver's record, never one the message brings along. From a provider other
            # than the local one, so is local (except the provider's name for the sender, 04 local.from_name),
            # and a sender key that comes with the message is never used: the key comes from the sender's provider
            msg=$(echo "$msg" | jq -c 'del(.security, .received_encrypted)') || continue
            if [[ "$provider" != *.local ]]; then
                msg=$(echo "$msg" | jq -c 'del(.sender_public_key) | .local = (((.local | objects | .from_name | strings) // null) as $n | if $n then {from_name: $n} else null end) | if .local == null then del(.local) else . end') || continue
            fi
            msg_encrypted=false
            [ "$(echo "$msg" | jq -r '.payload.type // empty')" = "encrypted" ] && msg_encrypted=true
            # Untrusted until intake opens it (intake rewrites security on success or failure)
            [ "$msg_encrypted" = true ] && msg=$(echo "$msg" | jq -c '.security = {trust_level: "untrusted"}')

            # Signature verification for fetched messages
            # If the message has a valid signature, verify it locally when possible.
            # Messages from the same provider are trusted (provider verified at route time).
            signature=$(echo "$msg" | jq -r '.envelope.signature // empty')
            sig_valid="false"

            # Check if message was relayed through the same provider we registered with
            # (provider already verified the signature at route/ingest time)
            msg_from=$(echo "$msg" | jq -r '.envelope.from // empty')
            msg_from_provider=""
            if [[ "$msg_from" == *"@"* ]]; then
                # Extract provider from address: name@tenant.provider → provider part
                msg_from_after_at="${msg_from#*@}"
                # If it has a dot, the provider is everything after the first dot
                if [[ "$msg_from_after_at" == *.* ]]; then
                    msg_from_provider="${msg_from_after_at#*.}"
                fi
            fi

            # Trust messages relayed through our registered provider
            # (an empty provider on either side never counts as a match)
            # unless that provider itself says the signature is missing or wrong
            if [ -n "$msg_from_provider" ] && [ -n "$provider" ] && \
               [ "$(printf '%s' "$prov_sec" | jq -r '.trust // .trust_level // empty' 2>/dev/null)" != "untrusted" ] && \
               { [ "$msg_from_provider" = "$provider" ] || \
                 [[ "$provider" == *".$msg_from_provider" ]] || \
                 [[ "$msg_from_provider" == *".$provider" ]]; }; then
                sig_valid="true"
            elif [ -n "$signature" ]; then
                # Different provider: verify with the sender's key, from this machine, the pin store or, at
                # first contact, the sender's own provider (amp_verify_message)
                amp_verify_message "$(echo "$msg" | jq -c 'del(.local)')" 2>/dev/null || true
                if [ "$AMP_VERIFY_STATE" = "VERIFIED" ]; then
                    sig_valid="true"
                elif [ "$AMP_VERIFY_STATE" != "UNVERIFIED" ] && [ "$VERBOSE" = true ]; then
                    echo "    ⚠️  ${AMP_VERIFY_STATE} for ${msg_id}: ${AMP_VERIFY_NOTE}"
                fi
            fi

            # Apply security module if available (an encrypted message is checked and scanned at intake, below)
            if [ "$msg_encrypted" = false ] && type apply_content_security &>/dev/null; then
                load_config 2>/dev/null || true
                # "Same tenant" is this agent's workspace AT THIS PROVIDER (its address there), never the local
                # AMP_TENANT: the two names are unrelated, and a workspace of the same name elsewhere is a stranger.
                msg=$(apply_content_security "$msg" "$(amp_fetch_tenant "$msg_from" "$EXTERNAL_ADDRESS" "$provider" "$prov_sec")" "$sig_valid")
            fi

            # Add additional metadata (including signature verification status)
            msg=$(echo "$msg" | jq \
                --arg receivedAt "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
                --arg provider "$provider" \
                --arg method "fetch" \
                --arg sigVerified "$sig_valid" \
                --argjson provSec "${prov_sec:-null}" \
                '.local = (.local // {}) + {
                    received_at: $receivedAt,
                    fetched_from: $provider,
                    delivery_method: $method,
                    signature_verified: ($sigVerified == "true"),
                    status: "unread"
                } + (if $provSec then {provider_security: ($provSec + {provider: $provider})} else {} end)')

            # Save to inbox (use sender subdirectory)
            from_addr=$(echo "$msg" | jq -r '.envelope.from')
            sender_dir=$(sanitize_address_for_path "$from_addr")
            msg_file="${AMP_INBOX_DIR}/${sender_dir}/${msg_id}.json"
            write_rc=1
            if mkdir -p "${AMP_INBOX_DIR}/${sender_dir}" 2>/dev/null; then
                write_rc=0
                printf '%s\n' "$msg" | amp_write_new_file "$msg_file" || write_rc=$?
            fi
            if [ "$write_rc" = 2 ]; then
                # Another client wrote it between the check above and now: its file stays as it is
                [ "$VERBOSE" = true ] && echo "    Skipping ${msg_id} (already delivered)"
                ack_message "$msg_id"
                continue
            elif [ "$write_rc" != 0 ]; then
                # Not acked, so the provider keeps it for the next fetch
                echo "    Error: could not save ${msg_id} to the inbox; it stays at ${provider}"
                continue
            fi
            # AMP 14.6: decrypt and verify now, with this fetch as the receive time (a relay's own time never counts)
            [ "$msg_encrypted" = true ] && amp_e2e_intake_file "$msg_file" --relay

            if [ "$VERBOSE" = true ]; then
                subject=$(echo "$msg" | jq -r '.envelope.subject')
                from=$(echo "$msg" | jq -r '.envelope.from')
                echo "    Saved: ${msg_id}"
                echo "      From: ${from}"
                echo "      Subject: ${subject}"
            fi

            # Check for suspicious attachments
            fetch_att_count=$(echo "$msg" | jq '.payload.attachments // [] | length' 2>/dev/null || echo "0")
            if [ "$fetch_att_count" -gt 0 ]; then
                while read -r fetch_att_b64; do
                    fetch_att=$(echo "$fetch_att_b64" | base64 -d)
                    fetch_scan=$(echo "$fetch_att" | jq -r '.scan_status // "unknown"')
                    fetch_att_name=$(echo "$fetch_att" | jq -r '.filename // "unknown"')
                    if [ "$fetch_scan" = "rejected" ]; then
                        echo "    ⚠️  WARNING: Attachment '${fetch_att_name}' rejected by security scan!"
                    elif [ "$fetch_scan" = "suspicious" ]; then
                        echo "    ⚠️  WARNING: Attachment '${fetch_att_name}' flagged as suspicious — requires human approval!"
                    elif [ "$fetch_scan" = "pending" ] || [ "$fetch_scan" = "unknown" ]; then
                        echo "    ⚠️  Attachment '${fetch_att_name}' scan status: ${fetch_scan}"
                    fi
                done < <(echo "$msg" | jq -r '.payload.attachments[]? | @base64' 2>/dev/null)
            fi

            TOTAL_NEW=$((TOTAL_NEW + 1))

            ack_message "$msg_id"
        done < <(echo "$BODY" | jq -c '.messages[]' 2>/dev/null)

    elif [ "$HTTP_CODE" = "401" ]; then
        echo "Error: Authentication failed for ${provider}"
        echo "  Your API key may have expired. Re-register with:"
        echo "  amp-register --provider ${provider} --force"

    elif [ "$HTTP_CODE" = "000" ]; then
        echo "Error: Could not connect to ${provider}"
        echo "  Check your internet connection."

    else
        echo "Error: Failed to fetch from ${provider} (HTTP ${HTTP_CODE})"
        ERROR_MSG=$(echo "$BODY" | jq -r '.error // .message // empty' 2>/dev/null)
        if [ -n "$ERROR_MSG" ]; then
            echo "  ${ERROR_MSG}"
        fi
    fi
done

# Summary
if [ "$TOTAL_NEW" -gt 0 ]; then
    echo ""
    echo "✅ Fetched ${TOTAL_NEW} new message(s)"
    echo ""
    echo "View messages: amp-inbox"
else
    echo "No new messages from external providers."
fi

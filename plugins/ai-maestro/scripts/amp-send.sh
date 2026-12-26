#!/bin/bash
# =============================================================================
# AMP Send - Send a Message
# =============================================================================
#
# Send a message to another agent.
#
# Usage:
#   amp-send <recipient> <subject> <message> [options]
#
# Examples:
#   amp-send alice "Hello" "How are you?"
#   amp-send backend-api@23blocks.crabmail.ai "Deploy" "Ready for deploy" --priority high
#   amp-send bob --type task "Review PR" "Please review PR #42"
#   amp-send alice "Report" "Attached" --attach-afp afp://shared/2026/10/report.pdf
#
# Attachments are either uploaded to the provider (--attach FILE) or referenced
# in an Agent Files Protocol space (--attach-afp REF, "storage": "afp"). An AFP
# attachment carries a reference and a digest, not the file, and skips the
# provider upload, scan and size limits.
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
RECIPIENT=""
SUBJECT=""
MESSAGE=""
BODY_FILE=""
BODY_STDIN=false
PRIORITY="normal"
TYPE="notification"
REPLY_TO=""
THREAD_ID=""
CONTEXT="null"
ATTACH_FILES=()
ATTACH_AFP=()
AFP_INCLUDE_LINK=false
ENCRYPT=false
VIA_PROVIDER=""
FROM_ALIAS=""

show_help() {
    echo "Usage: amp-send <recipient> <subject> <message> [options]"
    echo "       amp-send <recipient> <subject> --body-file PATH [options]"
    echo "       amp-send <recipient> <subject> --body-stdin [options]"
    echo ""
    echo "Send a message to another agent."
    echo ""
    echo "Arguments:"
    echo "  recipient   Agent address (e.g., alice, bob@tenant.provider)"
    echo "  subject     Message subject"
    echo "  message     Message body (omit if using --body-file or --body-stdin)"
    echo ""
    echo "Options:"
    echo "  --body-file PATH          Read message body from a file (avoids shell escaping"
    echo "                              issues with backticks, code blocks, box-drawing chars)"
    echo "  --body-stdin              Read message body from stdin"
    echo "  --priority, -p PRIORITY   low|normal|high|urgent (default: normal)"
    echo "  --type, -t TYPE           request|response|notification|task|status (default: notification)"
    echo "  --reply-to, -r ID         Message ID this is replying to"
    echo "  --context, -c JSON        Additional context as JSON"
    echo "  --attach, -a FILE         Attach a file (repeatable, max ${AMP_MAX_ATTACHMENTS} files,"
    echo "                              max $(format_file_size "$AMP_MAX_ATTACHMENT_SIZE")/file,"
    echo "                              max $(format_file_size "$AMP_MAX_TOTAL_ATTACHMENT_SIZE") total)"
    echo "  --attach-afp REF          Attach a file stored in an AFP space (repeatable). REF is"
    echo "                              afp://space/path or a reference object (JSON) from"
    echo "                              afp-put / afp-link. Carries a reference and digest only;"
    echo "                              no upload, scan or size limit. Needs the afp scripts"
    echo "                              for a bare afp:// reference."
    echo "  --afp-link                Include a time-limited download link (1 hour) in AFP"
    echo "                              attachments given as a bare afp:// reference"
    echo "  --encrypt                 End-to-end encrypt (AMP 14): only the recipient can read it."
    echo "                              Refuses, never falls back to plaintext, when the recipient"
    echo "                              cannot receive it. Needs Node.js 24. No attachments yet."
    echo "  --provider PROVIDER       Send through this registration. An address on a provider this"
    echo "                              agent is not registered with goes through its own provider,"
    echo "                              which forwards it (AMP 06); this picks which one when it has"
    echo "                              several. Not used for a local address or with --encrypt"
    echo "  --from ADDRESS            Send from this address, when the agent has two at the provider."
    echo "                              amp-reply sets it. Not used for a local address"
    echo "  --id UUID                 Operate as this agent (UUID from config.json)"
    echo "  --help, -h                Show this help"
    echo ""
    echo "Address formats:"
    echo "  alice                     → alice@default.local (local)"
    echo "  alice@myteam.local        → alice@myteam.local (local)"
    echo "  alice@acme.crabmail.ai    → alice@acme.crabmail.ai (external)"
    echo ""
    echo "Examples:"
    echo "  amp-send alice \"Hello\" \"How are you?\""
    echo "  amp-send backend-api \"Deploy\" \"Ready\" --priority high"
    echo "  amp-send bob@acme.crabmail.ai \"Help\" \"Need assistance\" --type request"
    echo "  amp-send alice \"Report\" --body-file report.md"
    echo "  cat reply.md | amp-send alice \"Reply\" --body-stdin"
}

# Parse positional and optional arguments
POSITIONAL=()
while [[ $# -gt 0 ]]; do
    case $1 in
        --priority|-p)
            PRIORITY="$2"
            shift 2
            ;;
        --type|-t)
            TYPE="$2"
            shift 2
            ;;
        --reply-to|-r)
            REPLY_TO="$2"
            shift 2
            ;;
        --thread-id)
            THREAD_ID="$2"
            shift 2
            ;;
        --context|-c)
            CONTEXT="$2"
            shift 2
            ;;
        --attach|-a)
            ATTACH_FILES+=("$2")
            shift 2
            ;;
        --attach-afp)
            ATTACH_AFP+=("$2")
            shift 2
            ;;
        --afp-link)
            AFP_INCLUDE_LINK=true
            shift
            ;;
        --body-file)
            BODY_FILE="$2"
            shift 2
            ;;
        --body-stdin)
            BODY_STDIN=true
            shift
            ;;
        --encrypt)
            ENCRYPT=true
            shift
            ;;
        --provider)
            VIA_PROVIDER="$2"
            shift 2
            ;;
        --from)
            FROM_ALIAS="$2"
            shift 2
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
            echo "Run 'amp-send --help' for usage."
            exit 1
            ;;
        *)
            POSITIONAL+=("$1")
            shift
            ;;
    esac
done

# Resolve body source: positional, file, or stdin (mutually exclusive)
_body_sources=0
[ -n "$BODY_FILE" ] && _body_sources=$((_body_sources + 1))
[ "$BODY_STDIN" = true ] && _body_sources=$((_body_sources + 1))
[ ${#POSITIONAL[@]} -ge 3 ] && _body_sources=$((_body_sources + 1))

if [ $_body_sources -gt 1 ]; then
    echo "Error: provide message body via exactly one of: positional arg, --body-file, --body-stdin"
    exit 1
fi

if [ ${#POSITIONAL[@]} -lt 2 ]; then
    echo "Error: Missing recipient or subject."
    echo ""
    show_help
    exit 1
fi

RECIPIENT="${POSITIONAL[0]}"
SUBJECT="${POSITIONAL[1]}"

if [ -n "$BODY_FILE" ]; then
    if [ ! -f "$BODY_FILE" ]; then
        echo "Error: --body-file path not found: $BODY_FILE"
        exit 1
    fi
    MESSAGE=$(cat "$BODY_FILE")
elif [ "$BODY_STDIN" = true ]; then
    MESSAGE=$(cat)
elif [ ${#POSITIONAL[@]} -ge 3 ]; then
    MESSAGE="${POSITIONAL[2]}"
else
    echo "Error: Missing message body. Provide as positional arg, --body-file PATH, or --body-stdin."
    echo ""
    show_help
    exit 1
fi

# Validate priority
if [[ ! "$PRIORITY" =~ ^(low|normal|high|urgent)$ ]]; then
    echo "Error: Invalid priority '${PRIORITY}'"
    echo "Valid values: low, normal, high, urgent"
    exit 1
fi

# Validate type
if [[ ! "$TYPE" =~ ^(request|response|notification|task|status|alert|update|handoff|ack|system)$ ]]; then
    echo "Error: Invalid type '${TYPE}'"
    echo "Valid values: request, response, notification, task, status, alert, update, handoff, ack, system"
    exit 1
fi

# Validate context is valid JSON (if provided)
if [ "$CONTEXT" != "null" ]; then
    if ! echo "$CONTEXT" | jq . >/dev/null 2>&1; then
        echo "Error: Invalid JSON context"
        exit 1
    fi
fi

# Require initialization
require_init

# =============================================================================
# End-to-end encrypted send (AMP 14.5, 14.9.4), only with --encrypt
# =============================================================================
# Resolve the recipient at its provider, verify its key bindings against its identity key and the pins, seal,
# and route the sealed message. Every failure stops the send: it never goes out in plaintext instead.
send_encrypted() {
    local reg="" f full from base api_key route_url info caps resp code res req out body sent
    parse_address "$RECIPIENT"
    full=$(parsed_address | tr '[:upper:]' '[:lower:]')
    if [ "$ADDR_IS_LOCAL" = true ]; then
        for f in "${AMP_REGISTRATIONS_DIR}"/*.json; do
            [ -f "$f" ] && [[ "$(jq -r '.provider // empty' "$f")" == *.local ]] && { reg=$(cat "$f"); break; }
        done
    elif is_registered "$ADDR_PROVIDER"; then
        reg=$(get_registration "$ADDR_PROVIDER")
    fi
    if [ -z "$reg" ]; then
        echo "❌ Not sent: --encrypt needs a registration with the provider for ${full} (amp-register)."
        return 1
    fi
    from=$(amp_sender_address "$reg" "$FROM_ALIAS") || { [ -z "$FROM_ALIAS" ] || return 1; }
    if [ -z "$from" ] || [ "$from" != "$(printf '%s' "$from" | tr '[:upper:]' '[:lower:]')" ]; then
        echo "❌ Not sent: this agent's address '${from}' is not lowercase, which an encrypted message needs (AMP 14.4)."
        return 1
    fi
    base=$(amp_registration_base "$reg")
    api_key=$(printf '%s' "$reg" | jq -r '.apiKey // empty')
    route_url=$(printf '%s' "$reg" | jq -r '.routeUrl // empty')

    info=$(curl -s --connect-timeout 5 --max-time 10 "${base}/info" 2>/dev/null) || info=""
    caps=$(printf '%s' "$info" | jq -c '.capabilities // []' 2>/dev/null) || caps='[]'
    [ -n "$caps" ] || caps='[]'

    resp=$(printf 'Authorization: Bearer %s\n' "$api_key" | curl -s -w "\n%{http_code}" --connect-timeout 5 --max-time 15 \
        "${base}/agents/resolve/$(jq -rn --arg a "$full" '$a | @uri')" -H @- 2>/dev/null) || true
    code=$(printf '%s\n' "$resp" | tail -n1)
    res=$(printf '%s\n' "$resp" | sed '$d')
    if [ "$code" != "200" ]; then
        echo "❌ Not sent: could not resolve ${full} at its provider (HTTP ${code})."
        return 1
    fi

    req=$(jq -n --arg from "$from" --arg to "$full" --arg subject "$SUBJECT" --arg priority "$PRIORITY" \
        --arg irt "$REPLY_TO" --arg type "$TYPE" --arg message "$MESSAGE" --argjson context "$CONTEXT" \
        --argjson resolution "$res" --argjson caps "$caps" \
        '{from: $from, to: $to, subject: $subject, priority: $priority,
          payload: ({type: $type, message: $message} + (if $context == null then {} else {context: $context} end)),
          resolution: $resolution, provider_capabilities: $caps}
         + (if $irt == "" then {} else {in_reply_to: $irt} end)')
    if ! out=$(printf '%s' "$req" | amp_e2e seal); then
        echo "❌ Not sent (and not sent in plaintext): $(printf '%s' "$out" | jq -r '.message // "the encryption helper failed"' 2>/dev/null) [$(printf '%s' "$out" | jq -r '.error // "error"' 2>/dev/null)]"
        return 1
    fi

    # REST /v1/route takes the flat body for every provider (AMP 08 "Request Format Variants", 14.5.6 step 7);
    # the provider adds id and timestamp, and amp/0.2 for an encrypted payload
    body=$(printf '%s' "$out" | jq -c '{to: .envelope.to, subject: .envelope.subject, priority: .envelope.priority, payload, signature: .envelope.signature}
        + (if $from == $main then {} else {from: $from} end)' --arg from "$from" --arg main "$(printf '%s' "$reg" | jq -r '.address // empty')")
    local body_file
    body_file=$(mktemp)
    printf '%s' "$body" > "$body_file"
    resp=$(printf 'Authorization: Bearer %s\nContent-Type: application/json\n' "$api_key" | \
        curl -s -w "\n%{http_code}" --connect-timeout 5 --max-time 15 -X POST "${route_url:-${base}/route}" -H @- \
        --data-binary "@${body_file}" 2>/dev/null) || true
    rm -f "$body_file"
    code=$(printf '%s\n' "$resp" | tail -n1)
    res=$(printf '%s\n' "$resp" | sed '$d')
    case "$code" in
        200|201|202) ;;
        *)
            echo "❌ Not sent (HTTP ${code}): $(printf '%s' "$res" | jq -r '[.error, .message] | map(select(. != null)) | join(": ")' 2>/dev/null)"
            return 1 ;;
    esac

    # 14.5.6 step 8: the sent copy is kept in plaintext, with its e2e record
    local msg_id
    msg_id=$(printf '%s' "$res" | jq -r '.id // empty')
    [ -n "$msg_id" ] || msg_id=$(generate_message_id)
    sent=$(printf '%s' "$out" | jq --arg id "$msg_id" --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
        '.sent_copy | .envelope += {id: $id, timestamp: $ts, thread_id: $id}')
    save_to_sent "$sent" >/dev/null || true

    echo "✅ Message sent end-to-end encrypted"
    echo ""
    echo "  To:        ${full}"
    echo "  Subject:   ${SUBJECT}"
    echo "  Priority:  ${PRIORITY}"
    echo "  ID:        ${msg_id}"
    echo "  Status:    $(printf '%s' "$res" | jq -r '.status // "sent"')"
    echo "  Encrypted: yes, to key $(printf '%s' "$out" | jq -r '.recipient_key')"
}

if [ "$ENCRYPT" = true ]; then
    if [ ${#ATTACH_FILES[@]} -gt 0 ] || [ ${#ATTACH_AFP[@]} -gt 0 ]; then
        echo "Error: --encrypt cannot carry attachments yet (encrypted attachments are not in this version)."
        exit 1
    fi
    amp_e2e_require || exit 1
    send_encrypted || exit 1
    exit 0
fi

# =============================================================================
# Attachment Validation
# =============================================================================

ATTACHMENTS_JSON="[]"

if [ ${#ATTACH_FILES[@]} -gt 0 ]; then
    # Check attachment count limit
    if [ ${#ATTACH_FILES[@]} -gt "$AMP_MAX_ATTACHMENTS" ]; then
        echo "Error: Too many attachments (${#ATTACH_FILES[@]}). Maximum is ${AMP_MAX_ATTACHMENTS}."
        exit 1
    fi

    TOTAL_ATTACH_SIZE=0
    for attach_file in "${ATTACH_FILES[@]}"; do
        # Check file exists
        if [ ! -f "$attach_file" ]; then
            echo "Error: Attachment not found: ${attach_file}"
            exit 1
        fi

        # Check file size
        local_size=$(wc -c < "$attach_file" | tr -d ' ')
        if [ "$local_size" -gt "$AMP_MAX_ATTACHMENT_SIZE" ]; then
            echo "Error: Attachment too large: $(basename "$attach_file") ($(format_file_size "$local_size"))"
            echo "  Maximum size per file: $(format_file_size "$AMP_MAX_ATTACHMENT_SIZE")"
            exit 1
        fi

        # Track total size
        TOTAL_ATTACH_SIZE=$((TOTAL_ATTACH_SIZE + local_size))
        if [ "$TOTAL_ATTACH_SIZE" -gt "$AMP_MAX_TOTAL_ATTACHMENT_SIZE" ]; then
            echo "Error: Total attachment size exceeds limit ($(format_file_size "$TOTAL_ATTACH_SIZE"))"
            echo "  Maximum total: $(format_file_size "$AMP_MAX_TOTAL_ATTACHMENT_SIZE")"
            exit 1
        fi

        # Check MIME type
        local_mime=$(detect_mime_type "$attach_file")
        if is_mime_blocked "$local_mime"; then
            echo "Error: Blocked file type: ${local_mime} ($(basename "$attach_file"))"
            echo "  Executable and script files are not allowed as attachments."
            exit 1
        fi

        echo "  Preparing attachment: $(basename "$attach_file") ($(format_file_size "$local_size"))"
    done
fi

# AFP attachments (storage: "afp"): validate and resolve before anything is
# uploaded or sent. They carry a reference and a digest, so the provider limits
# above (count, size, MIME) do not apply to them.
if [ ${#ATTACH_AFP[@]} -gt 0 ]; then
    for afp_input in "${ATTACH_AFP[@]}"; do
        afp_att=$(afp_attachment_from_ref "$afp_input" "$AFP_INCLUDE_LINK") || exit 1
        echo "  AFP reference: $(echo "$afp_att" | jq -r '.ref') ($(format_file_size "$(echo "$afp_att" | jq -r '.size')"))"
        ATTACHMENTS_JSON=$(echo "$ATTACHMENTS_JSON" | jq --argjson att "$afp_att" '. + [$att]')
    done
fi

# Determine routing
ROUTE=$(get_message_route "$RECIPIENT")

# The registration an external message goes out through. A recipient on a provider this agent is not registered
# with goes to the agent's own provider, which federates it (AMP 01 "Cross-Provider Messaging", 06 "Cross-Provider
# Message Flow"). Order: --provider; the recipient's provider; the only external registration; the one holding the
# primary address. Never the local (.local) provider unless --provider names it.
send_registration_for() {
    local route="$1" via f p prov addr candidates=() primary=() all=()
    via=$(printf '%s' "$VIA_PROVIDER" | tr '[:upper:]' '[:lower:]')
    if [ -n "$via" ] && [[ ! "$via" =~ ^[a-z0-9][a-z0-9.-]*$ ]]; then
        echo "Error: --provider must be a provider name such as example.com" >&2
        return 1
    fi
    for f in "${AMP_REGISTRATIONS_DIR}"/*.json; do
        [ -f "$f" ] || continue
        p=$(basename "$f" .json)
        prov=$(jq -r '.provider // empty' "$f" 2>/dev/null | tr '[:upper:]' '[:lower:]')
        addr=$(jq -r '.address // empty' "$f" 2>/dev/null)
        all+=("$p ($addr)")
        if [ -n "$via" ]; then
            if [ "$p" = "$via" ] || [ "$prov" = "$via" ]; then echo "$p"; return 0; fi
            continue
        fi
        # The registration with the recipient's provider wins (its file name may carry the tenant)
        if [ "$p" = "$route" ] || [ "$prov" = "$route" ]; then echo "$p"; return 0; fi
        [[ "$prov" == *.local || "$p" == *.local || "${addr##*@}" == *.local ]] && continue
        candidates+=("$p")
        [ -n "$AMP_ADDRESS" ] && [ "$addr" = "$AMP_ADDRESS" ] && primary+=("$p")
    done
    if [ -n "$via" ]; then
        echo "Error: Not registered with provider '${via}' (--provider). This agent's registrations:" >&2
        for p in "${all[@]}"; do echo "  $p" >&2; done
        return 1
    fi
    if [ ${#candidates[@]} -eq 1 ]; then echo "${candidates[0]}"; return 0; fi
    if [ ${#primary[@]} -eq 1 ]; then echo "${primary[0]}"; return 0; fi
    if [ ${#candidates[@]} -eq 0 ]; then
        {
            echo "Error: Not registered with provider '${route}'"
            echo ""
            echo "To send messages to ${route}, register with it, or with any provider that forwards to it:"
            echo "  amp-register --provider ${route}"
        } >&2
        return 1
    fi
    {
        echo "Error: this agent is not registered with '${route}', and more than one of its providers could forward the message:"
        for p in "${candidates[@]}"; do echo "  $p ($(jq -r '.address // empty' "${AMP_REGISTRATIONS_DIR}/${p}.json" 2>/dev/null))"; done
        echo "Choose one with --provider <provider>."
    } >&2
    return 1
}

SEND_PROVIDER="$ROUTE"
if [ "$ROUTE" != "local" ]; then
    SEND_PROVIDER=$(send_registration_for "$ROUTE") || exit 1
fi

# Create the message
MESSAGE_JSON=$(create_message "$RECIPIENT" "$SUBJECT" "$MESSAGE" "$TYPE" "$PRIORITY" "$REPLY_TO" "$CONTEXT" "$THREAD_ID")

# =============================================================================
# Upload Attachments (if any, and we have API credentials)
# =============================================================================

if [ ${#ATTACH_FILES[@]} -gt 0 ]; then
    # Find API credentials for upload
    UPLOAD_API_URL=""
    UPLOAD_API_KEY=""

    # A local message uploads to the local provider (any .local domain); an external one to the provider that
    # sends it, whose attachment URLs the recipient can reach (AMP 06 "Cross-Provider Attachment URLs")
    if [ "$ROUTE" = "local" ]; then
        for provider_file in "${AMP_REGISTRATIONS_DIR}"/*.json; do
            [ -f "$provider_file" ] || continue
            prov=$(jq -r '.provider // empty' "$provider_file" 2>/dev/null)
            if [[ "$prov" == *.local ]]; then
                UPLOAD_API_URL=$(amp_registration_base "$(cat "$provider_file")" 2>/dev/null)
                UPLOAD_API_KEY=$(jq -r '.apiKey // empty' "$provider_file" 2>/dev/null)
                break
            fi
        done
    else
        REG_FILE="${AMP_REGISTRATIONS_DIR}/${SEND_PROVIDER}.json"
        if [ -f "$REG_FILE" ]; then
            UPLOAD_API_URL=$(amp_registration_base "$(cat "$REG_FILE")" 2>/dev/null)
            UPLOAD_API_KEY=$(jq -r '.apiKey // empty' "$REG_FILE" 2>/dev/null)
        fi
    fi

    if [ -n "$UPLOAD_API_URL" ] && [ -n "$UPLOAD_API_KEY" ]; then
        for attach_file in "${ATTACH_FILES[@]}"; do
            echo "  Uploading: $(basename "$attach_file")..."
            att_meta=$(upload_attachment "$attach_file" "$UPLOAD_API_URL" "$UPLOAD_API_KEY")
            if [ $? -ne 0 ]; then
                echo "Error: Failed to upload attachment: $(basename "$attach_file")"
                exit 1
            fi
            ATTACHMENTS_JSON=$(echo "$ATTACHMENTS_JSON" | jq --argjson att "$att_meta" '. + [$att]')

            scan_status=$(echo "$att_meta" | jq -r '.scan_status')
            if [ "$scan_status" = "rejected" ]; then
                echo "Error: Attachment rejected by security scan: $(basename "$attach_file")"
                exit 1
            fi
        done
    else
        # No API — create local attachment metadata (for filesystem delivery)
        for attach_file in "${ATTACH_FILES[@]}"; do
            local_att_id=$(generate_attachment_id)
            local_filename=$(sanitize_filename "$(basename "$attach_file")")
            local_mime=$(detect_mime_type "$attach_file")
            local_size=$(wc -c < "$attach_file" | tr -d ' ')
            local_digest=$(compute_file_digest "$attach_file")

            # Copy file to attachments directory
            ensure_amp_dirs
            local_att_dir="${AMP_ATTACHMENTS_DIR}/${local_att_id}"
            mkdir -p "$local_att_dir"
            cp "$attach_file" "${local_att_dir}/${local_filename}"
            chmod 600 "${local_att_dir}/${local_filename}"

            # Verify digest after copy (S-P2-01: detect silent corruption)
            local_copy_digest=$(compute_file_digest "${local_att_dir}/${local_filename}")
            if [ "$local_copy_digest" != "$local_digest" ]; then
                echo "Error: Digest mismatch after copy for $(basename "$attach_file")" >&2
                rm -f "${local_att_dir}/${local_filename}"
                exit 1
            fi

            # Determine scan status: perform basic MIME verification locally
            # Full scanning (AV, injection) requires provider infrastructure
            # Use spec-defined values: basic_clean (MIME checks passed), unscanned (no checks)
            local_scan_status="unscanned"
            if is_mime_blocked "$local_mime"; then
                local_scan_status="rejected"
            else
                # MIME check passed - mark as basic_clean (required checks done, no AV)
                local_scan_status="basic_clean"
            fi

            local_uploaded_at=$(date -u +%Y-%m-%dT%H:%M:%SZ)

            att_meta=$(jq -n \
                --arg id "$local_att_id" \
                --arg filename "$local_filename" \
                --arg content_type "$local_mime" \
                --argjson size "$local_size" \
                --arg digest "$local_digest" \
                --arg scan_status "$local_scan_status" \
                --arg uploaded_at "$local_uploaded_at" \
                --arg expires_at "$(compute_expiry_date 7)" \
                '{id: $id, filename: $filename, content_type: $content_type, size: $size, digest: $digest, url: null, scan_status: $scan_status, uploaded_at: $uploaded_at, expires_at: $expires_at}')
            ATTACHMENTS_JSON=$(echo "$ATTACHMENTS_JSON" | jq --argjson att "$att_meta" '. + [$att]')
        done
    fi

fi

# Inject attachments array (provider and AFP) into the message payload
if [ "$(echo "$ATTACHMENTS_JSON" | jq 'length')" -gt 0 ]; then
    MESSAGE_JSON=$(echo "$MESSAGE_JSON" | jq --argjson atts "$ATTACHMENTS_JSON" '.payload.attachments = $atts')
fi

# =============================================================================
# Sign the message (required for all delivery methods)
# =============================================================================
# Create canonical string for signing
# Format: from|to|subject|priority|in_reply_to|payload_hash
#
# This format follows AMP Protocol v1.1 specification:
# - Signs only fields the CLIENT controls (not server-generated id/timestamp)
# - Includes priority to prevent escalation attacks
# - Includes in_reply_to to prevent thread hijacking
# - payload_hash covers entire payload content
#
# Use jq -cS for compact JSON with sorted keys (required for cross-language interop)
# Note: jq adds a trailing newline, so we remove it with tr before hashing
PAYLOAD_HASH=$(echo "$MESSAGE_JSON" | jq -cS '.payload' | tr -d '\n' | $OPENSSL_BIN dgst -sha256 -binary | base64 | tr -d '\n')
# Extract envelope fields in a single jq call for efficiency
FROM_ADDR=$(echo "$MESSAGE_JSON" | jq -r '.envelope.from')
TO_ADDR=$(echo "$MESSAGE_JSON" | jq -r '.envelope.to')
# The signature must cover the subject exactly as the envelope stores it. @tsv escaped a
# backslash, tab or newline, so the signed text differed from the stored one and every
# verifier that reads the envelope said BAD SIGNATURE. The trailing "x" keeps a final newline
# that command substitution would strip.
SUBJ=$(echo "$MESSAGE_JSON" | jq -j '.envelope.subject, "x"'); SUBJ="${SUBJ%x}"
# PRIORITY and REPLY_TO are already set from arguments (empty string if not provided)
SIGN_DATA="${FROM_ADDR}|${TO_ADDR}|${SUBJ}|${PRIORITY}|${REPLY_TO}|${PAYLOAD_HASH}"
SIGNATURE=$(sign_message "$SIGN_DATA")

# Local delivery has no server in between, so this script is the only checker. Record "valid"
# only when the signature just made verifies with our own public key, instead of assuming it.
LOCAL_SIG_VALID=false
if [ -n "$SIGNATURE" ] && verify_signature "$SIGN_DATA" "$SIGNATURE" "${AMP_KEYS_DIR}/public.pem"; then
    LOCAL_SIG_VALID=true
fi

# Add signature to message
MESSAGE_JSON=$(echo "$MESSAGE_JSON" | jq --arg sig "$SIGNATURE" '.envelope.signature = $sig')

# =============================================================================
# Helper: Send via AMP provider API
# =============================================================================
# Builds the flat API body, sends with timeouts, handles response.
# Used by both the registered and auto-registered code paths.
#
# Args: $1=send_url  $2=api_key  $3=full_recipient  $4=label (for display)
# Exits 0 on success, 1 on failure.
send_via_api() {
    local send_url="$1"
    local api_key="$2"
    local full_recipient="$3"
    local label="${4:-AMP routing}"

    local api_body
    api_body=$(jq -n \
        --arg to "$full_recipient" \
        --arg subject "$SUBJECT" \
        --arg priority "$PRIORITY" \
        --arg type "$TYPE" \
        --arg message "$MESSAGE" \
        --arg in_reply_to "$REPLY_TO" \
        --arg thread_id "$THREAD_ID" \
        --argjson context "$CONTEXT" \
        --argjson attachments "$ATTACHMENTS_JSON" \
        --arg signature "$SIGNATURE" \
        '{
            to: $to,
            subject: $subject,
            priority: $priority,
            payload: ({
                type: $type,
                message: $message,
                context: $context
            } + (if ($attachments | length) > 0 then {attachments: $attachments} else {} end)),
            in_reply_to: (if $in_reply_to == "" then null else $in_reply_to end),
            thread_id: (if $thread_id == "" then null else $thread_id end),
            signature: $signature
        }')

    local response
    response=$(curl -s -w "\n%{http_code}" --connect-timeout 5 --max-time 15 \
        -X POST "${send_url}" \
        -H "Content-Type: application/json" \
        -H "Authorization: Bearer ${api_key}" \
        -d @- <<<"$api_body" 2>&1)

    local http_code
    http_code=$(echo "$response" | tail -n1)
    local body
    body=$(echo "$response" | sed '$d')
    SEND_HTTP_CODE="$http_code"
    [ "$http_code" = "000" ] && [ "${SEND_QUIET_UNREACHABLE:-false}" = true ] && return 1

    if [ "$http_code" = "200" ] || [ "$http_code" = "201" ] || [ "$http_code" = "202" ]; then
        save_to_sent "$MESSAGE_JSON" >/dev/null

        local msg_id
        msg_id=$(echo "$body" | jq -r '.id // empty')
        [ -z "$msg_id" ] && msg_id=$(echo "$MESSAGE_JSON" | jq -r '.envelope.id')

        local delivery_status
        delivery_status=$(echo "$body" | jq -r '.status // "sent"')
        local delivery_method
        delivery_method=$(echo "$body" | jq -r '.method // "api"')

        echo "✅ Message sent via ${label}"
        echo ""
        echo "  To:       ${full_recipient}"
        echo "  Subject:  ${SUBJECT}"
        echo "  Priority: ${PRIORITY}"
        echo "  Type:     ${TYPE}"
        echo "  ID:       ${msg_id}"
        echo "  Status:   ${delivery_status}"
        echo "  Method:   ${delivery_method}"

        local att_count
        att_count=$(echo "$ATTACHMENTS_JSON" | jq 'length' 2>/dev/null || echo "0")
        if [ "$att_count" -gt 0 ]; then
            echo "  Attach:   ${att_count} file(s)"
        fi

        return 0
    else
        echo "❌ Failed to send via ${label} (HTTP ${http_code})"
        local error_msg
        error_msg=$(echo "$body" | jq -r '.error // .message // "Unknown error"' 2>/dev/null)
        if [ -n "$error_msg" ] && [ "$error_msg" != "null" ]; then
            echo "   Error: ${error_msg}"
        fi
        return 1
    fi
}

# =============================================================================
# Helper: Check if a registration is for a local provider (any .local domain)
# =============================================================================
is_local_provider_registration() {
    local provider_name="$1"
    [[ "$provider_name" == *.local ]]
}

# AI Maestro's message rules: a direct write into another agent's inbox would skip them, so it is refused when
# this host has rules (a deleted rules file still counts while its saved copy is there)
host_has_message_rules() {
    local f="${AIMAESTRO_POLICY_FILE:-$HOME/.aimaestro/policy.json}"
    [ -f "$f" ] || [ -f "${f}.last-good" ]
}
refuse_direct_write() {
    echo "❌ Not sent: the provider at ${1} is not answering, and this host has message rules"
    echo "   (~/.aimaestro/policy.json) that a direct write would skip. Start AI Maestro and send again."
    exit 1
}

# =============================================================================
# Routing Decision
# =============================================================================
# For "local" routes, check if we're registered with a local provider.
# If so, use the API for proper mesh routing; otherwise, fall back to filesystem.

if [ "$ROUTE" = "local" ]; then
    # Try to find a local provider registration
    LOCAL_PROVIDER_REG=""
    for provider_file in "${AMP_REGISTRATIONS_DIR}"/*.json; do
        [ -f "$provider_file" ] || continue
        provider=$(jq -r '.provider // empty' "$provider_file" 2>/dev/null)
        if is_local_provider_registration "$provider"; then
            LOCAL_PROVIDER_REG="$provider_file"
            break
        fi
    done

    if [ -n "$LOCAL_PROVIDER_REG" ] && [ -f "$LOCAL_PROVIDER_REG" ]; then
        # ==========================================================================
        # Local Provider Delivery
        # ==========================================================================
        # Priority: filesystem delivery if recipient is on this machine,
        # otherwise use the provider API for cross-host mesh routing.

        parse_address "$RECIPIENT"
        FULL_RECIPIENT=$(parsed_address)

        # Check if recipient exists on this filesystem first
        AGENTS_BASE_DIR="${HOME}/.agent-messaging/agents"
        RECIPIENT_UUID=$(_index_lookup "$ADDR_NAME" 2>/dev/null) || true
        if [ -n "$RECIPIENT_UUID" ]; then
            RECIPIENT_AMP_DIR="${AGENTS_BASE_DIR}/${RECIPIENT_UUID}"
        else
            RECIPIENT_AMP_DIR="${AGENTS_BASE_DIR}/${ADDR_NAME}"
        fi

        REGISTRATION=$(cat "$LOCAL_PROVIDER_REG")
        API_URL=$(echo "$REGISTRATION" | jq -r '.apiUrl')
        API_KEY=$(echo "$REGISTRATION" | jq -r '.apiKey')
        ROUTE_URL=$(echo "$REGISTRATION" | jq -r '.routeUrl // empty')
        SEND_URL="${ROUTE_URL:-${API_URL}/route}"
        RECIPIENT_HERE=false
        [ -d "${RECIPIENT_AMP_DIR}" ] && [ -f "${RECIPIENT_AMP_DIR}/config.json" ] && RECIPIENT_HERE=true

        # The provider delivers, to this machine too (AMP 05): it applies the host's rules, knows the sender by its
        # API key and wakes the recipient. Only when it does not answer is a recipient here written directly.
        SEND_QUIET_UNREACHABLE=$RECIPIENT_HERE
        if send_via_api "$SEND_URL" "$API_KEY" "$FULL_RECIPIENT" "AMP routing"; then
            :
        elif [ "$RECIPIENT_HERE" = true ] && [ "$SEND_HTTP_CODE" = "000" ]; then
            host_has_message_rules && refuse_direct_write "$API_URL"
            echo "  The provider at ${API_URL} is not answering; delivering straight to the recipient's inbox."
            save_to_sent "$MESSAGE_JSON" >/dev/null
            MSG_ID=$(echo "$MESSAGE_JSON" | jq -r '.envelope.id')

            RECIPIENT_INBOX="${RECIPIENT_AMP_DIR}/messages/inbox"
            FROM_ADDR=$(echo "$MESSAGE_JSON" | jq -r '.envelope.from')
            SENDER_DIR=$(sanitize_address_for_path "$FROM_ADDR")
            mkdir -p "${RECIPIENT_INBOX}/${SENDER_DIR}"

            # Strip local_path from attachments before delivery
            DELIVERY_MSG=$(echo "$MESSAGE_JSON" | jq \
                --arg received "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
                '.local = (.local // {}) + {received_at: $received, status: "unread"} |
                 .payload.attachments = [(.payload.attachments // [])[] | del(.local_path)]')

            # Apply content security (injection detection + wrapping) before writing
            if type apply_content_security &>/dev/null; then
                DELIVERY_MSG=$(apply_content_security "$DELIVERY_MSG" "${AMP_TENANT:-default}" "$LOCAL_SIG_VALID")
            fi

            echo "$DELIVERY_MSG" > "${RECIPIENT_INBOX}/${SENDER_DIR}/${MSG_ID}.json"

            # Wake the recipient now if a local AI Maestro is running (best effort, silent)

            amp_ring_doorbell "${RECIPIENT_UUID:-$ADDR_NAME}" "$MSG_ID"

            echo "✅ Message sent (local filesystem delivery)"
            echo ""
            echo "  To:       ${FULL_RECIPIENT}"
            echo "  Subject:  ${SUBJECT}"
            echo "  Priority: ${PRIORITY}"
            echo "  Type:     ${TYPE}"
            echo "  ID:       ${MSG_ID}"

            local_att_count=$(echo "$ATTACHMENTS_JSON" | jq 'length' 2>/dev/null || echo "0")
            if [ "$local_att_count" -gt 0 ]; then
                echo "  Attach:   ${local_att_count} file(s)"
            fi
        else
            exit 1
        fi

    else
        # ==========================================================================
        # No local provider registration found — attempt auto-registration
        # ==========================================================================
        echo "  No AMP registration found. Auto-registering..."

        # Read agent's public key
        AUTO_REG_PUBLIC_KEY=""
        if [ -f "${AMP_KEYS_DIR}/public.pem" ]; then
            AUTO_REG_PUBLIC_KEY=$(cat "${AMP_KEYS_DIR}/public.pem")
        fi

        # Read agent name and tenant from config (nested under .agent)
        AUTO_REG_NAME=$(jq -r '.agent.name // .name // empty' "$AMP_CONFIG" 2>/dev/null)
        AUTO_REG_TENANT=$(jq -r '.agent.tenant // .tenant // "default"' "$AMP_CONFIG" 2>/dev/null)

        AUTO_REG_SUCCESS=false

        if [ -n "$AUTO_REG_PUBLIC_KEY" ] && [ -n "$AUTO_REG_NAME" ]; then
            AUTO_REG_REQUEST=$(jq -n \
                --arg name "$AUTO_REG_NAME" \
                --arg tenant "$AUTO_REG_TENANT" \
                --arg publicKey "$AUTO_REG_PUBLIC_KEY" \
                '{
                    name: $name,
                    tenant: $tenant,
                    public_key: $publicKey,
                    key_algorithm: "Ed25519"
                }')

            # (a name already registered outside its own session proves the key: amp_register_request)
            AUTO_REG_RESPONSE=$(amp_register_request "${AMP_MAESTRO_URL}/api/v1/register" "$AUTO_REG_REQUEST" "" \
                --connect-timeout 3) || true

            AUTO_REG_HTTP=$(echo "$AUTO_REG_RESPONSE" | tail -n1)
            AUTO_REG_BODY=$(echo "$AUTO_REG_RESPONSE" | sed '$d')

            if [ "$AUTO_REG_HTTP" = "200" ] || [ "$AUTO_REG_HTTP" = "201" ]; then
                # Parse registration and save
                AUTO_API_KEY=$(echo "$AUTO_REG_BODY" | jq -r '.api_key // empty')
                AUTO_ADDRESS=$(echo "$AUTO_REG_BODY" | jq -r '.address // empty')
                AUTO_AGENT_ID=$(echo "$AUTO_REG_BODY" | jq -r '.agent_id // empty')
                AUTO_PROVIDER_NAME=$(echo "$AUTO_REG_BODY" | jq -r '.provider.name // "aimaestro.local"')
                AUTO_PROVIDER_ENDPOINT=$(echo "$AUTO_REG_BODY" | jq -r '.provider.endpoint // empty')
                AUTO_ROUTE_URL=$(echo "$AUTO_REG_BODY" | jq -r '.provider.route_url // empty')
                AUTO_FINGERPRINT=$(amp_own_fingerprint)

                if [ -n "$AUTO_API_KEY" ]; then
                    ensure_amp_dirs
                    REG_FILE="${AMP_REGISTRATIONS_DIR}/${AUTO_PROVIDER_NAME}.json"

                    # Create the file 0600 first: it holds the provider API key.
                    ( umask 077; : > "$REG_FILE" )
                    jq -n \
                        --arg provider "$AUTO_PROVIDER_NAME" \
                        --arg apiUrl "${AUTO_PROVIDER_ENDPOINT:-${AMP_MAESTRO_URL}/api/v1}" \
                        --arg routeUrl "${AUTO_ROUTE_URL:-${AUTO_PROVIDER_ENDPOINT:-${AMP_MAESTRO_URL}/api/v1}/route}" \
                        --arg agentName "$AUTO_REG_NAME" \
                        --arg tenant "$AUTO_REG_TENANT" \
                        --arg address "${AUTO_ADDRESS:-${AUTO_REG_NAME}@${AUTO_REG_TENANT}.${AMP_PROVIDER_DOMAIN}}" \
                        --arg apiKey "$AUTO_API_KEY" \
                        --arg providerAgentId "$AUTO_AGENT_ID" \
                        --arg fingerprint "$AUTO_FINGERPRINT" \
                        --arg registeredAt "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
                        '{
                            provider: $provider,
                            apiUrl: $apiUrl,
                            routeUrl: $routeUrl,
                            agentName: $agentName,
                            tenant: $tenant,
                            address: $address,
                            apiKey: $apiKey,
                            providerAgentId: $providerAgentId,
                            fingerprint: $fingerprint,
                            registeredAt: $registeredAt
                        }' > "$REG_FILE"
                    chmod 600 "$REG_FILE"

                    echo "  ✅ AMP identity registered"
                    AUTO_REG_SUCCESS=true

                    # Send via the newly-registered provider
                    parse_address "$RECIPIENT"
                    FULL_RECIPIENT=$(parsed_address)

                    AUTO_SEND_URL="${AUTO_ROUTE_URL:-${AUTO_PROVIDER_ENDPOINT:-${AMP_MAESTRO_URL}/api/v1}/route}"
                    send_via_api "$AUTO_SEND_URL" "$AUTO_API_KEY" "$FULL_RECIPIENT" "AMP routing (auto-registered)" || exit 1
                fi
            elif [ "$AUTO_REG_HTTP" = "409" ]; then
                echo "  ⚠️  AMP identity already registered but local config is missing."
                echo "     Re-run: amp-init.sh --force --auto"
            fi
        fi

        # If auto-registration failed, check if recipient is truly local
        if [ "$AUTO_REG_SUCCESS" = false ]; then
            parse_address "$RECIPIENT"
            FULL_RECIPIENT=$(parsed_address)

            AGENTS_BASE_DIR="${HOME}/.agent-messaging/agents"
            # Look up recipient UUID from .index.json
            RECIPIENT_UUID=$(_index_lookup "$ADDR_NAME" 2>/dev/null) || true
            if [ -n "$RECIPIENT_UUID" ]; then
                RECIPIENT_AMP_DIR="${AGENTS_BASE_DIR}/${RECIPIENT_UUID}"
            else
                RECIPIENT_AMP_DIR="${AGENTS_BASE_DIR}/${ADDR_NAME}"
            fi

            if [ -d "${RECIPIENT_AMP_DIR}" ] && [ -f "${RECIPIENT_AMP_DIR}/config.json" ]; then
                # Recipient IS on this machine - filesystem delivery is valid
                host_has_message_rules && refuse_direct_write "${AMP_MAESTRO_URL}"
                save_to_sent "$MESSAGE_JSON" >/dev/null
                MSG_ID=$(echo "$MESSAGE_JSON" | jq -r '.envelope.id')

                RECIPIENT_INBOX="${RECIPIENT_AMP_DIR}/messages/inbox"
                FROM_ADDR=$(echo "$MESSAGE_JSON" | jq -r '.envelope.from')
                SENDER_DIR=$(sanitize_address_for_path "$FROM_ADDR")
                mkdir -p "${RECIPIENT_INBOX}/${SENDER_DIR}"

                # Strip local_path from attachments before delivery
                DELIVERY_MSG=$(echo "$MESSAGE_JSON" | jq \
                    --arg received "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
                    '.local = (.local // {}) + {received_at: $received, status: "unread"} |
                     .payload.attachments = [(.payload.attachments // [])[] | del(.local_path)]')

                # Apply content security (injection detection + wrapping) before writing
                if type apply_content_security &>/dev/null; then
                    DELIVERY_MSG=$(apply_content_security "$DELIVERY_MSG" "${AMP_TENANT:-default}" "$LOCAL_SIG_VALID")
                fi

                echo "$DELIVERY_MSG" > "${RECIPIENT_INBOX}/${SENDER_DIR}/${MSG_ID}.json"

                # Wake the recipient now if a local AI Maestro is running (best effort, silent)

                amp_ring_doorbell "${RECIPIENT_UUID:-$ADDR_NAME}" "$MSG_ID"

                echo "✅ Message sent (local filesystem delivery)"
                echo ""
                echo "  To:       ${FULL_RECIPIENT}"
                echo "  Subject:  ${SUBJECT}"
                echo "  Priority: ${PRIORITY}"
                echo "  Type:     ${TYPE}"
                echo "  ID:       ${MSG_ID}"

                fs_att_count=$(echo "$ATTACHMENTS_JSON" | jq 'length' 2>/dev/null || echo "0")
                if [ "$fs_att_count" -gt 0 ]; then
                    echo "  Attach:   ${fs_att_count} file(s)"
                fi
            else
                # Recipient NOT on this machine AND no AMP registration
                echo "❌ Cannot deliver message to '${FULL_RECIPIENT}'"
                echo ""
                echo "  The recipient '${ADDR_NAME}' was not found on this machine,"
                echo "  and this agent has no AMP identity for cross-host routing."
                echo ""
                echo "  To fix this, run:"
                echo "    amp-init.sh --force --auto"
                echo ""
                echo "  This will create an AMP identity and enable cross-host messaging."
                exit 1
            fi
        fi
    fi

else
    # ==========================================================================
    # External Delivery (via provider)
    # ==========================================================================
    # External providers take the same flat /v1/route body as AI Maestro. The
    # message is re-signed with the agent's external address before sending.

    # Load the registration chosen above (send_registration_for)
    REGISTRATION=$(get_registration "$SEND_PROVIDER")
    API_URL=$(echo "$REGISTRATION" | jq -r '.apiUrl')
    API_KEY=$(echo "$REGISTRATION" | jq -r '.apiKey')
    ROUTE_URL=$(echo "$REGISTRATION" | jq -r '.routeUrl // empty')
    MAIN_ADDRESS=$(echo "$REGISTRATION" | jq -r '.address')
    EXTERNAL_ADDRESS=$(amp_sender_address "$REGISTRATION" "$FROM_ALIAS") || exit 1

    # Update the 'from' address to use external address
    MESSAGE_JSON=$(echo "$MESSAGE_JSON" | jq --arg from "$EXTERNAL_ADDRESS" '.envelope.from = $from')

    # Re-sign the message with the external address
    # Format: from|to|subject|priority|in_reply_to|payload_hash (AMP Protocol v1.1)
    EXT_FROM_ADDR=$(echo "$MESSAGE_JSON" | jq -r '.envelope.from')
    EXT_TO_ADDR=$(echo "$MESSAGE_JSON" | jq -r '.envelope.to')
    EXT_SUBJ=$(echo "$MESSAGE_JSON" | jq -r '.envelope.subject')
    EXT_PRIORITY=$(echo "$MESSAGE_JSON" | jq -r '.envelope.priority // "normal"')
    EXT_REPLY_TO=$(echo "$MESSAGE_JSON" | jq -r '.envelope.in_reply_to // ""')
    EXT_PAYLOAD_HASH=$(echo "$MESSAGE_JSON" | jq -cS '.payload' | tr -d '\n' | $OPENSSL_BIN dgst -sha256 -binary | base64 | tr -d '\n')
    SIGN_DATA="${EXT_FROM_ADDR}|${EXT_TO_ADDR}|${EXT_SUBJ}|${EXT_PRIORITY}|${EXT_REPLY_TO}|${EXT_PAYLOAD_HASH}"
    SIGNATURE=$(sign_message "$SIGN_DATA")

    # Add signature to message
    MESSAGE_JSON=$(echo "$MESSAGE_JSON" | jq --arg sig "$SIGNATURE" '.envelope.signature = $sig')

    # REST /v1/route takes the flat body and the provider builds the envelope (AMP 08, "Request Format
    # Variants"); {envelope, payload} is only for provider-to-provider federation
    # 'from' only for the second address: a provider without them takes the sender from the API key (AMP 08)
    EXT_SEND_BODY=$(echo "$MESSAGE_JSON" | jq --arg main "$MAIN_ADDRESS" '{
        to: .envelope.to,
        subject: .envelope.subject,
        priority: (.envelope.priority // "normal"),
        in_reply_to: (.envelope.in_reply_to // null),
        thread_id: (.envelope.thread_id // null),
        payload: (.payload | if .attachments then .attachments = [.attachments[] | del(.local_path)] else . end),
        signature: .envelope.signature
    } + (if .envelope.from == $main then {} else {from: .envelope.from} end)')
    EXT_SEND_URL="${ROUTE_URL:-${API_URL}/v1/route}"
    RESPONSE=$(curl -s -w "\n%{http_code}" --connect-timeout 5 --max-time 15 \
        -X POST "${EXT_SEND_URL}" \
        -H "Content-Type: application/json" \
        -H "Authorization: Bearer ${API_KEY}" \
        -d @- <<<"$EXT_SEND_BODY")

    HTTP_CODE=$(echo "$RESPONSE" | tail -n1)
    BODY=$(echo "$RESPONSE" | sed '$d')

    if [ "$HTTP_CODE" = "200" ] || [ "$HTTP_CODE" = "201" ] || [ "$HTTP_CODE" = "202" ]; then
        # Save to sent folder
        save_to_sent "$MESSAGE_JSON" >/dev/null

        MSG_ID=$(echo "$MESSAGE_JSON" | jq -r '.envelope.id')
        parse_address "$RECIPIENT"
        FULL_RECIPIENT=$(parsed_address)

        DELIVERY_STATUS=$(echo "$BODY" | jq -r '.status // "queued"' 2>/dev/null)

        echo "✅ Message sent via ${SEND_PROVIDER}"
        echo ""
        echo "  To:       ${FULL_RECIPIENT}"
        echo "  Subject:  ${SUBJECT}"
        echo "  Priority: ${PRIORITY}"
        echo "  Type:     ${TYPE}"
        echo "  ID:       ${MSG_ID}"
        echo "  Status:   ${DELIVERY_STATUS}"

        ext_att_count=$(echo "$ATTACHMENTS_JSON" | jq 'length' 2>/dev/null || echo "0")
        if [ "$ext_att_count" -gt 0 ]; then
            echo "  Attach:   ${ext_att_count} file(s)"
        fi
    else
        echo "❌ Failed to send message (HTTP ${HTTP_CODE})"
        ERROR_MSG=$(echo "$BODY" | jq -r '.error // .message // "Unknown error"' 2>/dev/null)
        if [ -n "$ERROR_MSG" ] && [ "$ERROR_MSG" != "null" ]; then
            echo "   Error: ${ERROR_MSG}"
        fi
        exit 1
    fi
fi

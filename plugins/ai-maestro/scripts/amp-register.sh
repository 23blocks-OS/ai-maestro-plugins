#!/bin/bash
# =============================================================================
# AMP Register - Register with External Provider
# =============================================================================
#
# Register your agent with an external AMP provider (like Crabmail).
# This enables sending/receiving messages with agents on other providers.
#
# Usage:
#   amp-register --provider crabmail.ai --user-key uk_xxx
#   amp-register --provider crabmail.ai --user-key uk_xxx --name myagent
#   AMP_USER_KEY=uk_xxx amp-register --provider crabmail.ai   # key kept out of ps
#
# For providers that don't require user key (legacy):
#   amp-register --provider myprovider.com --tenant mycompany
#
# =============================================================================

set -e

# The User Key from the environment, taken before any other program starts so none of them inherits it
_AMP_ENV_USER_KEY="${AMP_USER_KEY:-}"
unset AMP_USER_KEY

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

# Helper function to get API URL for known providers
get_provider_api() {
    local provider="$1"
    case "$provider" in
        crabmail.ai|crabmail) echo "https://api.crabmail.ai" ;;
        *) echo "" ;;
    esac
}

# Helper function to check if provider requires user key
provider_requires_user_key() {
    local provider="$1"
    case "$provider" in
        crabmail.ai|crabmail) return 0 ;;  # true
        *) return 1 ;;  # false
    esac
}

# Parse arguments
PROVIDER=""
TENANT=""
NAME=""
API_URL=""
USER_KEY=""
export -n USER_KEY  # a USER_KEY exported by the caller must not reach curl, jq or openssl
MAKE_PRIMARY=false
FORCE=false
KEY_DELIVERY="response"

show_help() {
    echo "Usage: amp-register --provider <provider> --user-key <key> [options]"
    echo ""
    echo "Register your agent with an external AMP provider."
    echo ""
    echo "Required:"
    echo "  --provider, -p PROVIDER   Provider domain (e.g., crabmail.ai)"
    echo ""
    echo "Authentication (one of):"
    echo "  --user-key, -k KEY        User Key from provider dashboard (e.g., uk_xxx)"
    echo "  --token TOKEN             Alias for --user-key"
    echo "  AMP_USER_KEY (env)        The User Key from the environment, so it does not show in ps;"
    echo "                            used when --user-key is not given"
    echo "  --tenant, -t TENANT       Organization name (also sent with --user-key when the provider needs it)"
    echo "  --primary                 Make this address the agent's primary address in config.json"
    echo "                            (default: only when the current primary belongs to no other registration)"
    echo ""
    echo "Options:"
    echo "  --name, -n NAME           Agent name (default: from local config)"
    echo "  --api-url, -a URL         Custom API URL (for self-hosted providers)"
    echo "                            MUST include the API base path — the script"
    echo "                            posts to {API_URL}/v1/register, so"
    echo "                            http://localhost:23000 gives a 404 that reads"
    echo "                            like the provider is down."
    echo "                            Correct: http://localhost:23000/api"
    echo "  --key-delivery MODE       response (default): the API key comes in the registration answer"
    echo "                            claim: no key in the answer; this agent then claims one by signing"
    echo "                            a one-time challenge with its own key (provider needs claim-key:v1)"
    echo "  --force, -f               Re-register even if already registered"
    echo "  --id UUID                 Operate as this agent (UUID from config.json)"
    echo "  --help, -h                Show this help"
    echo ""
    echo "Supported providers:"
    echo "  - crabmail.ai            Crabmail (requires --user-key)"
    echo ""
    echo "Examples:"
    echo "  # Register with Crabmail (get user key from dashboard)"
    echo "  amp-register --provider crabmail.ai --user-key uk_dXNyXzEyMzQ1"
    echo ""
    echo "  # The same, with the key kept off the command line"
    echo "  read -rs k && AMP_USER_KEY=\"\$k\" amp-register --provider crabmail.ai; unset k"
    echo ""
    echo "  # Register with custom name"
    echo "  amp-register -p crabmail.ai -k uk_xxx -n backend-api"
    echo ""
    echo "  # Self-hosted AI Maestro — note the /api on the URL"
    echo "  amp-register --provider aimaestro.local --tenant myorg \\"
    echo "               --api-url http://localhost:23000/api"
    echo ""
    echo "  # No API key in the answer: claim it with this agent's key"
    echo "  amp-register -p amp.example.com -k uk_xxx --key-delivery claim"
    echo ""
    echo "  # Legacy: Provider without user key auth"
    echo "  amp-register -p myprovider.com -t mycompany"
}

while [[ $# -gt 0 ]]; do
    case $1 in
        --provider|-p)
            PROVIDER="$2"
            shift 2
            ;;
        --tenant|-t)
            TENANT="$2"
            shift 2
            ;;
        --user-key|-k|--token)
            USER_KEY="$2"
            shift 2
            ;;
        --name|-n)
            NAME="$2"
            shift 2
            ;;
        --api-url|-a)
            API_URL="$2"
            shift 2
            ;;
        --force|-f)
            FORCE=true
            shift
            ;;
        --primary)
            MAKE_PRIMARY=true
            shift
            ;;
        --key-delivery)
            KEY_DELIVERY="$2"
            shift 2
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
            echo "Run 'amp-register --help' for usage."
            exit 1
            ;;
    esac
done

# --user-key wins; otherwise the environment, which other users cannot read in ps
USER_KEY="${USER_KEY:-$_AMP_ENV_USER_KEY}"
unset _AMP_ENV_USER_KEY

# Validate required arguments
if [ -z "$PROVIDER" ]; then
    echo "Error: Provider required (--provider)"
    echo ""
    show_help
    exit 1
fi

case "$KEY_DELIVERY" in
    response|claim) ;;
    *) echo "Error: --key-delivery must be response or claim"; exit 1 ;;
esac

# Normalize provider name for lookups
PROVIDER_LOWER=$(echo "$PROVIDER" | tr '[:upper:]' '[:lower:]')

# Check if provider requires user key
if provider_requires_user_key "$PROVIDER_LOWER"; then
    if [ -z "$USER_KEY" ]; then
        echo "Error: ${PROVIDER} requires a User Key for registration"
        echo ""
        echo "Get your User Key from the ${PROVIDER} dashboard, then run:"
        echo "  amp-register --provider ${PROVIDER} --user-key uk_xxx"
        echo "or set AMP_USER_KEY in the environment instead of --user-key."
        echo ""
        exit 1
    fi
    # Validate user key format
    if [[ ! "$USER_KEY" =~ ^uk_ ]]; then
        echo "Error: Invalid User Key format. Expected: uk_xxx"
        exit 1
    fi
elif [ -z "$TENANT" ] && [ -z "$USER_KEY" ]; then
    echo "Error: Either --user-key (or AMP_USER_KEY) or --tenant required"
    echo ""
    show_help
    exit 1
fi

# Require local initialization first
require_init

# Use local agent name if not specified
if [ -z "$NAME" ]; then
    NAME="$AMP_AGENT_NAME"
fi

# Get API URL (PROVIDER_LOWER already set above)
if [ -z "$API_URL" ]; then
    API_URL=$(get_provider_api "$PROVIDER_LOWER")
    if [ -z "$API_URL" ]; then
        # Assume standard API URL format
        API_URL="https://api.${PROVIDER_LOWER}"
    fi
fi

# Check if already registered
REG_FILE="${AMP_REGISTRATIONS_DIR}/${PROVIDER_LOWER}.json"
if [ -f "$REG_FILE" ] && [ "$FORCE" != true ]; then
    echo "Already registered with ${PROVIDER}"
    echo ""
    EXISTING=$(cat "$REG_FILE")
    echo "  Address: $(echo "$EXISTING" | jq -r '.address')"
    echo "  Registered: $(echo "$EXISTING" | jq -r '.registeredAt')"
    echo ""
    echo "Use --force to re-register."
    exit 0
fi

echo "Registering with ${PROVIDER}..."
echo ""
echo "  Provider: ${PROVIDER}"
echo "  API:      ${API_URL}"
if [ -n "$USER_KEY" ]; then
    echo "  Auth:     User Key (${USER_KEY:0:6}...)"
fi
if [ -n "$TENANT" ]; then
    echo "  Tenant:   ${TENANT}"
fi
echo "  Name:     ${NAME}"
echo ""

# Get public key
PUBLIC_KEY_HEX=$(get_public_key_hex)
if [ -z "$PUBLIC_KEY_HEX" ]; then
    echo "Error: Could not read public key"
    exit 1
fi

# Get PEM-encoded public key (API expects PEM, not hex)
PUBLIC_KEY_PEM=$(cat "${AMP_KEYS_DIR}/public.pem")

# Build registration request based on auth method
if [ -n "$USER_KEY" ]; then
    # User Key auth: the key names the tenant, but some providers also require it in the body
    REG_REQUEST=$(jq -n \
        --arg name "$NAME" \
        --arg tenant "$TENANT" \
        --arg publicKey "$PUBLIC_KEY_PEM" \
        '{
            name: $name,
            public_key: $publicKey,
            key_algorithm: "Ed25519"
        } + (if $tenant != "" then {tenant: $tenant} else {} end)')

    # Build auth header
    AUTH_HEADER="Authorization: Bearer ${USER_KEY}"
else
    # Legacy: tenant in request body
    REG_REQUEST=$(jq -n \
        --arg name "$NAME" \
        --arg tenant "$TENANT" \
        --arg publicKey "$PUBLIC_KEY_PEM" \
        '{
            name: $name,
            tenant: $tenant,
            public_key: $publicKey,
            key_algorithm: "Ed25519"
        }')

    AUTH_HEADER=""
fi

if [ "$KEY_DELIVERY" = "claim" ]; then
    REG_REQUEST=$(printf '%s' "$REG_REQUEST" | jq -c '. + {key_delivery: "claim"}')
fi

# Send registration request
echo "Sending registration request..."
# A name that is already registered there may need a proof of this agent's key
# (AMP spec 03; AI Maestro outside the agent's own session): amp_register_request in amp-helper.sh
RESPONSE=$(amp_register_request "${API_URL}/v1/register" "$REG_REQUEST" "$AUTH_HEADER")

HTTP_CODE=$(echo "$RESPONSE" | tail -n1)
BODY=$(echo "$RESPONSE" | sed '$d')

# Check response
if [ "$HTTP_CODE" = "200" ] || [ "$HTTP_CODE" = "201" ]; then
    # Parse response
    AGENT_ID=$(echo "$BODY" | jq -r '.agent_id // .agentId // empty')
    API_KEY=$(echo "$BODY" | jq -r '.api_key // .apiKey // empty')
    ADDRESS=$(echo "$BODY" | jq -r '.address // empty')
    SHORT_ADDRESS=$(echo "$BODY" | jq -r '.short_address // .shortAddress // empty')
    RESP_TENANT=$(echo "$BODY" | jq -r '.tenant // empty')

    # With --key-delivery claim the answer carries no key (AMP 15.5); it is claimed below
    CLAIM_KEY=false
    if [ -z "$API_KEY" ]; then
        if [ "$KEY_DELIVERY" = "claim" ] && [ "$(echo "$BODY" | jq -r '.key_delivery // empty')" = "claim" ]; then
            CLAIM_KEY=true
        else
            echo "Error: Provider did not return API key"
            echo "Response: $BODY"
            exit 1
        fi
    elif [ "$KEY_DELIVERY" = "claim" ]; then
        echo "  The provider does not support claim-key:v1 and sent the API key in its answer; storing it."
    fi

    # Use tenant from response if available (for user key auth)
    if [ -n "$RESP_TENANT" ]; then
        TENANT="$RESP_TENANT"
    fi

    # Build external address if not returned
    if [ -z "$ADDRESS" ]; then
        if [ -n "$TENANT" ]; then
            ADDRESS="${NAME}@${TENANT}.${PROVIDER_LOWER}"
        else
            ADDRESS="${NAME}@${PROVIDER_LOWER}"
        fi
    fi

    # Extract route_url from provider response (if available)
    ROUTE_URL=$(echo "$BODY" | jq -r '.provider.route_url // empty')

    # Save registration
    ensure_amp_dirs

    # Re-registering with claim leaves the provider's existing key valid (AMP 15.5): keep it until a claim replaces it
    if [ "$CLAIM_KEY" = true ] && [ -f "$REG_FILE" ] && [ "$(jq -r '.address // empty' "$REG_FILE" 2>/dev/null)" = "$ADDRESS" ]; then
        API_KEY=$(jq -r '.apiKey // empty' "$REG_FILE" 2>/dev/null) || API_KEY=""
    fi

    # Create the file 0600 first: it holds the provider API key.
    ( umask 077; : > "$REG_FILE" )
    AMP_REG_API_KEY="$API_KEY" jq -n \
        --arg provider "$PROVIDER_LOWER" \
        --arg apiUrl "$API_URL" \
        --arg routeUrl "$ROUTE_URL" \
        --arg agentName "$NAME" \
        --arg tenant "$TENANT" \
        --arg address "$ADDRESS" \
        --arg shortAddress "$SHORT_ADDRESS" \
        --arg providerAgentId "$AGENT_ID" \
        --arg fingerprint "$AMP_FINGERPRINT" \
        --arg registeredAt "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
        '{
            provider: $provider,
            apiUrl: $apiUrl,
            routeUrl: $routeUrl,
            agentName: $agentName,
            tenant: $tenant,
            address: $address,
            shortAddress: $shortAddress,
            apiKey: env.AMP_REG_API_KEY,
            providerAgentId: $providerAgentId,
            fingerprint: $fingerprint,
            registeredAt: $registeredAt
        }' > "$REG_FILE"

    # Secure the registration file (contains API key)
    chmod 600 "$REG_FILE"

    CLAIM_FAILED=false
    if [ "$CLAIM_KEY" = true ]; then
        echo "Claiming the API key with this agent's key..."
        if amp_claim_key "$REG_FILE"; then
            echo "  API key claimed and stored in ${REG_FILE}"
        else
            CLAIM_FAILED=true
        fi
    fi

    # Prove it actually landed before announcing success.
    #
    # Reported from the field: a first invocation printed "Updating identity
    # file..." and exited 0 having persisted NOTHING — registrations/ stayed
    # empty, and only a second run with --force worked. `set -e` does not catch
    # this, because the failure is a jq that writes an empty file rather than a
    # command that returns non-zero. An exit code that does not track whether
    # the work happened is worse than no exit code at all: it makes the caller
    # confident about something nobody checked.
    if [ ! -s "$REG_FILE" ] || ! jq -e '.apiKey' "$REG_FILE" >/dev/null 2>&1; then
        echo "Error: registration response was accepted but could not be persisted to" >&2
        echo "  ${REG_FILE}" >&2
        echo "Nothing has been saved. Re-run; if it recurs, check disk permissions on ${AMP_REGISTRATIONS_DIR}." >&2
        exit 1
    fi

    # ── Patch config.json so the agent's own identity reflects the registration ──
    #
    # Reported from the field: registration wrote registrations/<provider>.json
    # and IDENTITY.md but never touched config.json, so every tool that reads
    # .agent.address kept showing the PRE-registration identity — amp-statusline,
    # amp-identity and amp-inbox all reported @default.local for an agent that
    # had registered successfully. A correctly registered agent looked
    # unregistered everywhere a human would think to check.
    #
    # Patched surgically rather than through save_config, which rebuilds the
    # object and would drop agent.id, fingerprint and createdAt — the exact
    # class of damage that made the old load_config auto-fix destructive.
    #
    # Note for multi-provider agents: config.json carries ONE address.
    # registrations/ keeps the full per-provider detail, and that is the authoritative list.
    # An extra registration never replaces a primary address that another registration holds,
    # unless --primary asks for it
    _keep_primary=false
    if [ "$MAKE_PRIMARY" != true ] && [ -f "$AMP_CONFIG" ]; then
        _cur_addr=$(jq -r '.agent.address // empty' "$AMP_CONFIG" 2>/dev/null)
        if [ -n "$_cur_addr" ] && [ "$_cur_addr" != "$ADDRESS" ]; then
            for _rf in "${AMP_REGISTRATIONS_DIR}"/*.json; do
                [ -f "$_rf" ] || continue
                if [ "$(jq -r '.address // empty' "$_rf" 2>/dev/null)" = "$_cur_addr" ]; then
                    _keep_primary=true
                    break
                fi
            done
        fi
    fi
    if [ "$_keep_primary" = true ]; then
        echo "  Primary address unchanged: ${_cur_addr} (use --primary to switch to ${ADDRESS})"
    elif [ -f "$AMP_CONFIG" ]; then
        _cfg_tmp=$(mktemp)
        trap 'rm -f "$_cfg_tmp"' EXIT
        if jq \
            --arg tenant "$TENANT" \
            --arg address "$ADDRESS" \
            --arg domain "$PROVIDER_LOWER" \
            --arg maestro_url "$API_URL" \
            '.agent.tenant = $tenant
             | .agent.address = $address
             | .provider = ((.provider // {}) + {domain: $domain, maestro_url: $maestro_url})' \
            "$AMP_CONFIG" > "$_cfg_tmp" 2>/dev/null && [ -s "$_cfg_tmp" ]; then
            mv "$_cfg_tmp" "$AMP_CONFIG"
            echo "  Updated config.json: ${ADDRESS}"
        else
            rm -f "$_cfg_tmp"
            echo "  Warning: could not update config.json; tools may still show the old address" >&2
        fi
    fi

    # Update IDENTITY.md with new address
    echo "Updating identity file..."
    update_identity_file > /dev/null

    if [ "$CLAIM_FAILED" = true ]; then
        echo ""
        echo "The agent is registered, but this run could not claim its API key. Claim it with:"
        echo "  amp-claim-key --provider ${PROVIDER_LOWER}"
        exit 1
    fi

    echo ""
    echo "✅ Registration successful!"
    echo ""
    echo "  External Address: ${ADDRESS}"
    echo "  Provider Agent ID: ${AGENT_ID:-N/A}"
    echo ""
    echo "Your identity file has been updated with this new address."
    echo "Run 'cat ${AMP_DIR}/IDENTITY.md' to see all your addresses."
    echo ""
    echo "You can now send and receive messages via ${PROVIDER}:"
    echo "  amp-send alice@acme.${PROVIDER_LOWER} \"Hello\" \"Message\""

elif [ "$HTTP_CODE" = "401" ]; then
    ERROR_MSG=$(echo "$BODY" | jq -r '.message // .error // "Unauthorized"' 2>/dev/null)
    echo "Error: Authentication failed - ${ERROR_MSG}"
    echo ""
    if [ -n "$USER_KEY" ]; then
        echo "Your User Key may be invalid or expired."
        echo "Get a new User Key from the ${PROVIDER} dashboard."
    else
        echo "This provider may require a User Key for registration."
        echo "Try: amp-register --provider ${PROVIDER} --user-key uk_xxx"
    fi
    exit 1

elif [ "$HTTP_CODE" = "403" ]; then
    ERROR_MSG=$(echo "$BODY" | jq -r '.message // .error // "Forbidden"' 2>/dev/null)
    echo "Error: Access denied - ${ERROR_MSG}"
    echo ""
    echo "This may mean:"
    echo "  - Your subscription is inactive"
    echo "  - You've reached your agent limit"
    echo "  - Your account needs verification"
    echo ""
    echo "Check your account at ${PROVIDER}"
    exit 1

elif [ "$HTTP_CODE" = "409" ]; then
    echo "Error: Agent already registered with this provider"
    echo ""
    echo "If you want to re-register, contact the provider to reset your registration,"
    echo "or use a different agent name."
    exit 1

elif [ "$HTTP_CODE" = "400" ]; then
    ERROR_MSG=$(echo "$BODY" | jq -r '.error // .message // "Bad request"' 2>/dev/null)
    echo "Error: Registration failed - ${ERROR_MSG}"
    exit 1

else
    echo "Error: Registration failed (HTTP ${HTTP_CODE})"
    ERROR_MSG=$(echo "$BODY" | jq -r '.error // .message // empty' 2>/dev/null)
    if [ -n "$ERROR_MSG" ]; then
        echo "  ${ERROR_MSG}"
    fi

    # Check if provider is reachable
    if [ "$HTTP_CODE" = "000" ]; then
        echo ""
        echo "Could not connect to ${API_URL}"
        echo "Check your internet connection and try again."
    fi

    exit 1
fi

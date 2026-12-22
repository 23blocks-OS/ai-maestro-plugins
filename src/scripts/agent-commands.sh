#!/usr/bin/env bash
# AI Maestro Agent Commands
# CRUD commands: help, list, show, create, delete, update, rename, export, import
#
# Version: 1.0.0
# Requires: agent-helper.sh, agent-core.sh
#
# Usage: source "$(dirname "$0")/agent-commands.sh"

# Double-source guard
[[ -n "${_AGENT_COMMANDS_LOADED:-}" ]] && return 0
_AGENT_COMMANDS_LOADED=1

# ============================================================================
# HELP
# ============================================================================

cmd_help() {
    cat << 'EOF'
AI Maestro Agent CLI

Usage: aimaestro-agent.sh <command> [options]

Commands:
  list                          List all agents
  show <agent>                  Show agent details
  create <name>                 Create a new agent
  delete <agent>                Delete an agent
  update <agent>                Update agent properties
  credential switch <agent>...  Move agents (or a --crew <tag>) to another account
  module list|add|update|remove AI Maestro Modules on this host (module --help)
  restore [<agent>]             Bring back an agent deleted in the last 30 days
  rename <old> <new>            Rename an agent
  session <subcommand>          Manage agent sessions
  hibernate <agent>             Hibernate an agent
  wake <agent>                  Wake a hibernated agent
  skill <subcommand>            Manage agent skills
  plugin <subcommand>           Manage Claude Code plugins
  export <agent>                Export agent to file
  import <file>                 Import agent from file
  doctor                        Check this host's agents and install (--all: every host)
  help                          Show this help

Examples:
  # Create a new agent with a project folder
  aimaestro-agent.sh create my-agent -d ~/Code/my-project -t "My task"

  # List all online agents
  aimaestro-agent.sh list --status online

  # Hibernate and later wake an agent
  aimaestro-agent.sh hibernate my-agent
  aimaestro-agent.sh wake my-agent --attach

  # Install a plugin for an agent (local scope)
  aimaestro-agent.sh plugin install my-agent feature-dev --scope local

  # Export and import an agent
  aimaestro-agent.sh export my-agent -o backup.json
  aimaestro-agent.sh import backup.json --name restored-agent

Run 'aimaestro-agent.sh <command> --help' for command-specific help.
EOF
}

# ============================================================================
# DOCTOR (AI Maestro F069 step 3; the report is docs/SPEC-DOCTOR.md contract v2)
# ============================================================================

# Prints one host's report: a line per check, failures first, its items indented and its hint.
# Args: report-json. Returns 1 when a check fails.
_doctor_print() {
    local report="$1" status text pre post
    # Fields are split on \x1f (not tab: jq's @tsv escapes backslashes, and tab is whitespace to `read`, so an
    # empty field would shift the next). Text is printed with %s, so a backslash in a path stays as written.
    printf '%b%s%b\n' "$BOLD" "$(jq -r '"\(.hostname // "?") · v\(.version // "?") · \(.summary.passed // 0) passed, \(.summary.warnings // 0) warnings, \(.summary.failed // 0) failed"' <<<"$report")" "$NC"
    while IFS=$'\x1f' read -r status text; do
        post="$NC"
        case "$status" in
            pass) pre="  ${GREEN}✓${NC} " ;;
            warn) pre="  ${YELLOW}!${NC} " ;;
            fail) pre="  ${RED}✗${NC} " ;;
            item-pass) pre="      " ;;
            item-warn) pre="      ${YELLOW}" ;;
            item-fail) pre="      ${RED}" ;;
            hint) pre="      ${BLUE}→ " ;;
            *) continue ;;
        esac
        printf '%b%s%b\n' "$pre" "$text" "$post"
    done < <(jq -r '
        def rank: if . == "fail" then 0 elif . == "warn" then 1 else 2 end;
        def line($s; $t): $s + "\u001f" + ($t | tostring | gsub("[\n\r\t\u001f]"; " "));
        (.checks // []) | sort_by(.status | rank) | .[] |
          line(.status; "\(.name): \(.message)"),
          ((.items // [])[] | line("item-" + .status; (.agentName as $n | if $n and (.message | contains($n) | not) then "\($n): \(.message)" else .message end))),
          (if .status != "pass" and .hint then line("hint"; .hint) else empty end)
    ' <<<"$report")
    [[ "$(jq -r '[.checks[]? | select(.status == "fail")] | length' <<<"$report")" == "0" ]]
}

# Args: base-url. Prints the report JSON, or returns 1 when the host does not answer with one.
_doctor_fetch() {
    local body
    # A run can take ~20 s (agent-programs waits up to 8 s for a hung program)
    body=$(curl -s --max-time 60 "$1/api/diagnostics") || return 1
    jq -e '.checks | type == "array"' >/dev/null 2>&1 <<<"$body" || return 1
    printf '%s' "$body"
}

cmd_doctor() {
    local all=false json=false api_base
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --all) all=true; shift ;;
            --json) json=true; shift ;;
            -h|--help)
                cat << 'HELP'
Usage: aimaestro-agent.sh doctor [--all] [--json]

Checks this host's agents, install and peers, the same report as Settings → Doctor.

Options:
  --all    Every enabled host in Settings → Hosts, each asked for its own report
  --json   The raw report (with --all, an array of {host, url, report})

Exit code: 0 when no check fails, 1 when one fails or a host does not answer.
Fixes are offered in Settings → Doctor, not here.
HELP
                return 0 ;;
            *) print_error "Unknown option: $1"; return 1 ;;
        esac
    done
    _validate_api_base api_base || return 1

    local hosts
    if [[ "$all" == true ]]; then
        hosts=$(curl -s --max-time 10 "$api_base/api/hosts" | jq -r '.hosts[]? | select(.enabled != false and (.url // "") != "")
            | [([.name, .id, .url] | map(select(. != null and . != "")) | first), (.url | sub("/+$"; ""))] | join("\u001f")') || hosts=""
        [[ -z "$hosts" ]] && { print_error "Could not read the hosts list"; return 1; }
    else
        hosts=$(printf '%s\x1f%s' "this host" "$api_base")
    fi

    local failed=0 name url report out="[]"
    while IFS=$'\x1f' read -r name url; do
        [[ -z "$url" ]] && continue
        if ! report=$(_doctor_fetch "$url"); then
            failed=1
            if [[ "$json" == true ]]; then
                out=$(jq --arg h "$name" --arg u "$url" '. + [{host: $h, url: $u, error: "no report"}]' <<<"$out")
            else
                printf '%b%s%b (%s)\n%b\n\n' "$BOLD" "$name" "$NC" "$url" "  ${RED}✗ did not answer with a report${NC}"
            fi
            continue
        fi
        if [[ "$json" == true ]]; then
            out=$(jq --arg h "$name" --arg u "$url" --argjson r "$report" '. + [{host: $h, url: $u, report: $r}]' <<<"$out")
        else
            _doctor_print "$report" || failed=1
            echo ""
        fi
    done <<<"$hosts"

    if [[ "$json" == true ]]; then
        if [[ "$all" == true ]]; then echo "$out"; else jq '.[0].report // .[0]' <<<"$out"; fi
    fi
    return $failed
}

# ============================================================================
# LIST
# ============================================================================

cmd_list() {
    local status_filter=""
    local format="table"

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --status)
                [[ $# -lt 2 ]] && { print_error "--status requires a value"; return 1; }
                status_filter="$2"; shift 2 ;;
            --format)
                [[ $# -lt 2 ]] && { print_error "--format requires a value"; return 1; }
                format="$2"; shift 2 ;;
            -q|--quiet) format="names"; shift ;;
            --json) format="json"; shift ;;
            -h|--help)
                cat << 'HELP'
Usage: aimaestro-agent.sh list [options]

Options:
  --status <status>   Filter by status (online, offline, hibernated, all)
  --format <format>   Output format (table, json, names)
  -q, --quiet         Output names only (same as --format names)
  --json              Output as JSON (same as --format json)

Examples:
  # List all agents in table format
  aimaestro-agent.sh list

  # List all agents including hibernated
  aimaestro-agent.sh list --status all

  # List only online agents
  aimaestro-agent.sh list --status online

  # List only hibernated agents
  aimaestro-agent.sh list --status hibernated

  # Output as JSON (for scripting)
  aimaestro-agent.sh list --json

  # Output just names (for piping)
  aimaestro-agent.sh list -q
HELP
                return 0 ;;
            *) print_error "Unknown option: $1"; return 1 ;;
        esac
    done

    local response
    response=$(list_agents)

    if [[ -z "$response" ]]; then
        print_error "Failed to fetch agents"
        return 1
    fi

    # Filter by status if specified (unless "all" which shows everything)
    local agents="$response"
    if [[ -n "$status_filter" && "$status_filter" != "all" ]]; then
        # MEDIUM-7: Use jq -e for parse validation to catch errors
        if ! agents=$(echo "$response" | jq -e --arg status "$status_filter" \
            '.agents | map(select(.status == $status)) | {agents: .}' 2>/dev/null); then
            print_error "Failed to filter agents by status"
            return 1
        fi
    fi

    case "$format" in
        json)
            echo "$agents" | jq '.agents'
            ;;
        names)
            echo "$agents" | jq -r '.agents[].name'
            ;;
        table)
            print_header "AGENTS"
            echo "────────────────────────────────────────────────────────────────────────────────────────────────────"
            printf "%-25s %-12s %-8s %-40s\n" "NAME" "STATUS" "SESSIONS" "WORKING DIRECTORY"
            echo "────────────────────────────────────────────────────────────────────────────────────────────────────"

            # LOW-006: Disable globbing in loop to prevent expansion
            # MEDIUM-2: Use boolean flag instead of eval for safer shell option restore
            local noglob_was_off=false
            if [[ ! -o noglob ]]; then
                noglob_was_off=true
                set -f
            fi
            local agent_count=0
            echo "$agents" | jq -r '.agents[] | "\(.name)|\(.status // "unknown")|\(.sessions | length)|\(.workingDirectory // "-")"' | \
            while IFS='|' read -r name status sessions working_dir; do
                ((agent_count++)) || true
                # Truncate name and working_dir if too long
                [[ ${#name} -gt 25 ]] && name="${name:0:22}..."
                [[ ${#working_dir} -gt 40 ]] && working_dir="${working_dir:0:37}..."

                # Color status
                local status_display="$status"
                if [[ "$status" == "online" || "$status" == "active" ]]; then
                    status_display="${GREEN}${status}${NC}"
                elif [[ "$status" == "hibernated" ]]; then
                    status_display="${CYAN}hibernated${NC}"
                elif [[ "$status" == "offline" ]]; then
                    status_display="${YELLOW}offline${NC}"
                fi

                # MEDIUM-005: Use %s for variable content to avoid format string issues
                printf "%-25s %b%-12s %-8s %s${NC}\n" "$name" "$status_display" "" "$sessions" "$working_dir"
            done
            # MEDIUM-2: Restore noglob using boolean flag instead of eval
            [[ "$noglob_was_off" == true ]] && set +f || true
            echo "────────────────────────────────────────────────────────────────────────────────────────────────────"
            local total
            total=$(echo "$agents" | jq -r '.agents | length' 2>/dev/null)
            echo "Total: ${total:-0} agent(s)"
            ;;
    esac
}

# ============================================================================
# SHOW
# ============================================================================

cmd_show() {
    local agent=""
    local format="pretty"

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --format)
                [[ $# -lt 2 ]] && { print_error "--format requires a value"; return 1; }
                format="$2"; shift 2 ;;
            --json) format="json"; shift ;;
            -h|--help)
                echo "Usage: aimaestro-agent.sh show <agent> [--format pretty|json]"
                return 0 ;;
            -*) print_error "Unknown option: $1"; return 1 ;;
            *) agent="$1"; shift ;;
        esac
    done

    [[ -z "$agent" ]] && { print_error "Agent name or ID required"; return 1; }

    # Use the unified resolve_agent (defined in agent-helper.sh).
    resolve_agent "$agent" || return 1
    local agent_id="$RESOLVED_AGENT_ID"

    # Fetch full agent data by resolved ID
    local api_base
    api_base=$(get_api_base)
    local response
    response=$(curl -s --max-time 30 "${api_base}/api/agents/${agent_id}" 2>/dev/null)

    if [[ -z "$response" ]]; then
        print_error "Failed to fetch agent data"
        return 1
    fi

    # Validate JSON response before processing
    if ! echo "$response" | jq -e '.agent' >/dev/null 2>&1; then
        local error_msg
        error_msg=$(echo "$response" | jq -r 'if .error then (.message // .error) else empty end' 2>/dev/null)
        if [[ -n "$error_msg" ]]; then
            print_error "API error: $error_msg"
        else
            print_error "Invalid response from API (not valid JSON or missing agent data)"
        fi
        return 1
    fi

    case "$format" in
        json)
            echo "$response" | jq '.agent'
            ;;
        pretty)
            local agent_json
            agent_json=$(echo "$response" | jq '.agent')

            local name status program model created dir task
            name=$(echo "$agent_json" | jq -r '.name')
            status=$(echo "$agent_json" | jq -r '.status // "unknown"')
            program=$(echo "$agent_json" | jq -r '.program // "claude-code"')
            model=$(echo "$agent_json" | jq -r '.model // "default"')
            created=$(echo "$agent_json" | jq -r '.createdAt // "unknown"')
            dir=$(echo "$agent_json" | jq -r '.workingDirectory // "not set"')
            task=$(echo "$agent_json" | jq -r '.taskDescription // "not set"')

            echo ""
            print_header "Agent: $name"
            echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
            echo ""
            echo "  ID:          $(echo "$agent_json" | jq -r '.id')"
            echo "  Status:      $status"
            echo "  Program:     $program"
            echo "  Model:       $model"
            echo "  Created:     $created"
            echo ""
            echo "  Working Directory:"
            echo "    $dir"
            echo ""

            # Sessions
            local sessions
            sessions=$(echo "$agent_json" | jq -r '.sessions // []')
            local session_count
            session_count=$(echo "$sessions" | jq 'length')

            echo "  Sessions ($session_count):"
            if [[ "$session_count" -gt 0 ]]; then
                echo "$sessions" | jq -r '.[] | "    [\(.index // 0)] \(.tmuxSessionName // "unnamed") (\(.status // "unknown"))"'
            else
                echo "    (none)"
            fi
            echo ""

            echo "  Task:"
            echo "    $task"
            echo ""

            # Skills
            local skills
            skills=$(echo "$agent_json" | jq -r '.skills // []')
            local skill_count
            skill_count=$(echo "$skills" | jq 'length')

            if [[ "$skill_count" -gt 0 ]]; then
                echo "  Skills ($skill_count):"
                echo "$skills" | jq -r '.[] | "    - \(.id // .name // "unknown")"'
                echo ""
            fi

            # Tags
            local tags
            tags=$(echo "$agent_json" | jq -r '.tags // []')
            local tag_count
            tag_count=$(echo "$tags" | jq 'length')

            if [[ "$tag_count" -gt 0 ]]; then
                echo "  Tags: $(echo "$tags" | jq -r 'join(", ")')"
                echo ""
            fi
            ;;
    esac
}

# ============================================================================
# CREATE
# ============================================================================

# Program names the server resolves (lib/program-names.ts in ai-maestro), plus
# "none" and "terminal" (open a shell, launch nothing). Keep in step with the
# server: a name missing here is rejected before the request is sent.
AIMAESTRO_ALLOWED_PROGRAMS="claude-code claude codex aider cursor gemini opencode openclaw grok pi pi-agent pi-coding-agent copilot copilot-cli github-copilot github-copilot-cli none terminal"

# Succeeds when $1 (case-insensitive) is an allowed program name.
is_allowed_program() {
    local program_lower
    # Portable lowercase — see agent-helper.sh. On macOS's bash 3.2 the bash-4
    # ${var,,} form errored, program_lower stayed empty, the whitelist test
    # failed, and `aimaestro-agent.sh create` aborted with "Invalid program:
    # claude" for a perfectly valid program. This is the line that broke agent
    # creation on the MacBook.
    program_lower=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')
    [[ " $AIMAESTRO_ALLOWED_PROGRAMS " =~ [[:space:]]"${program_lower}"[[:space:]] ]]
}

cmd_create() {
    local name="" dir="" program="claude-code" model="" task="" tags="" trust_level="" permissions="full"
    local no_session=false no_folder=false force_folder=false agent_type="" cerebellum=""
    local cred_kind="" cred_secret="" cred_base="" cred_model="" cred_dir="" cred_account="" cred_fallback=""
    local -a program_args=()  # Arguments to pass to the program (after --)

    while [[ $# -gt 0 ]]; do
        case "$1" in
            -d|--dir)
                [[ $# -lt 2 ]] && { print_error "-d/--dir requires a value"; return 1; }
                dir="$2"; shift 2 ;;
            -p|--program)
                [[ $# -lt 2 ]] && { print_error "-p/--program requires a value"; return 1; }
                program="$2"; shift 2 ;;
            -m|--model)
                [[ $# -lt 2 ]] && { print_error "-m/--model requires a value"; return 1; }
                model="$2"; shift 2 ;;
            -t|--task)
                [[ $# -lt 2 ]] && { print_error "-t/--task requires a value"; return 1; }
                task="$2"; shift 2 ;;
            --tags)
                [[ $# -lt 2 ]] && { print_error "--tags requires a value"; return 1; }
                tags="$2"; shift 2 ;;
            -T|--trust-level)
                [[ $# -lt 2 ]] && { print_error "-T/--trust-level requires a value"; return 1; }
                trust_level="$2"; shift 2 ;;
            --permissions)
                [[ $# -lt 2 ]] && { print_error "--permissions requires a value"; return 1; }
                permissions="$2"; shift 2 ;;
            --type)
                [[ $# -lt 2 ]] && { print_error "--type requires a value"; return 1; }
                agent_type="$2"; shift 2 ;;
            --cerebellum)
                [[ $# -lt 2 ]] && { print_error "--cerebellum requires a value"; return 1; }
                cerebellum="$2"; shift 2 ;;
            --no-session) no_session=true; shift ;;
            --no-folder) no_folder=true; shift ;;
            --force-folder) force_folder=true; shift ;;
            --credential|--secret|--base-url|--cred-model|--cred-dir|--account|--fallback)
                [[ $# -lt 2 ]] && { print_error "$1 requires a value"; return 1; }
                case "$1" in
                    --credential) cred_kind="$2" ;; --secret) cred_secret="$2" ;; --base-url) cred_base="$2" ;;
                    --cred-model) cred_model="$2" ;; --cred-dir) cred_dir="$2" ;; --account) cred_account="$2" ;; --fallback) cred_fallback="$2" ;;
                esac
                shift 2 ;;
            --)
                # Everything after -- is passed to the program
                shift
                program_args=("$@")
                break ;;
            -h|--help)
                cat << 'HELP'
Usage: aimaestro-agent.sh create <name> --dir <path> [options] [-- <program-args>...]

Options:
  -d, --dir <path>       Working directory (REQUIRED - must be full path)
  -p, --program <prog>   Program to run (default: claude-code). One of: claude-code, claude,
                         codex, aider, cursor, gemini, opencode, openclaw, grok, pi
                         (pi-agent, pi-coding-agent), copilot (copilot-cli, github-copilot,
                         github-copilot-cli), none, terminal. none/terminal open a shell only.
  -m, --model <model>    AI model (e.g., claude-sonnet-4)
  -t, --task <desc>      Task description
  --tags <t1,t2>         Comma-separated tags
  -T, --trust-level <l>  Trust level (supervised|planOnly|trustEdits|smartAuto|fullAutonomy)
  --permissions <p>      Tool permissions written to .claude/settings.local.json
                         (default: full). full = Bash, file tools, web and subagents
                         pre-approved. messaging = read-only plus the amp-*.sh scripts;
                         no shell, no file writes, no web, no subagents.
  --type <type>          Agent type: simple (default), lola or jarvis
  --cerebellum <when>    Jarvis only: when-used (default) or always
  --no-session           Don't create tmux session
  --no-folder            Don't create project folder
  --force-folder         Use existing directory (by default, errors if exists)

Model access (which account the agent uses, from its first start):
  --credential <kind>    host-login | oauth-token | api-key | gateway | config-dir
  --secret <NAME>        the vault entry's NAME (aim-secret set NAME), never the value
  --base-url <url>       gateway address (https)       --cred-model <id>   gateway model (optional)
  --cred-dir <path>      config-dir: a Claude config folder logged in to another account
  --account <text>       whose account or plan it is, shown to people
  --fallback <A,B>       vault NAMES this agent may move to when its account hits a usage limit
  Without --credential the agent uses this computer's own login.

Program Arguments:
  Use -- to pass arguments to the program when it starts.

Examples:
  # Create agent with new project folder
  aimaestro-agent.sh create my-agent --dir ~/Code/my-project

  # Create agent with specific model and task
  aimaestro-agent.sh create backend-dev --dir ~/Code/backend \
    -m claude-sonnet-4 -t "Develop backend API"

  # Create agent using existing folder
  aimaestro-agent.sh create existing-project --dir ~/Code/old-project --force-folder

  # Create an agent that can only read and use the AMP scripts (no shell, no writes)
  aimaestro-agent.sh create gateway-bot --dir ~/Code/gateway-bot --permissions messaging

  # Create an agent that runs on a subscription token kept in the vault
  aimaestro-agent.sh create ops-1 --dir ~/Code/ops --credential oauth-token --secret ACME_MAX_TOKEN --account "Acme Max plan"

  # Create agent with tags
  aimaestro-agent.sh create utils-agent --dir ~/Code/utils --tags "utils,tools"

  # Create agent without tmux session (just register)
  aimaestro-agent.sh create headless-agent --dir ~/Code/headless --no-session

  # Create agent with program arguments (passed to claude)
  aimaestro-agent.sh create my-agent --dir ~/Code/project -- --continue --chrome
HELP
                return 0 ;;
            -*) print_error "Unknown option: $1"; return 1 ;;
            *) name="$1"; shift ;;
        esac
    done

    # Validate name
    validate_agent_name "$name" || return 1

    # Check for name collision (including hibernated agents)
    if check_agent_exists "$name"; then
        print_error "Agent with name '$name' already exists"
        print_error "Use a different name or delete the existing agent first"
        print_error "To see all agents (including hibernated): aimaestro-agent.sh list --status all"
        return 1
    fi

    # Validate program - must be in whitelist
    if ! is_allowed_program "$program"; then
        print_error "Invalid program: $program"
        print_error "Allowed programs: $AIMAESTRO_ALLOWED_PROGRAMS"
        return 1
    fi

    # Validate permissions profile
    if [[ ! " $AIMAESTRO_PERMISSION_PROFILES " =~ [[:space:]]"${permissions}"[[:space:]] ]]; then
        print_error "Invalid permissions profile: $permissions"
        print_error "Valid profiles: $AIMAESTRO_PERMISSION_PROFILES"
        return 1
    fi

    # Validate model format if provided
    if [[ -n "$model" ]]; then
        # Expected: an alias (sonnet, opus, haiku, fable, ...) or claude-{family}-{version}
        if [[ ! "$model" =~ ^(claude-)?([a-z]+)(-[0-9]+(-[0-9]+)?(-[0-9]{8})?)?$ ]]; then
            print_error "Invalid model format: $model"
            print_error "Expected format: a model alias (sonnet, opus, haiku, fable, ...) or claude-{family}-{version}"
            print_error "Examples: sonnet, claude-sonnet-4-5, claude-opus-4-5-20250929"
            return 1
        fi
    fi

    # Directory is REQUIRED - must be specified explicitly
    if [[ -z "$dir" ]]; then
        print_error "Working directory is required (--dir <path>)"
        print_error "You must specify the full path for the agent's project folder"
        print_error "Example: aimaestro-agent.sh create my-agent --dir /path/to/project"
        return 1
    fi

    # B048: on another host, that host makes the folder and its starter files, with its own home for "~".
    # The shell already turned ~ into this computer's home, so it goes back to ~; nothing is made here.
    local remote_target=false remote_folder=false
    if [[ -n "${AIMAESTRO_API_BASE:-}" ]]; then
        local target_id
        target_id=$(curl -s --max-time 5 "${AIMAESTRO_API_BASE%/}/api/hosts/identity" 2>/dev/null | jq -r '.host.id // empty' 2>/dev/null)
        _init_self_host 2>/dev/null || true
        [[ -n "$target_id" && "$target_id" != "${_SELF_HOST_ID:-}" ]] && remote_target=true
    fi
    if [[ "$remote_target" == true ]]; then
        [[ "$dir" == "$HOME" || "$dir" == "$HOME/"* ]] && dir="~${dir#"$HOME"}"
        [[ "$no_folder" == false && "$force_folder" == false ]] && remote_folder=true
        print_info "Creating the agent on ${AIMAESTRO_API_BASE%/}: its folder $dir is made there"
    else
        # MEDIUM-6: Validate directory path is safe using realpath for proper canonicalization
        # This handles symlinks and .. correctly
        local resolved_dir
        if command -v realpath >/dev/null 2>&1; then
            # Use realpath -m to handle non-existent paths
            resolved_dir=$(realpath -m "$dir" 2>/dev/null) || resolved_dir="$dir"
        else
            # Fallback for systems without realpath
            resolved_dir=$(cd -P -- "$(dirname "$dir")" 2>/dev/null && pwd)/$(basename -- "$dir") 2>/dev/null || resolved_dir="$dir"
        fi
        # Note: /tmp on macOS is a symlink to /private/tmp, so check both
        # Also resolve HOME in case it contains symlinks
        local resolved_home
        resolved_home=$(realpath -m "$HOME" 2>/dev/null) || resolved_home="$HOME"
        if [[ "$resolved_dir" != "$resolved_home"* && "$resolved_dir" != "/opt"* && "$resolved_dir" != "/tmp"* && "$resolved_dir" != "/private/tmp"* ]]; then
            print_error "Directory must be under home directory, /opt, or /tmp"
            return 1
        fi
        dir="$resolved_dir"

        # Check if directory already exists (unless --force-folder is specified)
        if [[ -d "$dir" && "$force_folder" == false ]]; then
            print_error "Directory already exists: $dir"
            print_error "Use --force-folder to use an existing directory"
            return 1
        fi

        # Create project folder
        if [[ "$no_folder" == false ]]; then
            print_info "Creating project folder: $dir"
            # MEDIUM-002: Check mkdir result
            if ! mkdir -p "$dir"; then
                print_error "Failed to create directory: $dir"
                return 1
            fi
            create_project_template "$dir" "$name" "$permissions"
        fi
    fi

    # Build JSON payload
    local create_session="true"
    [[ "$no_session" == true ]] && create_session="false"

    local payload
    payload=$(jq -n \
        --arg name "$name" \
        --arg program "$program" \
        --arg dir "$dir" \
        --argjson createSession "$create_session" \
        '{
            name: $name,
            program: $program,
            workingDirectory: $dir,
            createSession: $createSession
        }')
    [[ "$remote_folder" == true ]] && payload=$(echo "$payload" | jq --arg p "$permissions" '. + {createFolder: true, permissions: $p}')

    # Add optional fields
    [[ -n "$model" ]] && payload=$(echo "$payload" | jq --arg m "$model" '. + {model: $m}')
    [[ -n "$task" ]] && payload=$(echo "$payload" | jq --arg t "$task" '. + {taskDescription: $t}')
    [[ -n "$tags" ]] && payload=$(echo "$payload" | jq --arg t "$tags" '. + {tags: ($t | split(","))}')
    # The agent's type; the server checks the names (lib/agent-brain.mjs in AI Maestro)
    [[ -n "$agent_type$cerebellum" ]] && payload=$(echo "$payload" | jq --arg ty "$agent_type" --arg cb "$cerebellum" \
        '. + (if $ty == "" then {} else {type: $ty} end) + (if $cb == "" then {} else {brain: {cerebellum: $cb}} end)')
    # Trust level
    if [[ -n "$trust_level" ]]; then
        local allowed_levels="supervised planOnly trustEdits smartAuto fullAutonomy"
        if [[ ! " $allowed_levels " =~ [[:space:]]"${trust_level}"[[:space:]] ]]; then
            print_error "Invalid trust level: $trust_level"
            print_error "Allowed: $allowed_levels"
            return 1
        fi
        payload=$(echo "$payload" | jq --arg tl "$trust_level" '. + {permissionMode: $tl}')
    fi
    # Model access; the server checks it and refuses a value where a vault name belongs
    [[ -n "$cred_kind" ]] && payload=$(echo "$payload" | jq --arg k "$cred_kind" --arg s "$cred_secret" --arg b "$cred_base" \
        --arg m "$cred_model" --arg d "$cred_dir" --arg a "$cred_account" --arg f "${cred_fallback:-}" \
        '. + {credential: (({kind: $k, secret: $s, baseUrl: $b, model: $m, dir: $d, account: $a} | with_entries(select(.value != ""))) + (if $f == "" then {} else {fallback: ($f | split(","))} end))}')
    if [[ -z "$cred_kind" ]] && [[ -n "$cred_secret$cred_base$cred_model$cred_dir$cred_account${cred_fallback:-}" ]]; then
        print_error "--secret, --base-url, --cred-model, --cred-dir, --account and --fallback need --credential <kind>"; return 1
    fi
    # Program arguments (passed after --) - sent as string
    if [[ ${#program_args[@]} -gt 0 ]]; then
        local args_str="${program_args[*]}"
        payload=$(echo "$payload" | jq --arg a "$args_str" '. + {programArgs: $a}')
    fi

    # Call API
    local api_base
    api_base=$(get_api_base)

    print_info "Creating agent..."
    local response
    # MEDIUM-010: Add timeout to curl
    response=$(curl -s --max-time 30 -X POST "${api_base}/api/agents" \
        -H "Content-Type: application/json" \
        -d @- <<<"$payload")

    # Check for error
    local error
    error=$(echo "$response" | jq -r 'if .error then (.message // .error) else empty end')
    if [[ -n "$error" ]]; then
        print_error "$error"
        return 1
    fi

    # Display result
    local agent_id
    agent_id=$(echo "$response" | jq -r '.agent.id // empty')

    if [[ -n "$agent_id" ]]; then
        print_success "Agent created: $name"
        echo "   ID: $agent_id"
        echo "   Directory: $(echo "$response" | jq -r --arg d "$dir" '.agent.workingDirectory // $d')"
        [[ "$force_folder" == true ]] && echo "   Note: Used existing directory (--force-folder)"
        if [[ "$no_session" == false ]]; then
            # The create call only records the session; waking starts it (program, model access, trust level)
            local wake_response wake_error
            wake_response=$(curl -s --max-time 30 -X POST "${api_base}/api/agents/${agent_id}/wake" \
                -H "Content-Type: application/json" -d '{}')
            wake_error=$(echo "$wake_response" | jq -r 'if .error then (.message // .error) else empty end' 2>/dev/null)
            if [[ -n "$wake_error" || -z "$wake_response" ]]; then
                print_warning "   Session not started: ${wake_error:-no answer from AI Maestro}. Run: aimaestro-agent.sh wake $name"
            else
                echo "   Session: $name (tmux)"
                echo "$wake_response" | jq -r '.credentialWarnings[]? | "   Warning: " + .' >&2
            fi
        fi
        [[ ${#program_args[@]} -gt 0 ]] && echo "   Program args: ${program_args[*]}"
        if [[ -n "$cred_kind" ]]; then
            # An existing folder (--force-folder) can carry settings that defeat the choice: say so now
            local cred_info
            cred_info=$(curl -s --max-time 15 "${api_base}/api/agents/${agent_id}/credential")
            echo "   Model access: $(echo "$cred_info" | jq -r '.description // "?"')"
            echo "$cred_info" | jq -r '.warnings[]? | "   Warning: " + .' >&2
        fi
    else
        print_error "Failed to create agent"
        echo "$response" | jq . >&2
        return 1
    fi
}

# ============================================================================
# DELETE
# ============================================================================

cmd_delete() {
    local agent=""
    local confirm_delete=false
    local hard=false

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --confirm) confirm_delete=true; shift ;;
            --hard) hard=true; shift ;;
            # Old flags, still accepted so scripts don't break: the folder and data are always kept
            --keep-folder|--keep-data) shift ;;
            -h|--help)
                cat << 'HELP'
Usage: aimaestro-agent.sh delete <agent> --confirm [--hard]

Stops the agent's tmux sessions and takes it off the agent list. Its project
folder and its data (~/.aimaestro/agents/<id>/) stay on disk. Its messages are
kept for 30 days: 'restore' brings the agent back with them.

With --hard, AI Maestro first backs the agent up, then removes it from the
agent list and deletes its data folder; 'restore' cannot bring it back. The
project folder still stays.

Options:
  --confirm         Required for deletion (safety flag)
  --hard            Delete for good, after a backup

Examples:
  aimaestro-agent.sh delete my-agent --confirm
  aimaestro-agent.sh delete abc123-uuid --confirm
  aimaestro-agent.sh delete old-agent --confirm --hard
HELP
                return 0 ;;
            -*) print_error "Unknown option: $1"; return 1 ;;
            *) agent="$1"; shift ;;
        esac
    done

    [[ -z "$agent" ]] && { print_error "Agent name or ID required"; return 1; }

    # Resolve agent
    resolve_agent "$agent" || return 1

    local agent_name="$RESOLVED_ALIAS"
    local agent_id="$RESOLVED_AGENT_ID"

    # Require --confirm for non-interactive mode
    if [[ "$confirm_delete" == false ]]; then
        print_error "Deleting agent '$agent_name' requires --confirm flag"
        print_error "This will:"
        print_error "   - Stop its tmux sessions"
        if [[ "$hard" == true ]]; then
            print_error "   - Back it up, then remove it from the agent list and delete ~/.aimaestro/agents/$agent_id/"
            print_error "   - Keep its project folder"
        else
            print_error "   - Keep its project folder and data (~/.aimaestro/agents/$agent_id/)"
            print_error "   - Keep its messages for 30 days (aimaestro-agent.sh restore)"
        fi
        print_error ""
        print_error "Run with --confirm to proceed"
        return 1
    fi

    # Call API
    local api_base
    api_base=$(get_api_base)

    print_info "Deleting agent '$agent_name'..."
    local response
    # MEDIUM-010: Add timeout to curl
    local query=""
    [[ "$hard" == true ]] && query="?hard=true"
    response=$(curl -s --max-time 30 -X DELETE "${api_base}/api/agents/${agent_id}${query}")

    local error
    error=$(echo "$response" | jq -r 'if .error then (.message // .error) else empty end')
    if [[ -n "$error" ]]; then
        print_error "$error"
        return 1
    fi

    if [[ "$hard" == true ]]; then print_success "Agent deleted for good (backup kept): $agent_name"
    else print_success "Agent deleted: $agent_name (to bring it back within 30 days: aimaestro-agent.sh restore $agent_id)"; fi
}

# ============================================================================
# RESTORE
# ============================================================================

cmd_restore() {
    case "${1:-}" in -h|--help)
        cat << 'HELP'
Usage: aimaestro-agent.sh restore [<agent>]

Brings back an agent deleted in the last 30 days: same id, name, key and
messages, asleep. Without an agent, lists the ones that can be restored on this
host. An agent deleted with --hard is not in the list.

Examples:
  aimaestro-agent.sh restore
  aimaestro-agent.sh restore my-agent
HELP
        return 0 ;;
    -*) print_error "Unknown option: $1"; return 1 ;; esac

    local api_base deleted matches response error
    api_base=$(get_api_base)
    deleted=$(curl -s --max-time 30 "${api_base}/api/agents/deleted")
    jq -e '.agents | type == "array"' <<<"$deleted" >/dev/null 2>&1 || { print_error "This AI Maestro did not list its deleted agents (needs v0.107.149 or later)"; return 1; }

    if [[ -z "${1:-}" ]]; then
        jq -r 'if .agents == [] then "No deleted agents to restore" else .agents[] | "\(.name)  \(.id)  deleted \(.deletedAt[0:10]), until \(.restorableUntil[0:10])\(if .mail then "" else ", without messages" end)" end' <<<"$deleted"
        return 0
    fi

    matches=$(jq -c --arg a "$1" '[.agents[] | select(.id == $a or (.name | ascii_downcase) == ($a | ascii_downcase))]' <<<"$deleted")
    case $(jq length <<<"$matches") in
        0) print_error "No deleted agent '$1' can be restored on this host. The list: aimaestro-agent.sh restore"; return 1 ;;
        1) ;;
        *) print_error "More than one deleted agent is called '$1'. Use the id:"; jq -r '.[] | "  \(.id)  deleted \(.deletedAt)"' <<<"$matches" >&2; return 1 ;;
    esac

    response=$(curl -s --max-time 30 -X POST "${api_base}/api/agents/$(jq -r '.[0].id' <<<"$matches")/restore")
    if ! jq -e '.agent.id' <<<"$response" >/dev/null 2>&1; then
        error=$(jq -r '.message // .error // empty' <<<"$response" 2>/dev/null)
        print_error "${error:-AI Maestro did not answer}"
        return 1
    fi
    print_success "Agent restored: $(jq -r '.agent.name + (if .mail then " with its messages" else " (it had no kept messages)" end)' <<<"$response"). Wake it with: aimaestro-agent.sh wake $(jq -r .agent.name <<<"$response")"
}

# ============================================================================
# UPDATE
# ============================================================================

cmd_update() {
    local agent="" task="" tags="" add_tag="" remove_tag="" model="" args="" agent_type="" cerebellum=""
    local wake_on_message="" idle_hours=""
    local cred_kind="" cred_secret="" cred_base="" cred_model="" cred_dir="" cred_account="" cred_fallback=""
    local nl=$'\n'

    while [[ $# -gt 0 ]]; do
        case "$1" in
            -t|--task)
                [[ $# -lt 2 ]] && { print_error "-t/--task requires a value"; return 1; }
                task="$2"; shift 2 ;;
            -m|--model)
                [[ $# -lt 2 ]] && { print_error "-m/--model requires a value"; return 1; }
                model="$2"; shift 2 ;;
            --tags)
                [[ $# -lt 2 ]] && { print_error "--tags requires a value"; return 1; }
                tags="$2"; shift 2 ;;
            --add-tag)
                [[ $# -lt 2 ]] && { print_error "--add-tag requires a value"; return 1; }
                add_tag="${add_tag}${add_tag:+$nl}$2"; shift 2 ;;   # repeatable: one tag per line
            --remove-tag)
                [[ $# -lt 2 ]] && { print_error "--remove-tag requires a value"; return 1; }
                remove_tag="${remove_tag}${remove_tag:+$nl}$2"; shift 2 ;;
            --args)
                [[ $# -lt 2 ]] && { print_error "--args requires a value"; return 1; }
                args="$2"; shift 2 ;;
            --type)
                [[ $# -lt 2 ]] && { print_error "--type requires a value"; return 1; }
                agent_type="$2"; shift 2 ;;
            --cerebellum)
                [[ $# -lt 2 ]] && { print_error "--cerebellum requires a value"; return 1; }
                cerebellum="$2"; shift 2 ;;
            --wake-on-message)
                [[ $# -lt 2 ]] && { print_error "--wake-on-message requires on or off"; return 1; }
                case "$2" in on) wake_on_message=true ;; off) wake_on_message=false ;; *) print_error "--wake-on-message must be on or off"; return 1 ;; esac
                shift 2 ;;
            --hibernate-after)
                [[ $# -lt 2 ]] && { print_error "--hibernate-after requires hours (1-168) or off"; return 1; }
                case "$2" in
                    off|0) idle_hours=0 ;;
                    *) [[ "$2" =~ ^[0-9]+$ ]] && (( 10#$2 >= 1 && 10#$2 <= 168 )) || { print_error "--hibernate-after must be 1 to 168 hours, or off"; return 1; }
                       idle_hours=$((10#$2)) ;;
                esac
                shift 2 ;;
            --credential|--secret|--base-url|--cred-model|--dir|--account|--fallback)
                [[ $# -lt 2 ]] && { print_error "$1 requires a value"; return 1; }
                case "$1" in
                    --credential) cred_kind="$2" ;; --secret) cred_secret="$2" ;; --base-url) cred_base="$2" ;;
                    --cred-model) cred_model="$2" ;; --dir) cred_dir="$2" ;; --account) cred_account="$2" ;; --fallback) cred_fallback="$2" ;;
                esac
                shift 2 ;;
            -h|--help)
                cat << 'HELP'
Usage: aimaestro-agent.sh update <agent> [options]

Options:
  -t, --task <desc>      Update task description
  -m, --model <model>    Update AI model
  --args <arguments>     Update program arguments (e.g. "--continue --chrome")
  --tags <t1,t2>         Replace all tags
  --add-tag <tag>        Add a tag (repeat the flag to add several)
  --remove-tag <tag>     Remove a tag (repeat the flag to remove several)
  --type <type>          Change the agent type: simple, lola or jarvis
  --cerebellum <when>    Jarvis only: when-used or always
  --hibernate-after <h>  Hibernate the agent after it is idle this many hours (1-168), or off
  --wake-on-message <on|off>  Start the agent when a message or a board instruction finds it asleep

Model access (which account the agent uses; applied at its next wake):
  --credential <kind>    host-login | oauth-token | api-key | gateway | config-dir
  --secret <NAME>        the vault entry's NAME (aim-secret set NAME), never the value
  --base-url <url>       gateway address (https)       --cred-model <id>   gateway model (optional)
  --dir <path>           config-dir: a Claude config folder logged in to another account
  --account <text>       whose account or plan it is, shown to people
  --fallback <A,B>       vault NAMES this agent may move to when its account hits a usage limit

  Example: update dev-1 --credential oauth-token --secret PARTNER_MAX_TOKEN --account "Partner Max plan"
  A whole crew: for a in dev-1 dev-2 dev-3; do aimaestro-agent.sh update "$a" --credential ...; done
HELP
                return 0 ;;
            -*) print_error "Unknown option: $1"; return 1 ;;
            *) agent="$1"; shift ;;
        esac
    done

    [[ -z "$agent" ]] && { print_error "Agent name or ID required"; return 1; }

    # Validate model format if provided
    if [[ -n "$model" ]]; then
        if [[ ! "$model" =~ ^(claude-)?([a-z]+)(-[0-9]+(-[0-9]+)?(-[0-9]{8})?)?$ ]]; then
            print_error "Invalid model format: $model"
            print_error "Expected format: a model alias (sonnet, opus, haiku, fable, ...) or claude-{family}-{version}"
            return 1
        fi
    fi

    resolve_agent "$agent" || return 1

    # Build update payload
    local payload="{}"

    [[ -n "$task" ]] && payload=$(echo "$payload" | jq --arg t "$task" '. + {taskDescription: $t}')
    [[ -n "$model" ]] && payload=$(echo "$payload" | jq --arg m "$model" '. + {model: $m}')
    [[ -n "$tags" ]] && payload=$(echo "$payload" | jq --arg t "$tags" '. + {tags: ($t | split(","))}')
    [[ -n "$args" ]] && payload=$(echo "$payload" | jq --arg a "$args" '. + {programArgs: $a}')
    # The agent's type; the server checks the names (lib/agent-brain.mjs in AI Maestro)
    [[ -n "$agent_type$cerebellum" ]] && payload=$(echo "$payload" | jq --arg ty "$agent_type" --arg cb "$cerebellum" \
        '. + (if $ty == "" then {} else {type: $ty} end) + (if $cb == "" then {} else {brain: {cerebellum: $cb}} end)')
    # Idle hibernation and wake (F073); the server merges preferences, so the others stay
    [[ -n "$wake_on_message$idle_hours" ]] && payload=$(echo "$payload" | jq --arg w "$wake_on_message" --arg h "$idle_hours" \
        '. + {preferences: ((if $w == "" then {} else {wakeOnMessage: ($w == "true")} end) + (if $h == "" then {} else {hibernateAfterIdleHours: ($h | tonumber)} end))}')
    # The server checks the profile (and refuses a value where a vault name belongs)
    [[ -n "$cred_kind" ]] && payload=$(echo "$payload" | jq --arg k "$cred_kind" --arg s "$cred_secret" --arg b "$cred_base" \
        --arg m "$cred_model" --arg d "$cred_dir" --arg a "$cred_account" --arg f "${cred_fallback:-}" \
        '. + {credential: (({kind: $k, secret: $s, baseUrl: $b, model: $m, dir: $d, account: $a} | with_entries(select(.value != ""))) + (if $f == "" then {} else {fallback: ($f | split(","))} end))}')

    # Handle add/remove tag (need to get current tags first)
    if [[ -n "$add_tag" ]] || [[ -n "$remove_tag" ]]; then
        local current_tags
        current_tags=$(get_agent_data "$RESOLVED_AGENT_ID" | jq -r '.agent.tags // []')

        if [[ -n "$add_tag" ]]; then
            current_tags=$(echo "$current_tags" | jq --arg t "$add_tag" '. + ($t | split("\n")) | unique')
        fi
        if [[ -n "$remove_tag" ]]; then
            current_tags=$(echo "$current_tags" | jq --arg t "$remove_tag" '($t | split("\n")) as $drop | map(select(. as $x | $drop | index($x) | not))')
        fi

        payload=$(echo "$payload" | jq --argjson tags "$current_tags" '. + {tags: $tags}')
    fi

    # Call API
    local api_base
    api_base=$(get_api_base)

    local response
    # MEDIUM-010: Add timeout to curl
    response=$(curl -s --max-time 30 -X PATCH "${api_base}/api/agents/${RESOLVED_AGENT_ID}" \
        -H "Content-Type: application/json" \
        -d @- <<<"$payload")

    local error
    error=$(echo "$response" | jq -r 'if .error then (.message // .error) else empty end')
    if [[ -n "$error" ]]; then
        print_error "$error"
        return 1
    fi

    print_success "Agent updated: $RESOLVED_ALIAS"
    if [[ -n "$cred_kind" ]]; then
        local cred_info
        cred_info=$(curl -s --max-time 15 "${api_base}/api/agents/${RESOLVED_AGENT_ID}/credential")
        echo "  Model access: $(echo "$cred_info" | jq -r '.description // "?"') (at its next wake)"
        echo "$cred_info" | jq -r '.warnings[]? | "  Warning: " + .' >&2
    fi
}

# ============================================================================
# RENAME
# ============================================================================

cmd_rename() {
    local old_name="" new_name=""
    local rename_session=false rename_folder=false confirm_rename=false

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --rename-session) rename_session=true; shift ;;
            --rename-folder) rename_folder=true; shift ;;
            -y|--yes) confirm_rename=true; shift ;;
            -h|--help)
                cat << 'HELP'
Usage: aimaestro-agent.sh rename <old-name> <new-name> --yes [options]

Options:
  --rename-session    Also rename tmux session
  --rename-folder     Also rename project folder
  --yes, -y           Required for rename (safety flag)

Examples:
  # Rename agent (requires --yes for safety)
  aimaestro-agent.sh rename old-name new-name --yes

  # Rename agent and tmux session
  aimaestro-agent.sh rename old-name new-name --yes --rename-session

  # Rename agent, session, and project folder
  aimaestro-agent.sh rename old-name new-name --yes --rename-session --rename-folder
HELP
                return 0 ;;
            -*) print_error "Unknown option: $1"; return 1 ;;
            *)
                if [[ -z "$old_name" ]]; then old_name="$1"
                elif [[ -z "$new_name" ]]; then new_name="$1"
                fi
                shift ;;
        esac
    done

    [[ -z "$old_name" ]] && { print_error "Old name required"; return 1; }
    [[ -z "$new_name" ]] && { print_error "New name required"; return 1; }

    validate_agent_name "$new_name" || return 1

    resolve_agent "$old_name" || return 1

    # Check for name collision with new name
    if check_agent_exists "$new_name"; then
        print_error "Agent with name '$new_name' already exists"
        print_error "Use a different name"
        return 1
    fi

    # Require --yes for non-interactive mode
    if [[ "$confirm_rename" == false ]]; then
        print_error "Renaming agent '$RESOLVED_ALIAS' to '$new_name' requires --yes flag"
        print_error "Run with --yes to proceed"
        return 1
    fi

    # Update name via API
    local api_base
    api_base=$(get_api_base)

    local payload
    payload=$(jq -n --arg name "$new_name" '{name: $name}')

    local response
    # MEDIUM-010: Add timeout to curl
    response=$(curl -s --max-time 30 -X PATCH "${api_base}/api/agents/${RESOLVED_AGENT_ID}" \
        -H "Content-Type: application/json" \
        -d @- <<<"$payload")

    local error
    error=$(echo "$response" | jq -r 'if .error then (.message // .error) else empty end')
    if [[ -n "$error" ]]; then
        print_error "$error"
        return 1
    fi

    # Rename tmux session if requested
    if [[ "$rename_session" == true ]]; then
        local session_name
        session_name=$(get_agent_session_name "$RESOLVED_AGENT_ID")
        # CRITICAL-2: Validate tmux session names before use to prevent command injection
        if [[ -n "$session_name" ]] && validate_tmux_session_name "$session_name"; then
            # Use -- to separate options from arguments
            if tmux has-session -t "=${session_name}:" 2>/dev/null; then
                tmux rename-session -t "=${session_name}:" "$new_name"
                print_info "Renamed tmux session: $session_name -> $new_name"
            fi
        elif [[ -n "$session_name" ]]; then
            print_warning "Invalid tmux session name format, skipping session rename"
        fi
    fi

    # Rename folder if requested
    if [[ "$rename_folder" == true ]]; then
        local old_dir
        old_dir=$(get_agent_working_dir "$RESOLVED_AGENT_ID")
        if [[ -n "$old_dir" ]] && [[ -d "$old_dir" ]]; then
            local parent_dir
            parent_dir=$(dirname "$old_dir")
            local new_dir="${parent_dir}/${new_name}"

            # MEDIUM-001: Use mv -n (no-clobber) to avoid TOCTOU race
            if ! mv -n "$old_dir" "$new_dir" 2>/dev/null; then
                print_warning "Cannot rename folder (target may exist): $new_dir"
            else
                # HIGH-002: Use jq for JSON construction to avoid injection
                local dir_payload
                dir_payload=$(jq -n --arg d "$new_dir" '{workingDirectory: $d}')
                curl -s --max-time 30 -X PATCH "${api_base}/api/agents/${RESOLVED_AGENT_ID}" \
                    -H "Content-Type: application/json" \
                    -d @- <<<"$dir_payload" >/dev/null
                print_info "Renamed folder: $old_dir -> $new_dir"
            fi
        fi
    fi

    print_success "Agent renamed: $RESOLVED_ALIAS -> $new_name"
}

# ============================================================================
# EXPORT / IMPORT
# ============================================================================

cmd_export() {
    local agent="" output="" include_data=false include_folder=false

    while [[ $# -gt 0 ]]; do
        case "$1" in
            -o|--output)
                [[ $# -lt 2 ]] && { print_error "-o/--output requires a value"; return 1; }
                output="$2"; shift 2 ;;
            --include-data) include_data=true; shift ;;
            --include-folder) include_folder=true; shift ;;
            -h|--help)
                cat << 'HELP'
Usage: aimaestro-agent.sh export <agent> [options]

Options:
  -o, --output <file>    Output file (default: <name>.agent.json)
  --include-data         Include agent data directory (not implemented)
  --include-folder       Include project folder (not implemented)
HELP
                return 0 ;;
            -*) print_error "Unknown option: $1"; return 1 ;;
            *) agent="$1"; shift ;;
        esac
    done

    [[ -z "$agent" ]] && { print_error "Agent name required"; return 1; }

    resolve_agent "$agent" || return 1

    [[ -z "$output" ]] && output="${RESOLVED_ALIAS}.agent.json"

    # Get agent data
    local agent_data
    agent_data=$(get_agent_data "$RESOLVED_AGENT_ID")

    if [[ -z "$agent_data" ]]; then
        print_error "Failed to fetch agent data"
        return 1
    fi

    # Create export JSON
    local export_json
    export_json=$(create_export_json "$agent_data")

    # MEDIUM-1: Use atomic write pattern (write to temp, then rename)
    # This prevents data corruption on interrupted writes
    local tmp_output
    tmp_output=$(mktemp "${output}.XXXXXX") || {
        print_error "Failed to create temporary file"
        return 1
    }
    # Register for cleanup in case of early exit
    register_temp_file "$tmp_output"

    if ! echo "$export_json" > "$tmp_output"; then
        print_error "Failed to write to temporary file"
        rm -f "$tmp_output" 2>/dev/null
        return 1
    fi

    # Atomic rename - this either fully succeeds or fails
    if ! mv "$tmp_output" "$output"; then
        print_error "Failed to write to: $output"
        rm -f "$tmp_output" 2>/dev/null
        return 1
    fi
    print_success "Exported to: $output"
}

cmd_import() {
    local file="" new_name="" new_dir=""

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --name)
                [[ $# -lt 2 ]] && { print_error "--name requires a value"; return 1; }
                new_name="$2"; shift 2 ;;
            --dir)
                [[ $# -lt 2 ]] && { print_error "--dir requires a value"; return 1; }
                new_dir="$2"; shift 2 ;;
            -h|--help)
                cat << 'HELP'
Usage: aimaestro-agent.sh import <file> [options]

Options:
  --name <new-name>    Override agent name
  --dir <path>         Override working directory
HELP
                return 0 ;;
            -*) print_error "Unknown option: $1"; return 1 ;;
            *) file="$1"; shift ;;
        esac
    done

    [[ -z "$file" ]] && { print_error "Import file required"; return 1; }

    validate_import_file "$file" || return 1

    # MEDIUM-5: JSON schema validation for import files
    # Validate required fields and types to prevent JSON injection/corruption
    # We only care about the exit status (jq -e returns 1 if result is false/null)
    if ! jq -e '
        .agent
        | (type == "object") and
          (has("name")) and
          (.name | type == "string") and
          (.name | length > 0) and
          (.name | length <= 64) and
          (.name | test("^[a-zA-Z0-9_-]+$")) and
          (if has("workingDirectory") then (.workingDirectory | type == "string") else true end) and
          (if has("program") then (.program | type == "string") else true end) and
          (if has("model") then (.model | type == "string" or . == null) else true end) and
          (if has("tags") then (.tags | type == "array") else true end)
    ' "$file" >/dev/null 2>&1; then
        print_error "Import file validation failed: invalid schema"
        print_error "Required: .agent.name (string, alphanumeric+hyphens+underscores, 1-64 chars)"
        return 1
    fi

    # Read agent data
    local agent_data
    agent_data=$(jq -e '.agent' "$file") || {
        print_error "Failed to extract agent data from import file"
        return 1
    }

    # Override fields if specified
    [[ -n "$new_name" ]] && agent_data=$(echo "$agent_data" | jq --arg n "$new_name" '.name = $n')
    [[ -n "$new_dir" ]] && agent_data=$(echo "$agent_data" | jq --arg d "$new_dir" '.workingDirectory = $d')

    # Remove fields that shouldn't be imported
    agent_data=$(echo "$agent_data" | jq 'del(.id, .createdAt, .sessions, .status)')

    # Call API to create
    local api_base
    api_base=$(get_api_base)

    print_info "Importing agent..."
    local response
    response=$(curl -s --max-time 30 -X POST "${api_base}/api/agents" \
        -H "Content-Type: application/json" \
        -d @- <<<"$agent_data")

    local error
    error=$(echo "$response" | jq -r 'if .error then (.message // .error) else empty end')
    if [[ -n "$error" ]]; then
        print_error "$error"
        return 1
    fi

    local imported_name
    imported_name=$(echo "$response" | jq -r '.agent.name')
    print_success "Agent imported: $imported_name"
}

# ============================================================================
# CREDENTIAL (#65): move one agent or a whole crew to another account
# ============================================================================

cmd_credential() {
    local sub="${1:-}"
    case "$sub" in
        switch) shift ;;
        ""|-h|--help)
            cat << 'HELP'
Usage: aimaestro-agent.sh credential switch <agent>... | --crew <tag> --credential <kind> [options]

Set the model access of one or more agents, for example when a key runs out and a whole
crew has to move. The setting is applied when each agent wakes.

  --crew <tag>           every agent on this computer with this tag (e.g. team:ops)
  --credential <kind>    host-login | oauth-token | api-key | gateway | config-dir
  --secret <NAME>        the vault entry's NAME, never the value
  --base-url, --cred-model, --dir, --account   as for 'update'
  --fallback <A,B>       vault NAMES this agent may move to when its account hits a usage limit
  --restart              restart each agent now if it is idle; a working agent is skipped
                         and keeps its old account until you restart it

Example: credential switch --crew team:ops --credential oauth-token --secret ACME_MAX_TOKEN --restart
HELP
            return 0 ;;
        *) print_error "Unknown credential command: $sub (try: credential switch)"; return 1 ;;
    esac

    local crew="" restart=false
    local -a targets=() pass=()
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --crew)
                [[ $# -lt 2 ]] && { print_error "--crew requires a tag"; return 1; }
                crew="$2"; shift 2 ;;
            --restart) restart=true; shift ;;
            --credential|--secret|--base-url|--cred-model|--dir|--account|--fallback)
                [[ $# -lt 2 ]] && { print_error "$1 requires a value"; return 1; }
                pass+=("$1" "$2"); shift 2 ;;
            -*) print_error "Unknown option: $1"; return 1 ;;
            *) targets+=("$1"); shift ;;
        esac
    done
    [[ " ${pass[*]:-} " == *" --credential "* ]] || { print_error "--credential <kind> is required"; return 1; }

    local api_base
    api_base=$(get_api_base)
    if [[ -n "$crew" ]]; then
        local names n
        names=$(curl -s --max-time 30 "${api_base}/api/agents" | jq -r --arg t "$crew" '.agents[]? | select(.deletedAt == null and ((.tags // []) | index($t))) | .name')
        while IFS= read -r n; do [[ -n "$n" ]] && targets+=("$n"); done <<< "$names"
        [[ ${#targets[@]} -eq 0 ]] && { print_error "No agent on this computer has the tag $crew"; return 1; }
    fi
    [[ ${#targets[@]} -eq 0 ]] && { print_error "Name the agents, or give --crew <tag>"; return 1; }

    local activity="" a st failed=0
    local -a skipped=()
    $restart && activity=$(curl -s --max-time 30 "${api_base}/api/sessions/activity")
    for a in "${targets[@]}"; do
        echo "== $a"
        if ! cmd_update "$a" "${pass[@]}"; then failed=$((failed + 1)); continue; fi
        $restart || continue
        # Between tasks only: an agent at work keeps going on its old account until it is restarted
        st=$(echo "$activity" | jq -r --arg n "$a" '.activity[$n] | if . == null then "asleep" else "\(.status)/\(.hookStatus // "")" end' 2>/dev/null)
        case "$st" in
            asleep) ;;  # not running: it wakes on the new account
            idle/waiting_for_input|idle/idle|idle/)
                if is_current_session "$a"; then skipped+=("$a (this session)")
                elif resolve_agent "$a" && restart_agent "$RESOLVED_AGENT_ID" 3; then :
                else failed=$((failed + 1)); fi ;;
            *) skipped+=("$a (${st%%/*})") ;;
        esac
    done
    [[ ${#skipped[@]} -gt 0 ]] && print_warning "Not restarted, on the old account until restarted: ${skipped[*]}"
    [[ $failed -eq 0 ]] || { print_error "$failed agent(s) failed"; return 1; }
    print_success "Model access set for ${#targets[@]} agent(s)"
}

# ============================================================================
# MODULE (AI Maestro Modules, F134: features that plug into AI Maestro)
# ============================================================================

cmd_module() {
    local sub="${1:-list}"; [[ $# -gt 0 ]] && shift
    local api_base response
    api_base=$(get_api_base)
    case "$sub" in
        list|ls)
            local json=false
            [[ "${1:-}" == "--json" ]] && json=true
            response=$(curl -s --max-time 15 "${api_base}/api/modules") || { print_error "AI Maestro does not answer at ${api_base}"; return 1; }
            if [[ "$json" == true ]]; then echo "$response" | jq '.modules'; return 0; fi
            echo "$response" | jq -r '
              if (.modules | length) == 0 then "No modules on this host (~/.aimaestro/modules)"
              else .modules[] | (if .loaded then "loaded " else "FAILED " end) + .name + " " + (.version // "?")
                + (if .commit then " at " + .commit[0:7] else "" end)
                + (if .package then " (package by " + .package.publisher + ")" else "" end)
                + (if .error then "\n         " + .error else "" end)
                + (if .legacy then "\n         no aimaestro-module.json yet: update this module" else "" end) end'
            ;;
        add)
            local repo="" ref=""
            while [[ $# -gt 0 ]]; do
                case "$1" in
                    --ref) [[ $# -lt 2 ]] && { print_error "--ref requires a value"; return 1; }; ref="$2"; shift 2 ;;
                    -*) print_error "Unknown option: $1"; return 1 ;;
                    *) repo="$1"; shift ;;
                esac
            done
            [[ -z "$repo" ]] && { print_error "Usage: aimaestro-agent.sh module add <repo | package.tgz | https://...tgz> [--ref <branch|tag|commit>]"; return 1; }
            # A signed package (docs/SPEC-MODULES.md section 11): a .tgz file here, or an https link to one
            if [[ "$repo" == *.tgz ]]; then
                [[ -n "$ref" ]] && { print_error "--ref is for repos; a package is one version"; return 1; }
                if [[ "$repo" == https://* ]]; then
                    response=$(jq -n --arg u "$repo" '{url: $u}' | curl -s --max-time 900 -X POST "${api_base}/api/modules/package" -H "Content-Type: application/json" -d @-)
                else
                    [[ -f "$repo" ]] || { print_error "No such file: $repo"; return 1; }
                    response=$(curl -s --max-time 900 -X POST "${api_base}/api/modules/package" -H "Content-Type: application/gzip" --data-binary "@${repo}")
                fi
                local perr
                perr=$(echo "$response" | jq -r 'if .error then (.message // .error) else empty end' 2>/dev/null)
                [[ -n "$perr" ]] && { print_error "$perr"; return 1; }
                [[ "$(echo "$response" | jq -r '.name // empty' 2>/dev/null)" ]] || { print_error "AI Maestro did not accept the package (it needs 0.107.80 or newer): ${response:0:200}"; return 1; }
                print_success "Module $(echo "$response" | jq -r '.name + " " + .version + (if .updated then " updated" else " added" end) + ", signed by " + (.publisher.name // .publisher.id)')"
                echo "  It loads when AI Maestro restarts (pm2 restart ai-maestro)."
                return 0
            fi
            response=$(jq -n --arg r "$repo" --arg f "$ref" '{repo: $r} + (if $f == "" then {} else {ref: $f} end)' \
                | curl -s --max-time 900 -X POST "${api_base}/api/modules" -H "Content-Type: application/json" -d @-)
            local error
            error=$(echo "$response" | jq -r 'if .error then (.message // .error) else empty end')
            [[ -n "$error" ]] && { print_error "$error"; return 1; }
            print_success "Module $(echo "$response" | jq -r '.name + " " + .version + " added at " + .commit[0:7]')"
            echo "  It loads when AI Maestro restarts (pm2 restart ai-maestro). It runs inside AI Maestro: add only modules you trust."
            ;;
        update)
            local name="" yes=false
            while [[ $# -gt 0 ]]; do
                case "$1" in
                    -y|--yes) yes=true; shift ;;
                    -*) print_error "Unknown option: $1"; return 1 ;;
                    *) name="$1"; shift ;;
                esac
            done
            [[ -z "$name" ]] && { print_error "Usage: aimaestro-agent.sh module update <name> [--yes]"; return 1; }
            [[ "$name" =~ ^[a-z][a-z0-9-]{1,39}$ ]] || { print_error "Not a module name: $name"; return 1; }
            response=$(curl -s --max-time 180 "${api_base}/api/modules/${name}/update")
            local err
            err=$(echo "$response" | jq -r 'if .error then (.message // .error) else empty end')
            [[ -n "$err" ]] && { print_error "$err"; return 1; }
            if [[ "$(echo "$response" | jq -r '.updateAvailable')" != "true" ]]; then
                print_success "$name is up to date at $(echo "$response" | jq -r '.commit[0:7]')"; return 0
            fi
            echo "$name: newer version $(echo "$response" | jq -r '.latest[0:7]') (you have $(echo "$response" | jq -r '.commit[0:7]')). What changed:"
            echo "$response" | jq -r '.changes[] | "  " + .'
            if [[ "$yes" != true ]]; then echo "Run again with --yes to update."; return 0; fi
            response=$(jq -n --arg c "$(echo "$response" | jq -r '.latest')" '{commit: $c}' \
                | curl -s --max-time 900 -X PATCH "${api_base}/api/modules/${name}" -H "Content-Type: application/json" -d @-)
            err=$(echo "$response" | jq -r 'if .error then (.message // .error) else empty end')
            [[ -n "$err" ]] && { print_error "$err"; return 1; }
            print_success "$name moved to $(echo "$response" | jq -r '.commit[0:7] + " (version " + .version + ")"'). It loads when AI Maestro restarts."
            ;;
        remove|rm)
            local name="" yes=false
            while [[ $# -gt 0 ]]; do
                case "$1" in
                    -y|--yes) yes=true; shift ;;
                    -*) print_error "Unknown option: $1"; return 1 ;;
                    *) name="$1"; shift ;;
                esac
            done
            [[ -z "$name" ]] && { print_error "Usage: aimaestro-agent.sh module remove <name> --yes"; return 1; }
            [[ "$name" =~ ^[a-z][a-z0-9-]{1,39}$ ]] || { print_error "Not a module name: $name"; return 1; }
            [[ "$yes" != true ]] && { echo "This deletes ~/.aimaestro/modules/$name, with what the module keeps there. Run again with --yes."; return 0; }
            response=$(curl -s --max-time 60 -X DELETE "${api_base}/api/modules/${name}")
            local err
            err=$(echo "$response" | jq -r 'if .error then (.message // .error) else empty end')
            [[ -n "$err" ]] && { print_error "$err"; return 1; }
            print_success "$name removed. It stops when AI Maestro restarts."
            ;;
        -h|--help|help)
            cat << 'HELP'
Usage: aimaestro-agent.sh module <list|add|update|remove>

  list [--json]                       The AI Maestro Modules on this host, loaded or not, and why
  add <repo> [--ref <branch|tag|commit>]
                                      Clone a module (aimaestro-module.json at its root), pinned to a commit;
                                      it loads at the next restart of AI Maestro
  add <package.tgz | https://...tgz>  Install or update a module from a signed package (commercial modules);
                                      AI Maestro checks the publisher's signature and every file first
  update <name> [--yes]               Show what changed in the module's repo; with --yes, move to the newest commit
  remove <name> --yes                 Delete the module from this host

Modules add features to AI Maestro itself (meetings, the Jarvis cerebellum, company brains, your own).
The contract: docs/SPEC-MODULES.md in AI Maestro, and the example module repo.
HELP
            ;;
        *) print_error "Unknown module command: $sub (list, add, update, remove)"; return 1 ;;
    esac
}


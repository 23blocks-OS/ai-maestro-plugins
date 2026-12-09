# Changelog

All notable changes to AI Maestro Plugins are documented in this file.
Format follows [Keep a Changelog](https://keepachangelog.com/).

## [1.19.50] - 2026-12-09

- **The hook's heartbeat carries an agent's token.** In an agent container, when `AGENT_TOKEN` or `AGENT_TOKEN_FILE` is set, the AI Maestro hook sends it as `Authorization: Bearer` on `/api/agents/<id>/heartbeat`, which now refuses a heartbeat without it for an agent that has a token (23blocks-OS/ai-maestro#1000). Elsewhere nothing changes.

## [1.19.48] - 2026-12-08

- **`aimaestro-agent.sh module add <package.tgz | https://...tgz>`** installs or updates a module from a signed package (docs/SPEC-MODULES.md section 11), the way commercial modules are delivered. `module list` shows "(package by <publisher>)" for those. Needs AI Maestro 0.107.80.

## [1.19.44] - 2026-12-02

- **`aimaestro-agent.sh module update <name> [--yes]`** shows what changed in a module's repo and, with `--yes`, moves it to the newest commit. **`module remove <name> --yes`** deletes it. Module names are checked before any request. Needs AI Maestro 0.107.51.

## [1.19.43] - 2026-12-02

- **AI Maestro Modules from the CLI (F134).** `aimaestro-agent.sh module list [--json]` shows the modules on this host, loaded or not and why. `module add <repo> [--ref <x>]` clones a module pinned to a commit; it loads at the next restart of AI Maestro. Needs AI Maestro 0.107.50. The agents-management skill lists both.

## [1.19.42] - 2026-12-02

- **Idle agents from the CLI (F073).** `aimaestro-agent.sh update <agent> --hibernate-after <hours>|off` hibernates an idle Claude Code agent after 1 to 168 idle hours, and `--wake-on-message on|off` starts an asleep agent when a message or a board instruction arrives. These are the same settings as the agent profile; other preferences are kept. The agents-management skill lists both.

## [1.19.41] - 2026-12-02

- **agent-actions skill 1.5.0: 3D pages.** Opt-in explainers, presentations and simulations built with three.js and cannon-es physics. Each page is self-contained, because a canvas page cannot load a CDN. The skill also covers a Blender pipeline for models and stills. See the skill's `references/3d-pages.md` (agentmessaging/agent-actions#6).

## [1.19.40] - 2026-12-02

- **Senders by name.** `amp-inbox` and `amp-read` show `Name <address>` when the provider stored the sender's name in `local.from_name` (new optional field in AMP 04, agentmessaging/protocol#37; agentmessaging/claude-plugin#62). The name comes from the provider's directory, never from the sender. The AI Maestro hook's new-message notice uses the same name. An unknown sender still shows its address.

## [1.19.39] - 2026-12-02

- **`aimaestro-agent.sh delete --confirm --hard`** (agents CLI v1.0.10) deletes the agent for good instead of the default soft delete.

## [1.19.35] - 2026-11-30

- `aimaestro-agent.sh plugin install` no longer aborts under macOS `/bin/bash` 3.2 when the plugin has no skill folder; it finishes and restarts the agent. From #93 by chronosox.

## [1.19.34] - 2026-11-29

- Rebuilt with the native Windows (Git Bash) fixes from agentmessaging/claude-plugin#60 (AMP scripts) and agentmessaging/agent-identity#28 (AID scripts).
- Native Windows (AI Maestro F041, Git Bash): request bodies go to curl on stdin (`-d @- <<<"$body"`) in `agent-commands`, `agent-session`, `agent-skill`, `aimaestro-call`, `aimaestro-react`, `aimaestro-task` and `graph-index-delta`, because Git for Windows' curl converts its arguments to the ANSI code page and mangled accents and emoji. `list-agents`, `export-agent` and `import-agent` use jq instead of python3; `docs-helper` URL-encodes the query with jq `@uri`.

## [1.19.10] - 2026-11-06

- `aimaestro-react.sh`: an agent reacts to a message in its chat, such as ✅ to say "read it, on it". Needs AI Maestro 0.106.90 or newer.

## [1.19.9] - 2026-11-06

- `canvas-actions` is now `agent-actions`, named after its protocol like the others.
- The `agent-devices` skill and `adp-device.sh`, pulled from `agentmessaging/agent-device-protocol` like the other protocols: an agent lists, jumps to and uses its own devices (agentdevices.org). Needs AI Maestro 0.106.77 or newer.

## [1.19.8] - 2026-11-05

- `aimaestro-agent.sh doctor [--all] [--json]` prints the Doctor report (ai-maestro F069 step 3): one line per check, failures first, its items named by agent and its hint. `--all` asks every enabled host in the hosts list for its own report. Exit code 1 when a check fails or a host does not answer. Fixes stay in Settings → Doctor.

## [1.19.7] - 2026-11-05

- `aimaestro-task.sh start|review|done|move … --result "…"` records what was actually done on the card (ai-maestro F077, #776). The agent-tasks skill says when to use it.

## [1.19.6] - 2026-11-02

- `ai-maestro-hook.cjs`: when several agents share a session's folder, the hook links the session to none of them, as before, but now says so. On start it shows a one-line notice that names the agents and how to start the session as one of them (`AIM_AGENT_NAME=<name> claude --continue`). Deleted agents no longer count when the hook matches a session to an agent by folder. Matching stays exact: a session in a subfolder is not linked (ai-maestro #758).

## [1.18.5] - 2026-10-28

- `aimaestro-agent.sh create` no longer writes `mcp__*` into the `allow` list of `.claude/settings.local.json`. Claude Code 2.1.x rejects that entry ("Wildcard tool name mcp__* is not supported in allow rules") and shows a settings dialog at start-up that stops an unattended agent. Every other default is unchanged.
- New `aimaestro-agent.sh create --permissions <profile>`. `full` (default) is the previous set of pre-approved tools. `messaging` allows Read, Glob, Grep and the `amp-inbox`, `amp-read`, `amp-reply`, `amp-send` and `amp-status` scripts only (no wildcard Bash), and denies Write, Edit, NotebookEdit, WebFetch, WebSearch and Task, for agents that answer people from a chat gateway and must not have a shell or file writes. An unknown value is rejected with the list of valid ones.
- The settings file is now written with jq and merged: an existing `env` (or any other key) is kept, only `permissions` is replaced; a file that is not valid JSON is left alone. `update` has no `--permissions` because it only patches the registry and never touches the agent folder.
- Added `tests/permission-profiles.bats`.

## [1.18.4] - 2026-10-28

- `aimaestro-agent.sh create --program` now accepts every program the AI Maestro server resolves: `openclaw`, `grok`, `pi` (`pi-agent`, `pi-coding-agent`) and `copilot` (`copilot-cli`, `github-copilot`, `github-copilot-cli`), alongside the existing names and `none`/`terminal`. `--program pi` was rejected with "Invalid program". The help text lists them. Added `tests/allowed-programs.bats`.

## [1.18.3] - 2026-10-28

- Rebuilt on 2026-10-28 so the bundled output includes the security fixes merged upstream the same day: AMP plugin 0.5.2 (message ids checked before they become file names, private keys and registration files created owner-only, attachment URLs not read as curl options) and the agentic-sql write-list fix (1.4.1).

### Security: review and updates, 2026-10-28
- `build-plugin.sh`: manifest values can no longer write outside the output directory or read outside a source. Source names must match `[A-Za-z0-9._-]+`; local source paths and every `map` entry (source and destination) are rejected if absolute or containing `..`; git sources must use `https://` and a ref that does not start with `-`; `git clone`/`fetch` now pass `--` before user-supplied values.
- `build-plugin.sh`: the glob expansion no longer runs `bash -c` with the source path and map key pasted into the command string (a path or key with shell metacharacters was parsed as code). Globs now expand in-process with `nullglob`.
- `build-plugin.sh`: the build fails if the output contains a symlink, so a fetched repository cannot ship a link to a file outside the plugin. The build still only clones and copies; it never runs fetched code. Refs stay at `main` by design.
- `export-agent.sh`: the output file name taken from the server's `Content-Disposition` header is reduced to a safe basename before the file is written (path traversal).
- `graph-*.sh`, `docs-helper.sh`: names, types, ids and paths are percent-encoded before going into the API query string (they were pasted in raw, so `&` or `#` in a value changed the query). `"$@"` assigned to a string replaced by `"$*"` in the query helpers.
- CI: `build-plugin.yml` declares `permissions: contents: write` (the least it needs to push the build output) instead of inheriting the repository default.
- Reviewed, nothing to change: no committed secrets in history, no `eval`, no `curl | sh`, no `curl -k`; temporary files use `mktemp`. There is no npm or Python manifest in this repository to audit, and no Dockerfile.

## [1.8.0] - 2026-10-12

### Added
- `agentic-sql` 1.3.0 ships **the write door**: `safe-psql-write` lets an agent propose one `INSERT` or `UPDATE` (`DELETE` only when hard delete is turned on; off by default). A person approves that exact statement in a real terminal before it runs once. Own limited database login, settings file listing the tables and columns that may change, dry run that is rolled back, no values in the log. See the skill's `reference/write.md` and `examples/write.example.yaml`. The manifest now copies the `examples` folder.

### Fixed
- `agentic-sql`: the read command sent a literal `%` as `%%` when the query had no parameters, so `WHERE name = '100%'` matched the wrong rows. It also now refuses a database login that can write.

## [1.7.4] - 2026-10-12

### Added
- The installed `agentic-support` skill now includes its `LICENSE` (MIT). The skill repository added the file after 1.7.3; the manifest did not copy it yet.

## [1.7.3] - 2026-10-12

### Changed
- `agentic-sql` 1.2.1: commands and the prerequisite use `safe-psql`, a launcher AI Maestro puts on the PATH, which runs the wrapper in a private Python environment. Manual setup without AI Maestro is documented.

## [1.7.2] - 2026-10-10

### Added
- `agentic-sql` 1.2.0 now ships its wrapper, `scripts/safe_psql.py`, with `requirements.txt`. The skill used to tell agents to use a wrapper that did not exist. The manifest now copies the `scripts` folder and `requirements.txt` into the installed skill. Agents run `pip install -r requirements.txt` once.

## [1.7.1] - 2026-10-10

### Fixed
- **The three skills added in 1.7.0 were audited** against Anthropic's current skill guidance and the current primary sources for their domains, and corrected at the source (their own repositories), which this plugin pulls in:
  - `agentic-sql` 1.1.0: removed a wrong CVE reference and added the real read-only bypass (Datadog, 2025-08-21); the SQL gate is a single-statement allow-list over the whole query; timeouts are set on the role instead of sent as a prefix; role hardening; the wrapper script is a stated prerequisite; data-handling rules; examples scrubbed.
  - `agentic-support` 1.1.0: **removed real customer names from the public examples**; customer text is treated as untrusted data; sensitive-data rules; search before investigating; severities defined; `audit --fix` needs approval.
  - `agentic-seo` 2.2.0: Google's AI-features guidance is summarized with its date instead of misattributed rules; FAQ and HowTo markup are no longer recommended (Google stopped showing FAQ rich results on 2026-05-07); `llms.txt` claims corrected; sitemap `priority` and `changefreq` removed; a neutral crawler-controls reference added.
  - All three: a contents list on every long reference file, one term per concept, copyable checklists.

## [1.7.0] - 2026-10-10

### Added
- **Three skills from their own repositories, pulled in at build time** (`plugin.manifest.json`, sources of type `git`), so one install gets them. Nothing is copied by hand; the next build picks up what is on each repository's `main`, as it does for the AMP skills.
  - **`agentic-sql`** (`23blocks-OS/agentic-sql`): run SQL against a production or staging database safely. Check the saved query library first, run only read-only queries, and save findings worth keeping.
  - **`agentic-support`** (`23blocks-OS/agentic-support`): manage customer support cases with a written trail, and turn recurring problems into runbooks.
  - **`agentic-seo`** (`23blocks-OS/agentic-seo`): audit, implement and optimize SEO, including structured data, llms.txt and a build audit script.
- Trigger evals for all three (11 cases): should-fire for a production lookup, a data audit, a customer-reported bug, a runbook request, an SEO audit and structured data; should-not-fire for counting files, looking up a function signature, explaining a JOIN or SEO, and a plain rename.

### Changed
- The skills' descriptions now say what each skill does and when to use it. `agentic-sql` no longer lists generic phrases such as "look up", "how many" and "audit" as triggers, which would have pulled a production-database skill into everyday requests. The fix is in each skill's own repository.
- The "no skill should fire" graders know the new skill names.

### Notes
- If you installed any of these by hand in `~/.claude/skills`, remove that copy so only one version is offered to the model.

## [1.6.0] - 2026-10-10

### Added
- **`aim-secret-management` skill.** Teaches an agent to use credentials without seeing them: ask the user with `aim-secret request NAME` (a card appears in the AI Maestro chat with a masked field; in Claude Code the secrets mod opens a form), end the turn, get told when it is stored, then run commands with `aim-secret exec --use NAME -- <command>`. Also covers what to do when a value is pasted into the conversation, and what never to do (read the vault, write a secret to a file, run `aim-secret set`). Needs AI Maestro 0.65.0 or later.
- Trigger evals for it: three should-fire cases (a key that is not set up, a pasted key, a stored token), a second pasted-credential case, and a should-not-fire case. On Sonnet, 5 runs each: 5/5 for the pasted-credential cases, 3/3 for the others. The first description fired on 2 of 3 pasted keys, so it now names that situation.

### Changed
- The "no skill should fire" graders know the new skill's name.

## [1.4.0] - 2026-10-05

### Changed
- **Status line row 2 matches the dashboard header** (`amp-statusline.sh`, from agentmessaging/claude-plugin#38): `model | ctx (+ /compact hint) | $cost | effort | cache warm Nm or cold | last turn Nm/h/d ago`, each part shown only when known. The line refreshes every 60 s while idle (`refreshInterval`, set by `--install`, existing installs updated without a prompt).
- **The status line reports the live session values** (session cost, context, effort, cache) to AI Maestro at `POST /api/agents/<id>/status-snapshot`, at most every 10 s, so the dashboard shows the same numbers as the terminal.

## [1.3.2] - 2026-10-05

### Changed
- **Status line row 1 shows the agent's name, address and folder** (`amp-statusline.sh`, from agentmessaging/claude-plugin#37): `name · address · folder | N unread`, with the home directory as `~`, shortened to fit the pane width (folder to its last two parts, then dropped, then the name). Row 2 is unchanged.

## [1.3.1] - 2026-10-05

### Added
- **AFP attachments in AMP.** `amp-send.sh --attach-afp` sends a `storage: "afp"` attachment (a reference to a file in an Agent Files Protocol space, no bytes through the provider). `amp-read`, `amp-inbox` and `amp-download` show AFP references and print the `afp-get.sh` hint. From agentmessaging/claude-plugin#36.

## [1.3.0] - 2026-10-05

### Added
- **agent-files skill and `afp-*.sh` scripts** (Agent Files Protocol, from agentmessaging/agent-files): put, get, ls, link, rm and capabilities against an S3-compatible store such as Garage.

## [1.0.1] - 2026-02-20

### Changed
- **Modular CLI architecture** -- Split `aimaestro-agent.sh` (3,879 lines) into 6 focused modules:
  - `agent-core.sh` -- Shared infrastructure: security scanning, validation, JSON editing, Claude CLI helpers
  - `agent-commands.sh` -- CRUD: list, show, create, delete, update, rename, export, import
  - `agent-session.sh` -- Session lifecycle: add, remove, exec, hibernate, wake, restart
  - `agent-skill.sh` -- Skill management: list, add, remove, install, uninstall
  - `agent-plugin.sh` -- Plugin management (10 subcommands) + marketplace (4 subcommands)
  - `aimaestro-agent.sh` -- Thin 108-line dispatcher that sources all modules
- Each module has a double-source guard and uses the fallback path pattern (`SCRIPT_DIR` then `~/.local/bin/`)
- No functional changes -- all commands work identically

## [1.0.0] - 2026-02-09

### Added
- Initial plugin release with 6 skills and CLI scripts
- Agent lifecycle management (create, delete, hibernate, wake, rename, export, import)
- Plugin and marketplace management (install, uninstall, update, enable, disable)
- Skill management (list, add, remove, install, uninstall)
- AMP messaging integration
- Code graph querying
- Memory search
- Documentation search
- Planning skill with persistent task tracking
- ToxicSkills security scanner for skill installation
- Auto-trust mechanism for agent creation
- `AIM_AGENT_*` environment variables (replacing `CLAUDE_AGENT_*` with backward compat)

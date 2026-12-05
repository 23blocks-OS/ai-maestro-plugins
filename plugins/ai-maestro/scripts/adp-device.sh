#!/bin/bash
# adp-device.sh - an agent's own devices (the Agent Device Protocol, agentdevices.org).
# It asks the agent's controller, which holds the key and refuses what the protocol refuses. It speaks AI Maestro's
# controller API; apps/controller offers the same operations over MCP.
#
# Version: 1.0.1
set -u -o pipefail

API="${AIMAESTRO_API:-http://localhost:23000}"
API="${API%/}"
AGENT="${AIM_AGENT_ID:-}"

die() { echo "Error: $*" >&2; exit 1; }

command -v curl >/dev/null 2>&1 || die "curl is required"
command -v jq >/dev/null 2>&1 || die "jq is required"

usage() {
  cat <<'USAGE'
Usage: adp-device.sh <command> ... [--agent <id>]

Commands:
  list [--refresh] [--json]          Your devices, and which one is active
  jump <device>                      Make it your active device
  jump none                          No active device
  health <device>                    Works on any of your devices
  snapshot <device>                  Take a picture; prints the file path
  watch <device> [seconds]           Live camera, 1 to 30 s (default 5); prints the last frame's path
  listen <device> [seconds]          Record the microphone, 1 to 10 s (default 5); prints the WAV path
  show <device> "<text>" [--style fit|ticker|number] [--for <s>] [--animation <a>]
                                     Show text on the device's display
  show-image <device> <file> [--for <s>] [--animation <a>]
                                     Show a PNG or JPEG, up to 256 KiB
  express <device> <expression> [--for <s>] [--look <dir>] [--icon <emoji>] [--intensity 0-1] [--animation <a>]
                                     Show an expression on the device's face (S007)
  play-video <device> <file> [fps] [--loop]
                                     Play the first 20 s of any video on the device's face (S010); needs ffmpeg
  say <device> "<text>"              Say up to 500 bytes of text
  run <device> <custom.owner.action> [--arg name=value]...   A capability the device's owner defined
                                     --arg makes true, false and numbers typed; --string keeps text as text

--for is in seconds (0 keeps it until the next call). Animations: none, pulse, bounce, fade, shake, float, rise.
Expressions and icons: the ones the device offers (see list). Looks: center, left, right, up, down.
<device> is the name or the key. Sensors, output and custom capabilities need the active device: jump first.
The device's own grants still apply: if one is refused, ask the person at the device.
USAGE
}

# --agent counts before or after the command: `adp-device.sh list --agent <id>` must not act as AIM_AGENT_ID
rest=()
while [ $# -gt 0 ]; do
  case "$1" in
    --agent) [ $# -ge 2 ] || die "--agent needs an id"; AGENT="$2"; shift 2 ;;
    -h|--help) [ ${#rest[@]} -eq 0 ] && { usage; exit 0; }; rest+=("$1"); shift ;;
    *) rest+=("$1"); shift ;;
  esac
done
set -- ${rest[@]+"${rest[@]}"}
[ $# -ge 1 ] || { usage; exit 1; }
[ -n "$AGENT" ] || die "AIM_AGENT_ID is not set: this command runs inside an AI Maestro agent, or give --agent <id>"
BASE="$API/api/agents/$(jq -rn --arg a "$AGENT" '$a | @uri')/devices"

# Args: method url [json]. Prints the body; fails with the server's own message.
request() {
  local method="$1" url="$2" json="${3:-}" out body code
  local args=(-s -m 60 -X "$method" -w '\n%{http_code}')
  if [ -n "$json" ]; then args+=(-H 'Content-Type: application/json' --data-binary @-); fi
  out=$(printf '%s' "$json" | curl "${args[@]}" "$url") || die "AI Maestro did not answer at $API"
  code="${out##*$'\n'}"
  body="${out%$'\n'*}"
  if [ "$code" -ge 400 ] || [ "$(jq -r '.ok == false' <<<"$body" 2>/dev/null)" = "true" ]; then
    die "$(jq -r '.message // .error // "request failed"' <<<"$body" 2>/dev/null || echo "HTTP $code")"
  fi
  jq -e . >/dev/null 2>&1 <<<"$body" || die "AI Maestro at $API did not answer with JSON: is it 0.106.77 or newer?"
  printf '%s' "$body"
}

# Name or key to KEY. Sets a variable: `die` inside $(...) would end only the subshell.
KEY=""
resolve() {
  local want="$1" devices
  devices=$(request GET "$BASE") || exit 1
  KEY=$(jq -r --arg w "$want" '[.devices[] | select(.key == $w or .name == $w) | .key] | if length == 1 then .[0] else "" end' <<<"$devices")
  [ -n "$KEY" ] || die "No single device called \"$want\". See: adp-device.sh list"
}

invoke() {
  local key="$1" capability="$2" args="${3:-}"
  [ -n "$args" ] || args='{}'
  # Through stdin: Linux refuses one argument over 128 KB, and an image is more
  request POST "$BASE/$key/invoke" "$(jq -c --arg c "$capability" '{capability: $c, args: .}' <<<"$args")"
}

# Display options after the arguments: sets POS (the rest) and OPTS (a JSON object of the fields given)
display_options() {
  POS=(); OPTS='{}'
  while [ $# -gt 0 ]; do
    case "$1" in
      --style|--animation|--look|--icon)
        [ $# -ge 2 ] || die "$1 needs a value"
        OPTS=$(jq -c --arg k "${1#--}" --arg v "$2" '.[$k] = $v' <<<"$OPTS"); shift 2 ;;
      --for)
        [[ "${2:-}" =~ ^[0-9]+(\.[0-9]+)?$ ]] || die "--for needs seconds"
        OPTS=$(jq -c --argjson v "$2" '.durationMs = ($v * 1000 | floor)' <<<"$OPTS"); shift 2 ;;
      --intensity)
        [[ "${2:-}" =~ ^[0-9]+(\.[0-9]+)?$ ]] || die "--intensity needs a number from 0 to 1"
        OPTS=$(jq -c --argjson v "$2" '.intensity = $v' <<<"$OPTS"); shift 2 ;;
      --*) die "Unknown option: $1" ;;
      *) POS+=("$1"); shift ;;
    esac
  done
}

cmd="$1"; shift
case "$cmd" in
  list)
    url="$BASE"; json=false
    for a in "$@"; do
      case "$a" in
        --refresh) url="$BASE?refresh=1" ;;
        --json) json=true ;;
        *) die "Unknown option: $a" ;;
      esac
    done
    body=$(request GET "$url") || exit 1
    if [ "$json" = true ]; then jq '.devices' <<<"$body"; exit 0; fi
    [ "$(jq '.devices | length' <<<"$body")" -gt 0 ] || { echo "No devices."; exit 0; }
    jq -r '.devices[] | "\(if .active then "*" else " " end) \(.name)  \(.state)  \(.capabilities | join(", "))"' <<<"$body"
    ;;
  jump)
    [ $# -eq 1 ] || die "Usage: jump <device> | none"
    if [ "$1" = none ]; then
      devices=$(request GET "$BASE") || exit 1
      first=$(jq -r '.devices[0].key // empty' <<<"$devices")
      [ -n "$first" ] || { echo "No devices."; exit 0; }
      request DELETE "$BASE/$first/jump" >/dev/null; echo "No active device."
    else
      resolve "$1"; request POST "$BASE/$KEY/jump" >/dev/null; echo "Active: $1"
    fi
    ;;
  health)
    [ $# -eq 1 ] || die "Usage: health <device>"
    resolve "$1"; invoke "$KEY" device.health | jq -c '.value'
    ;;
  snapshot)
    [ $# -eq 1 ] || die "Usage: snapshot <device>"
    resolve "$1"; invoke "$KEY" camera.snapshot | jq -r '.value.path'
    ;;
  watch|listen)
    [ $# -ge 1 ] && [ $# -le 2 ] || die "Usage: $cmd <device> [seconds]"
    kind=video; [ "$cmd" = listen ] && kind=microphone
    seconds="${2:-5}"
    [[ "$seconds" =~ ^[0-9]+$ ]] || die "seconds must be a whole number"
    resolve "$1"; request POST "$BASE/$KEY/media" "$(jq -cn --arg k "$kind" --argjson s "$seconds" '{kind: $k, seconds: $s}')" | jq -r '.value.path'
    ;;
  show)
    display_options "$@"; set -- ${POS[@]+"${POS[@]}"}
    [ $# -eq 2 ] || die "Usage: show <device> \"<text>\" [--style fit|ticker|number] [--for <s>] [--animation <a>]"
    resolve "$1"; invoke "$KEY" display.text "$(jq -c --arg t "$2" '{text: $t} + .' <<<"$OPTS")" >/dev/null; echo "Shown."
    ;;
  express)
    display_options "$@"; set -- ${POS[@]+"${POS[@]}"}
    [ $# -eq 2 ] || die "Usage: express <device> <expression> [--for <s>] [--look <dir>] [--icon <emoji>] [--intensity 0-1] [--animation <a>]"
    resolve "$1"; invoke "$KEY" display.expression "$(jq -c --arg e "$2" '{expression: $e} + .' <<<"$OPTS")" >/dev/null; echo "Shown."
    ;;
  show-image)
    display_options "$@"; set -- ${POS[@]+"${POS[@]}"}
    [ $# -eq 2 ] || die "Usage: show-image <device> <file> [--for <s>] [--animation <a>]"
    [ -f "$2" ] || die "No such file: $2"
    case "$2" in
      *.png|*.PNG) mime=image/png ;;
      *.jpg|*.jpeg|*.JPG|*.JPEG) mime=image/jpeg ;;
      *) die "Only PNG and JPEG" ;;
    esac
    [ "$(wc -c < "$2")" -le 262144 ] || die "The image is over 256 KiB"
    resolve "$1"; invoke "$KEY" display.image "$(base64 < "$2" | tr -d '\n' | jq -Rsc --arg m "$mime" --argjson o "$OPTS" '{mime: $m, data: .} + $o')" >/dev/null; echo "Shown."
    ;;
  play-video)
    loop=false
    if [ "${!#}" = --loop ]; then loop=true; set -- "${@:1:$(($# - 1))}"; fi
    [ $# -ge 2 ] && [ $# -le 3 ] || die "Usage: play-video <device> <file> [fps] [--loop]"
    [ -f "$2" ] || die "No such file: $2"
    fps="${3:-12}"
    [[ "$fps" =~ ^[0-9]+$ ]] && [ "$fps" -ge 1 ] && [ "$fps" -le 30 ] || die "fps must be 1 to 30"
    command -v ffmpeg >/dev/null 2>&1 || die "play-video needs ffmpeg"
    tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
    # A round 240 px face: fill the square, then lower the quality until the clip is at most 1 MiB
    for q in 5 8 12 18 25 31; do
      ffmpeg -loglevel error -y -i "$2" -t 20 -an -vf "fps=$fps,scale=240:240:force_original_aspect_ratio=increase,crop=240:240" \
        -pix_fmt yuvj420p -q:v "$q" -f mjpeg "$tmp/clip.mjpeg" || die "ffmpeg could not read $2"
      [ "$(wc -c < "$tmp/clip.mjpeg")" -le 1048576 ] && break
    done
    [ "$(wc -c < "$tmp/clip.mjpeg")" -le 1048576 ] || die "Still over 1 MiB: use a shorter clip or a lower fps"
    resolve "$1"
    invoke "$KEY" display.video "$(base64 < "$tmp/clip.mjpeg" | tr -d '\n' | jq -Rsc --argjson f "$fps" --argjson l "$loop" '{mime: "video/x-motion-jpeg", data: ., fps: $f, loop: $l}')" >/dev/null
    echo "Playing."
    ;;
  say)
    [ $# -eq 2 ] || die "Usage: say <device> \"<text>\""
    resolve "$1"; invoke "$KEY" speaker.say "$(jq -cn --arg t "$2" '{text: $t}')" >/dev/null; echo "Said."
    ;;
  run)
    [ $# -ge 2 ] || die "Usage: run <device> <custom.owner.action> [--arg name=value] [--string name=value]..."
    device="$1"; capability="$2"; shift 2
    args='{}'
    while [ $# -gt 0 ]; do
      [ $# -ge 2 ] && [[ "$2" == *=* ]] || die "Use --arg name=value or --string name=value"
      case "$1" in
        # Only these become typed: the protocol's arguments are strings, numbers and booleans, never nested
        --arg) args=$(jq -c --arg k "${2%%=*}" --arg v "${2#*=}" '. + {($k): (if $v == "true" then true elif $v == "false" then false elif ($v | test("^-?(0|[1-9][0-9]*)(\\.[0-9]+)?$")) then ($v | tonumber) else $v end)}' <<<"$args") ;;
        --string) args=$(jq -c --arg k "${2%%=*}" --arg v "${2#*=}" '. + {($k): $v}' <<<"$args") ;;
        *) die "Use --arg name=value or --string name=value" ;;
      esac
      shift 2
    done
    resolve "$device"; invoke "$KEY" "$capability" "$args" | jq -c '.value'
    ;;
  *) usage; die "Unknown command: $cmd" ;;
esac

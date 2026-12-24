#!/bin/sh
# Claude and Codex (ChatGPT) subscription quotas, fetched fresh on every run; nothing is
# cached or kept running. Without arguments it draws them in the terminal, --wait also
# waits for Enter (for the Waybar click window) and offers a Claude limit reset that can
# be used now, --use-reset ID uses that reset, and --json prints the data for
# waybar_ai_quota.sh. The Claude login comes from Claude Code on the nas, which answers for
# the laptops; the ChatGPT login comes from OpenCode on this machine.

usage() {
        printf 'Usage: ai_quota.sh [--json | --wait | --use-reset ID]\n' >&2
        exit 2
}

case "${1:-}" in
        '' | --json | --wait) [ "$#" -le 1 ] || usage ;;
        # Reset IDs look like full-reset-2611; Claude Code checks the same pattern.
        --use-reset)
                [ "$#" -eq 2 ] && [ "${#2}" -le 40 ] || usage
                case "$2" in '' | *[!a-z0-9_-]*) usage ;; esac
                ;;
        *) usage ;;
esac
set -f
PATH=$PATH:/opt/bin # Claude Code on the nas; a command over SSH does not have it.
nl='
'

# Prints a provider entry that carries only an error message.
failure() {
        jq -cn --arg name "$1" --arg short "$2" --arg error "$3" --arg plan "${4:-}" \
                '{name: $name, short: $short, plan: $plan, error: $error}'
}

# Prints a provider entry for a login whose subscription has ended; Waybar leaves it out.
ended() {
        jq -cn --arg name "$1" --arg short "$2" \
                '{name: $name, short: $short, plan: "", ended: true, error: "No active subscription."}'
}

# Succeeds when a login expiry in milliseconds is known and has passed.
expired() {
        [ "$1" -gt 0 ] 2> /dev/null && [ "$1" -le "$(($(date +%s) * 1000))" ]
}

# Prints the response body, or an error message and fails. $3 holds extra headers, one per
# line, and $5, when given, a JSON body to POST. The token reaches curl on stdin, never on
# its command line.
request() {
        case "$2" in '' | *[!A-Za-z0-9._~+/=-]*)
                printf 'The saved login is unreadable.\n'
                return 1
                ;;
        esac
        url=$1 bearer=$2 extra=$3 hint=$4
        # Claude Code gives a limit reset up to 25 seconds to answer.
        if [ -n "${5:-}" ]; then
                set -- --max-time 30 -H 'Content-Type: application/json' --data-binary "$5"
        else
                set -- --max-time 15
        fi
        response=$({
                printf 'header = "Authorization: Bearer %s"\n' "$bearer"
                printf '%s\n' "$extra" | sed -n 's/^..*$/header = "&"/p'
        } | curl -q --config - --proto '=https' --silent --connect-timeout 5 "$@" \
                -H 'Accept: application/json' -w "\\n%{http_code}" "$url" 2> /dev/null) || {
                printf 'No connection to the service.\n'
                return 1
        }
        status=${response##*"$nl"}
        case "$status" in
                2[0-9][0-9])
                        printf '%s\n' "${response%"$nl"*}"
                        return 0
                        ;;
                401 | 403) printf 'Login expired. %s\n' "$hint" ;;
                429) printf 'Too many requests. Try again later.\n' ;;
                *) printf 'The service answered with HTTP %s.\n' "$status" ;;
        esac
        return 1
}

# Claude Code's own headers with the installed version: the usage answer lists the limit
# resets only to Claude Code.
claude_headers() {
        version=$(claude --version 2> /dev/null)
        version=${version%% *}
        printf 'anthropic-beta: oauth-2025-04-20\n'
        case "$version" in
                '' | *[!0-9.]*) ;;
                *) printf 'User-Agent: claude-cli/%s (external, cli)\n' "$version" ;;
        esac
}

# Sets $token and $plan from the Claude Code login. Fails without a login on this machine,
# and with $error set when the login cannot be used.
claude_login() {
        error=
        file="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/.credentials.json"
        [ -r "$file" ] || return 1
        set -- $(jq -r '.claudeAiOauth | "\(.accessToken // "") \(.expiresAt // 0) \(.subscriptionType // "")"' \
                "$file" 2> /dev/null)
        token=${1:-} plan=${3:-}
        if [ "$#" -lt 2 ]; then
                error='The Claude Code login is unreadable.'
        elif expired "$2"; then
                error='Login expired. Start Claude Code once.'
        else
                return 0
        fi
        return 1
}

claude_quota() {
        claude_login || {
                [ -z "$error" ] || failure Claude C "$error" "$plan" # No login here: leave Claude out.
                return 0
        }
        headers=$(claude_headers)
        body=$(request https://api.anthropic.com/api/oauth/profile "$token" "$headers" \
                'Start Claude Code once.') || {
                failure Claude C "$body" "$plan"
                return
        }
        # The plan saved with the login is not updated when Claude Code refreshes it, so the
        # profile tells whether the subscription is still active.
        case $(printf '%s\n' "$body" | jq -r 'select(.account | type == "object")
		| (.account.has_claude_pro // false) or (.account.has_claude_max // false)
		  or .organization.subscription_status == "active"' 2> /dev/null) in
                true) ;;
                false)
                        ended Claude C
                        return
                        ;;
                *)
                        failure Claude C 'Unexpected answer from Anthropic.' "$plan"
                        return
                        ;;
        esac
        body=$(request 'https://api.anthropic.com/api/oauth/usage?cedar_ember=1&skip_spend=1' "$token" \
                "$headers" 'Start Claude Code once.') || {
                failure Claude C "$body" "$plan"
                return
        }
        # The limit resets come from Claude Code's reset program (cedar_ember). The answer
        # says whether one can be used now; otherwise the note gives Claude Code's reason.
        printf '%s\n' "$body" | jq -c --arg plan "$plan" '
		# No regular expressions: jq on the nas is built without them.
		def epoch: if endswith("Z") or endswith("+00:00") then try (.[:19] + "Z" | fromdateiso8601) catch null
			else null end;
		def window($label): {label: $label,
			used: (.utilization | if type == "number" then . else null end),
			resets_at: (.resets_at | if type == "string" then epoch else null end)};
		def kind:
			if .gives_back_weekly == true then "fable"
			elif .type == "full" or .type == "session" or .type == "weekly" then .type
			else (.clears // []) | any(.[]; . == "five_hour") as $five | any(.[]; . != "five_hour") as $other
				| if $five and ($other | not) then "session" elif $other and ($five | not) then "weekly" else "full" end
			end;
		def note($s):
			if .paused == true then "paused"
			else (.unavailable_reason
				// (if $s.cooldown_until != null then "cooldown" else null end)
				// first(.blocking // [] | .[] | {five_hour: "blocked_five_hour", seven_day: "blocked_seven_day",
					seven_day_opus: "blocked_opus", seven_day_sonnet: "blocked_sonnet"}[tostring] // empty)
				// (if (.blocking // []) != [] then "blocked_other"
				    elif $s.at_limit == true and (.clears // []) - ($s.exhausted // []) == (.clears // [])
				    then "cannot_clear"
				    elif .use_requires_limit == false then "unavailable" else "needs_limit" end))
				| {cooldown: "try again in a minute",
				   blocked_five_hour: "not while you are at your 5-hour limit",
				   blocked_seven_day: "not while you are at your weekly limit",
				   blocked_opus: "not while you are at your Opus limit",
				   blocked_sonnet: "not while you are at your Sonnet limit",
				   blocked_other: "not while you are at a limit it does not refill",
				   cannot_clear: "does not refill the limit you have reached",
				   needs_limit: "usable once you reach a limit it refills"}[tostring] // "cannot be used right now"
			end;
		def resets: .cedar_ember as $s | [$s.grants // [] | .[] | objects
			| select((.id | type == "string" and . != "" and length <= 40
					and explode - ("abcdefghijklmnopqrstuvwxyz0123456789_-" | explode) == [])
				and (.resets_left | type == "number" and . > 0))
			| kind as $kind | (.ends_at | if type == "string" then epoch else null end) as $ends
			| select($ends == null or $ends > now)
			| (.usable_now == true and .paused != true) as $usable
			| {id, kind: $kind,
			   label: {full: "full reset", session: "5-hour reset", weekly: "weekly reset", fable: "Fable reset"}[$kind],
			   left: .resets_left, ends_at: $ends, usable: $usable, note: (if $usable then null else note($s) end)}];
		{name: "Claude", short: "C", plan: $plan,
		 windows: [((.five_hour // {}) | window("5-hour")), ((.seven_day // {}) | window("Weekly"))],
		 resets: (try resets catch [])}
	' 2> /dev/null || failure Claude C 'Unexpected answer from Anthropic.' "$plan"
}

codex_quota() {
        db="${XDG_DATA_HOME:-$HOME/.local/share}/opencode/opencode.db"
        [ -r "$db" ] && command -v sqlite3 > /dev/null 2>&1 || return 0
        # Read-only: OpenCode keeps the refreshed ChatGPT login in its database.
        login=$(sqlite3 -readonly -cmd '.timeout 2000' "$db" "select value from credential
		where integration_id = 'openai' order by time_updated desc limit 1;" 2> /dev/null) || login=
        [ -n "$login" ] || return 0 # No ChatGPT login in OpenCode: leave Codex out.
        set -- $(printf '%s\n' "$login" |
                jq -r '"\(.access // "") \(.expires // 0) \(.metadata.accountID // "")"' 2> /dev/null)
        case "${3:-}" in
                '' | *[!A-Za-z0-9_-]*)
                        failure Codex G 'The OpenCode login is unreadable.'
                        return
                        ;;
        esac
        expired "$2" && {
                failure Codex G 'Login expired. Use a GPT model in OpenCode once.'
                return
        }
        body=$(request https://chatgpt.com/backend-api/wham/usage "$1" "ChatGPT-Account-Id: $3" \
                'Use a GPT model in OpenCode once.') || {
                failure Codex G "$body"
                return
        }
        [ "$(printf '%s\n' "$body" | jq -r '.plan_type?' 2> /dev/null)" = free ] && {
                ended Codex G
                return
        }
        # A window that has not started yet reports its full length as the time to reset.
        printf '%s\n' "$body" | jq -c '
		def window($seconds; $label):
			[.rate_limit.primary_window, .rate_limit.secondary_window]
			| map(objects | select(.limit_window_seconds == $seconds)) | .[0] as $w
			| {label: $label,
			   used: ($w.used_percent | if type == "number" then . else null end),
			   resets_at: (if $w == null or ($w.used_percent == 0 and $w.reset_after_seconds == $seconds)
			               then null else $w.reset_at end)};
		{name: "Codex", short: "G", plan: (.plan_type // ""),
		 windows: [window(18000; "5-hour"), window(604800; "Weekly")]}
	' 2> /dev/null || failure Codex G 'Unexpected answer from OpenAI.'
}

on_nas() {
        [ "$(uname -n)" = nas ]
}

data() {
        {
                if on_nas; then
                        claude_quota
                else
                        "$HOME/.local/bin/ssh_connection.sh" .local/bin/ai_quota.sh --json < /dev/null 2> /dev/null |
                                jq -ce '.providers[] | select(.name == "Claude")' 2> /dev/null ||
                                failure Claude C 'No answer from the nas.'
                fi
                codex_quota
        } | jq -cs '{fetched_at: (now | floor), providers: .}'
}

# Uses a Claude limit reset, as Claude Code's /limit-reset does, and prints the outcome.
use_reset() {
        if ! on_nas; then
                outcome=$("$HOME/.local/bin/ssh_connection.sh" .local/bin/ai_quota.sh --use-reset "$1" \
                        < /dev/null 2> /dev/null) || outcome='No answer from the nas.'
                printf '%s\n' "${outcome:-The reset could not be confirmed. Check again in a minute.}"
                return
        fi
        claude_login || {
                printf '%s\n' "${error:-No Claude Code login here.}"
                return
        }
        headers=$(claude_headers)
        body=$(request https://api.anthropic.com/api/oauth/profile "$token" "$headers" \
                'Start Claude Code once.') || {
                printf '%s\n' "$body"
                return
        }
        org=$(printf '%s\n' "$body" | jq -r '.organization.uuid // empty' 2> /dev/null)
        case "$org" in '' | *[!0-9a-f-]*)
                printf 'Unexpected answer from Anthropic.\n'
                return
                ;;
        esac
        # Every try gets a new request ID, as in Claude Code.
        body=$(jq -cn --arg grant "$1" --arg id "$(cat /proc/sys/kernel/random/uuid)" \
                '{program: "cedar_ember", grant_id: $grant, request_id: $id}')
        body=$(request "https://api.anthropic.com/api/organizations/$org/reset_rate_limits" "$token" \
                "$headers" 'Start Claude Code once.' "$body") || {
                printf '%s\n' "$body"
                return
        }
        case $(printf '%s\n' "$body" | jq -r '.result' 2> /dev/null) in
                reset) printf 'Limits reset.\n' ;;
                already_used) printf 'That reset was already used. Nothing changed.\n' ;;
                not_limited) printf 'The reset only works at a usage limit. Nothing was used.\n' ;;
                cooldown) printf 'Another reset was just started on your account. Try again in a minute.\n' ;;
                ineligible) printf 'This reset is not available any more. Nothing was used.\n' ;;
                *) printf 'The reset could not be confirmed. Check again in a minute.\n' ;;
        esac
}

case "${1:-}" in
        --json)
                data
                exit
                ;;
        --use-reset)
                use_reset "$2"
                exit
                ;;
esac

colour=false
[ -t 1 ] && [ -z "${NO_COLOR:-}" ] && colour=true

# Fetches the quotas into $quota and draws them. Colours are the terminal's own palette
# entries, so the view follows the Neurowave theme.
show() {
        [ -t 1 ] && printf 'Fetching quotas...'
        quota=$(data)
        [ -t 1 ] && printf '\r\033[K'
        printf '%s\n' "$quota" | jq -r --argjson colour "$colour" '
		def paint($code; $text): if $colour and $code != "" then "\u001b[\($code)m\($text)\u001b[0m" else $text end;
		def spaces($n): " " * ([$n, 0] | max);
		def width: 50;
		# A line is a list of [colour, text] parts; a row pads it by its visible length.
		def visible($parts): $parts | map(.[1]) | add // "" | length;
		def line($parts): $parts | map(paint(.[0]; .[1])) | add // "";
		def row($left; $right): line($left + [["", spaces(width - visible($left + $right))]] + $right);
		def level($left): if $left <= 10 then "31" elif $left <= 25 then "33" else "32" end;
		def bar($left; $cells): ($left * $cells / 100 * 8 | round) as $eighths
			| ("█" * ($eighths / 8 | floor)) + (["", "▏", "▎", "▍", "▌", "▋", "▊", "▉"][$eighths % 8])
			| [., "░" * ($cells - length)];
		def duration($s):
			if $s >= 86400 then "\($s / 86400 | floor)d \($s % 86400 / 3600 | floor)h"
			elif $s >= 3600 then "\($s / 3600 | floor)h \($s % 3600 / 60 | floor)m"
			else "\([$s / 60 | ceil, 1] | max)m" end;
		def resets:
			if .resets_at == null then (if .used > 0 then "reset time not reported" else "not started yet" end)
			else ((.resets_at - now) | floor | [., 0] | max) as $in
				| "resets in \(duration($in)), "
				  + (.resets_at | strflocaltime(if $in < 86400 then "%H:%M" else "%a %d %b %H:%M" end))
			end;
		def title: .label + spaces(8 - (.label | length));
		def window:
			if .used == null then [line([["", title], ["2", "not reported"]])]
			else (100 - .used | [., 0] | max | [., 100] | min) as $left | bar($left; 30) as $bar
				| [row([["", title], [level($left), $bar[0]], ["2;37", $bar[1]]];
				       [["1;" + level($left), "\($left | round)%"], ["", " left"]]),
				   line([["", spaces(8)], ["2", resets]])]
			end;
		# A limit reset the account holds, yellow like the Waybar letter.
		def limit_reset:
			[line([["", "Reset   "], ["33", "\(.left) \(.label)\(if .left > 1 then "s" else "" end)"
				+ (if .ends_at == null then "" else " · use by " + (.ends_at | strflocaltime("%a %d %b %H:%M")) end)]])]
			+ (if .note == null then [] else [line([["", spaces(8)], ["2", .note]])] end);
		def plan: .plan // "" | ascii_downcase | (.[:1] | ascii_upcase) + .[1:];
		def provider: [row([["1;36", .name]]; [["35", plan]])]
			+ (if .error then [line([["33", .error]])] else [(.windows[] | window[]), (.resets[]? | limit_reset[])] end);
		[row([["1;35", "AI QUOTA"]]; [["2", (.fetched_at | strflocaltime("%H:%M"))]]),
		 line([])]
		+ (if (.providers | length) == 0 then [line([["33", "No Claude Code or OpenCode login here."]])]
		   else [.providers | to_entries[] | (if .key > 0 then [line([])] else [] end) + (.value | provider) | .[]]
		   end)
		| .[]
	'
}

show
[ "${1:-}" = --wait ] || exit 0

# Offers the first Claude limit reset that can be used now; r and Enter use it.
set -- $(printf '%s\n' "$quota" | jq -r 'first(.providers[]? | select(.name == "Claude") | .resets[]?
	| select(.usable) | "\(.id) \(.label)") // empty' 2> /dev/null)
if [ "$#" -ge 2 ]; then
        grant=$1
        shift
        printf '\nType r and press Enter to use the %s.\nPress Enter to close...' "$*"
        read -r answer
        case "$answer" in r | R)
                printf 'Using the %s...' "$*"
                outcome=$(use_reset "$grant")
                # Waybar fetches the new quota on signal 9.
                pkill -RTMIN+9 -x -u "$(id -u)" waybar
                printf '\033[H\033[2J'
                show
                printf '\n%s\nPress Enter to close...' "$outcome"
                read -r _
                ;;
        esac
        exit 0
fi
printf '\nPress Enter to close...'
read -r _

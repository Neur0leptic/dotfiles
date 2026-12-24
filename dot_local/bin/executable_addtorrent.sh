#!/bin/sh

n() {
        notify-send "Torrents" "${1}"
}

pr() {
        printf "%s\n" "${@}"
}

# The nas downloads for all our machines: its "torrent" command hands everything on to its
# Transmission. A machine without the nas uses its own.
NAS=""
command -v ssh_connection.sh > /dev/null 2>&1 && NAS="1"

transmission() {
        [ "${NAS}" ] || {
                transmission-remote "${@}"
                return
        }
        # The words go through a shell on the nas, so each one is quoted.
        words=""
        for word in "${@}"; do
                words="${words} '$(pr "${word}" | sed "s/'/'\\\\''/g")'"
        done
        ssh_connection.sh "doas /usr/local/bin/torrent${words}"
}

m() {
        tmp="/tmp/rofi_m_$$"
        cat > "$tmp"

        # Calculate max visible characters ignoring \0 metadata
        x="$(awk -F'\0' '{print length($1)}' "$tmp" | sort -rn | head -1)"
        [ -z "$x" ] && x=10

        # Ensure it's wide enough for the prompt + some padding
        chk="$(printf '%s' "${1}" | awk '{print length($0)}')"
        [ "$x" -lt "$chk" ] && x="$chk"

        # Add generous padding for icons, prompt and checkboxes
        x=$((x + 18))

        # Clamp between 35 and 70
        [ "$x" -lt 35 ] && x=35
        [ "$x" -gt 70 ] && x=70

        cat "$tmp" | rofi -dmenu -i -show-icons -p "${1}" \
                -theme-str "window { width: ${x}ch; }" "${2:-}"
        rm -f "$tmp"
}

find_id() {
        opts="$(transmission -l | sed -E '1d;$d; s/^ *([0-9]+).*\s{2,}(.+)$/\1 \2/')"
        id="$(pr "${opts}" | m "Torrent List" -multi-select | hck -Ld ' ' -f1)"
}

tor_id() {
        find_id

        for torrent_id in $(pr "${id}"); do
                i="${i}${torrent_id},"
        done

        i="${i%,}"
}

# Torrents may leave only through Mullvad. Behind the nas wireguard.sh sees to that; elsewhere it
# just starts the program.
start_daemon() {
        if command -v wireguard.sh > /dev/null 2>&1; then
                wireguard.sh mullvad-only transmission-daemon
        else
                transmission-daemon
        fi
}

# Jellyfin shows films and series, Audiobookshelf audiobooks and books. The rest is in
# ~/nas/downloads/other.
add_nas() {
        FOLDER="$(printf "Film\0icon\037video-x-generic\nSeries\0icon\037folder-videos\nAudiobook\0icon\037audio-x-generic\nBook\0icon\037x-office-document\nOther\0icon\037folder" | m "Download to")"

        case "${FOLDER}" in
                "Film") FOLDER="films" ;;
                "Series") FOLDER="series" ;;
                "Audiobook") FOLDER="audiobooks" ;;
                "Book") FOLDER="books" ;;
                "Other") FOLDER="other" ;;
                *) exit ;;
        esac

        HASH="${MAGNET#*btih:}"
        HASH="${HASH%%&*}"
        transmission add "${FOLDER}" "${MAGNET}" && n "\"${HASH}\" added to ${FOLDER}." || n "The nas did not take \"${HASH}\"."
}

add() {
        MAGNET="$(wl-paste)"

        pr "${MAGNET}" | rg -q '^[0-9a-fA-F]{40}$' && {
                MAGNET="magnet:?xt=urn:btih:${MAGNET}"
        } || {
                pr "${MAGNET}" | rg -q '^magnet:\?xt=urn:btih:[0-9a-fA-F]{40}' || {
                        n "Clipboard not valid"
                        exit
                }
        }

        [ "${NAS}" ] && {
                add_nas
                return
        }

        while read -r tracker; do
                MAGNET="${MAGNET}&tr=${tracker}"
        done < "${XDG_DATA_HOME}/trackers.txt"

        pidof transmission-daemon > "/dev/null" || {
                start_daemon
                sleep "3"
        }

        transmission-remote -a "${MAGNET}" &&
                HASH="${MAGNET#*btih:}"
        HASH="${HASH%%&*}"
        n "\"${HASH}\" added."
}

remove() {
        tor_id

        transmission -t ${i} -r && n "${i} removed"
}

tor_prio() {
        tor_id

        PRIORITY="$(printf "High\0icon\037audio-volume-high\nNormal\0icon\037audio-volume-medium\nLow\0icon\037audio-volume-low" | m "Select Priority")"

        case "${PRIORITY}" in
                "High") transmission -t "${id}" -Bh ;;
                "Normal") transmission -t "${id}" -Bn ;;
                "Low") transmission -t "${id}" -Bl ;;
                *) exit ;;
        esac && n "\"${id}\" priority set to ${PRIORITY}."
}

file_prio() {
        find_id

        sel="$(transmission -t "${id}" -f |
                sed -E '1,2d; s/^[ ]*([0-9]+):[ ]+([^ ]+ +){3}([^ ]+ [^ ]+)[ ]+(.*)/\1 \3 \4/' |
                m "Files of ${id}" -multi-select | hck -Ld ' ' -f1)"

        PRIORITY="$(printf "High\0icon\037audio-volume-high\nNormal\0icon\037audio-volume-medium\nLow\0icon\037audio-volume-low\nNo Download\0icon\037media-playback-stopped" | m "Priority")"

        for f in ${sel}; do
                i="${i}${f},"
        done

        i=${i%,}

        case "${PRIORITY}" in
                "High") ARGS="-g ${i} -ph ${i}" ;;
                "Normal") ARGS="-g ${i} -pn ${i}" ;;
                "Low") ARGS="-g ${i} -pl ${i}" ;;
                "No Download") ARGS="-G ${i} -pl ${i}" ;;
                *) exit ;;
        esac

        transmission -t "${id}" ${ARGS}
        n "Prio ${PRIORITY}: ${i}"
}

start_stop() {
        CHOICE="$(printf "Start\0icon\037media-playback-playing\nStop\0icon\037media-playback-paused" | m "Action torrent(s)")"

        tor_id

        case "${CHOICE}" in
                "Start") transmission -t "${i}" --start && n "Started: ${i}" ;;
                "Stop") transmission -t "${i}" --stop && n "Stopped: ${i}" ;;
                *) exit ;;
        esac
}

no_download() {
        tor_id
        transmission -t "${id}" -G "all"
}

# Service control follows the installed distribution; package selection belongs
# to the installer's optional full-tier torrent choice.
privileged() {
        if command -v doas >/dev/null 2>&1; then set -- doas "$@"; else set -- sudo "$@"; fi
        # A compositor keybinding has no terminal for password authentication.
        if [ -t 0 ]; then "$@"; else foot -e "$@"; fi
}

service_installed() {
        if command -v rc-service >/dev/null 2>&1; then
                [ -x "/etc/init.d/$1" ]
        else
                systemctl cat "$1.service" >/dev/null 2>&1
        fi
}

search() {
        [ "${NAS}" ] && {
                librewolf "http://$(ssh -G nas 2> /dev/null | awk '$1 == "hostname" { print $2 }'):9696/search"
                return
        }

        service_installed prowlarr && service_installed flaresolverr || {
                n "Search needs Prowlarr and FlareSolverr. Select torrent tools in the installer's full tier."
                return 1
        }

        # Start the optional services only when search is requested.
        if command -v rc-service >/dev/null 2>&1; then
                if ! rc-service prowlarr status >/dev/null 2>&1; then
                        n "Starting Prowlarr..."
                        privileged rc-service prowlarr start || return 1
                fi
                if ! rc-service flaresolverr status >/dev/null 2>&1; then
                        n "Starting Flaresolverr..."
                        privileged rc-service flaresolverr start || return 1
                fi
        else
                systemctl is-active --quiet prowlarr.service || {
                        n "Starting Prowlarr..."
                        privileged systemctl start prowlarr.service || return 1
                }
                systemctl is-active --quiet flaresolverr.service || {
                        n "Starting Flaresolverr..."
                        privileged systemctl start flaresolverr.service || return 1
                }
        fi

        # Wait for both local web interfaces.
        i="0"
        while [ "${i}" -lt "15" ]; do
                curl -s "http://localhost:9696" > "/dev/null" &&
                        curl -s "http://localhost:8191" > "/dev/null" && break
                i="$((i + 1))"
                sleep "0.5"
        done

        [ "${i}" -lt "15" ] || {
                n "Services did not start properly."
                n "Check the prowlarr and flaresolverr service logs."
                exit
        }

        n "Prowlarr & Flaresolverr ready"

        librewolf "http://localhost:9696/search"
}

killsv() {
        if command -v rc-service >/dev/null 2>&1; then
                privileged rc-service prowlarr stop 2>/dev/null
                privileged rc-service flaresolverr stop 2>/dev/null
        else
                privileged systemctl stop prowlarr.service flaresolverr.service 2>/dev/null
        fi
        kill -9 $(pgrep -f 'transmission-daemon') 2>/dev/null
        n "Services are closed"
}

list() {
        awk_script='
		BEGIN {
		FS = ": "
		OFS = "\t"
		R="\033[1;91m"
		G="\033[1;92m"
		B="\033[1;94m"
		Y="\033[1;93m"
		C="\033[1;96m"
		P="\033[1;95m"
		W="\033[1;97m"
		RES="\033[0m"
		}
		/^===$/ {
		# A new round: clear what is left of the last one, then write over it from the top.
		printf "\033[J\033[H"
		print R"+"C"--------"R"+"C"----------"R"+"C"-------"R"+"C"-------"R"+"C"-----------------------------------------------------------"R"+"RES
		print R"| "W"DONE   "R"| "G"HAVE     "R"| "P"DOWN  "R"| "Y"ETA   "R"| "W"NAME                                                      "R"|"RES
		print R"+"C"--------"R"+"C"----------"R"+"C"-------"R"+"C"-------"R"+"C"-----------------------------------------------------------"R"+"RES
		}
		/^  Name/ {
		title = $2
		}
		/^  Percent Done/ {
		sub(/%$/, "", $2)
		done = sprintf("%.1f%%", $2)
		}
		/^  ETA/ {
		sub(/.*\(/, "", $2)
		sub(/ seconds\)/, "", $2)
		eta = int($2 / 60)
		}
		/^  Download Speed/ {
		speed = $2
		sub(/ .*/, "", speed)
		}
		/^  Have/ {
		sub(/ \(.*\)/, "", $2)
		sub(/ /, "", $2)
		have = $2
		}
		/^LIMITS & BANDWIDTH/ {
		if (done == "100.0%") {
			speed = "Done"
			eta = "Done"
		}
		printf R"| "W"%-6s "R"| "G"%-8s "R"| "P"%-5s "R"| "Y"%-5s "R"| "W"%-57s "R"|\n"RES, done, have, speed, eta, substr(title, 1, 57)
		print R"+"C"--------"R"+"C"----------"R"+"C"-------"R"+"C"-------"R"+"C"-----------------------------------------------------------"R"+"RES
		fflush()
		}
		'
        watch="while :; do echo ===; transmission-remote -t all -i; sleep 1; done"
        [ "${NAS}" ] && watch="ssh_connection.sh doas /usr/local/bin/torrent watch"
        footclient -a torrent-float zsh -c "${watch} | awk '${awk_script}'"
}

TOOLS="transmission-daemon transmission-remote hck"
[ "${NAS}" ] && TOOLS="hck"
for tool in ${TOOLS}; do
        command -v "$tool" >/dev/null 2>&1 || {
                n "Missing $tool. Select optional torrent tools in the installer's full tier."
                exit 1
        }
done

# Only a Transmission on this machine is started and stopped here.
OWN="\nKillall\0icon\037system-shutdown\nDaemon\0icon\037transmission"
[ "${NAS}" ] && OWN=""

C="$(printf "List\0icon\037text-x-generic\nAdd\0icon\037list-add\nRemove\0icon\037user-trash\nTorrent Prio\0icon\037preferences-system\nFile Prio\0icon\037application-x-bittorrent\nStart/Stop\0icon\037media-playback-paused\nDisable All Files\0icon\037media-playback-stopped\nSearch\0icon\037system-search${OWN}" | m "Torrents")"

case "${C}" in
        "Add") add ;;
        "Remove") remove ;;
        "List") list ;;
        "Torrent Prio") tor_prio ;;
        "File Prio") file_prio ;;
        "Start/Stop") start_stop ;;
        "Disable All Files") no_download ;;
        "Search") search ;;
        "Killall") killsv ;;
        "Daemon") start_daemon && n "Transmission ready" ;;
        *) exit ;;
esac

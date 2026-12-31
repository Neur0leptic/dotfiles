#!/bin/sh

# Ask for a title, author, year and language, search LibGen for EPUBs and PDFs
# and save the chosen book in ~/nas/media/books. A question left empty is not used as a filter.
# Words given as arguments skip the questions: get_books.sh pride prejudice
#
# On our own machines all of this happens on the nas, in the folder of Audiobookshelf,
# and "a" looks for the same words as an audiobook on the torrent sites.

# Only the nas has this command.
TORRENT="/usr/local/bin/torrent"

if [ ! -x "$TORRENT" ] && command -v ssh_connection.sh >/dev/null 2>&1; then
	exec ssh_connection.sh -t ".local/bin/get_books.sh '$(printf '%s' "$*" | sed "s/'/'\\\\''/g")'"
fi

# LibGen may see only Mullvad's address. Behind the nas wireguard.sh sees to that; elsewhere it
# just starts the script.
if [ -z "${GET_BOOKS_MULLVAD:-}" ] && command -v wireguard.sh >/dev/null 2>&1; then
	export GET_BOOKS_MULLVAD=1
	exec wireguard.sh mullvad-only "$0" "$@"
fi

# All of them lead to the same library, and one can be silent for hours.
LIBGEN_DOMAINS="libgen.vg libgen.la libgen.gl libgen.li"
LIBGEN_DOMAIN="${LIBGEN_DOMAINS%% *}"
BOOKS_DIR="${HOME}/nas/media/books"
# Tries in a row that bring no new data before a download is given up: twice at each address
TRIES="8"
RETRY_DELAY="5"

# Colors follow the rofi theme: prompts yellow, details blue, saved green, errors red.
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
	YELLOW="$(printf '\033[33m')" BLUE="$(printf '\033[34m')" GREEN="$(printf '\033[32m')"
	RED="$(printf '\033[31m')" BOLD="$(printf '\033[1m')" NC="$(printf '\033[0m')"
else
	YELLOW="" BLUE="" GREEN="" RED="" BOLD="" NC=""
fi

SEP="$(printf '\037')"

# Prints the number of matching files ("?" when the page has none), then one
# line per book: title, authors, publisher, year, language, size, md5, edition
# and file type, separated by \037.
PARSE='
function clean(s) {
	gsub(/<[^>]*>/, " ", s)
	gsub(/&nbsp;/, " ", s); gsub(/&quot;/, "\"", s); gsub(/&#0*39;/, "\047", s)
	gsub(/&lt;/, "<", s); gsub(/&gt;/, ">", s); gsub(/&amp;/, "\\&", s)
	gsub(/[[:space:]]+/, " ", s); gsub(/^ | $/, "", s)
	return s
}
{ page = page $0 " " }
END {
	total = "?"
	if (match(page, /curtab=f">Files <span class="badge badge-primary">[0-9]+/)) {
		total = substr(page, RSTART, RLENGTH)
		sub(/.*>/, "", total)
	}
	print total
	start = index(page, "id=\"tablelibgen\"")
	if (!start) exit
	page = substr(page, start)
	stop = index(page, "</table>")
	if (stop) page = substr(page, 1, stop - 1)
	rows = split(page, row, /<\/tr>/)
	for (r = 1; r <= rows; r++) {
		if (split(row[r], cell, /<td[^>]*>/) < 10 || !match(row[r], /md5=[0-9a-fA-F]+/)) continue
		md5 = tolower(substr(row[r], RSTART + 4, RLENGTH - 4))
		title = ""
		edition = ""
		if (match(cell[2], /href="edition\.php\?id=[0-9]+"[^>]*>/)) {
			title = substr(cell[2], RSTART + RLENGTH)
			sub(/<\/a>.*/, "", title)
			# The link ends with the edition in italics, often empty: Title <i>2</i>
			if (match(title, /<i>[^<]*<\/i>[[:space:]]*$/)) {
				edition = substr(title, RSTART)
				title = substr(title, 1, RSTART - 1)
			}
		}
		print clean(title) "\037" clean(cell[3]) "\037" clean(cell[4]) "\037" clean(cell[5]) \
			"\037" clean(cell[6]) "\037" clean(cell[8]) "\037" md5 "\037" clean(edition) \
			"\037" type
	}
}'

# The same for audiobooks, which come as title, size in bytes, seeders and site.
SHOW_AUDIO='
BEGIN { FS = "\037" }
{
	size = ($2 >= 1073741824) ? sprintf("%.1f GB", $2 / 1073741824) : sprintf("%d MB", $2 / 1048576)
	printf "%s%2d%s  %s%s%s\n", cy, NR, cn, cw, $1, cn
	printf "    %s%s · %d %s · %s%s\n", cb, size, $3, ($3 == 1 ? "seeder" : "seeders"), $4, cn
}'

# Two lines per book: number and title, then authors, edition, publisher, year,
# language, file type and size.
SHOW='
# 2 becomes "2nd edition", 17th and Eighth get " edition"; longer forms such
# as "17th Edition" or "1st ed." stay as LibGen has them.
function edition(s,    n) {
	if (s ~ /^[0-9]+$/) {
		if (s + 0 == 0) return ""
		n = s % 100
		if (n >= 11 && n <= 13) return s "th edition"
		n = s % 10
		return s (n == 1 ? "st" : (n == 2 ? "nd" : (n == 3 ? "rd" : "th"))) " edition"
	}
	if (tolower(s) ~ /^([0-9]+|[a-z-]+)(st|nd|rd|th)$/) return s " edition"
	return s
}
function names(s, sep,    part, n, i, out, seen) {
	n = split(s, part, /[[:space:]]*;[[:space:]]*/)
	for (i = 1; i <= n; i++) {
		sub(/[[:space:],]+$/, "", part[i])
		if (part[i] == "" || (part[i] in seen)) continue
		seen[part[i]] = 1
		out = out (out == "" ? "" : sep) part[i]
	}
	return out
}
function add(s) {
	if (s != "") details = details (details == "" ? "" : " · ") s
}
BEGIN { FS = "\037" }
{
	author = (split($2, part, /[[:space:]]*;[[:space:]]*/) > 2) ? names(part[1], "") " et al." : names($2, "; ")
	details = ""
	add(author); add(edition($8)); add($3); add($4); add(names($5, ", ")); add(toupper($9)); add($6)
	printf "%s%2d%s  %s%s%s\n", cy, NR, cn, cw, $1, cn
	if (details != "") printf "    %s%s%s\n", cb, details, cn
}'

info() {
	printf '%s%s%s\n' "$BLUE" "$1" "$NC"
}

error() {
	printf '%s%s%s\n' "$RED" "$1" "$NC" >&2
}

get_useragent() {
	CACHE_FILE="${TMPDIR:-/tmp}/ff_ua"
	CACHE_MAX_AGE="86400"
	if [ -f "$CACHE_FILE" ] && [ "$(($(date +%s) - $(stat -c %Y "$CACHE_FILE" 2>/dev/null || echo 0)))" -lt "$CACHE_MAX_AGE" ]; then
		cat "$CACHE_FILE"
		return
	fi
	VER="$(curl -s --connect-timeout 5 --max-time 10 'https://product-details.mozilla.org/1.0/firefox_versions.json' |
		sed -n 's/.*"LATEST_FIREFOX_VERSION": *"\([0-9]*\)\..*/\1/p' | head -n 1)"
	[ -z "$VER" ] && VER="144"
	UA="Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:${VER}.0) Gecko/20100101 Firefox/${VER}.0"
	printf '%s' "$UA" > "$CACHE_FILE"
	printf '%s' "$UA"
}

# LibGen language codes; most of its files use these three-letter forms.
lang_code() {
	CODE="$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')"
	case "$CODE" in
	'') ;;
	en | english) printf 'eng' ;;
	tr | turkish) printf 'tur' ;;
	de | deu | german) printf 'ger' ;;
	fr | fra | french) printf 'fre' ;;
	es | spanish) printf 'spa' ;;
	it | italian) printf 'ita' ;;
	pt | portuguese) printf 'por' ;;
	ru | russian) printf 'rus' ;;
	nl | nld | dutch) printf 'dut' ;;
	ar | arabic) printf 'ara' ;;
	fa | per | persian) printf 'fas' ;;
	el | ell | greek) printf 'gre' ;;
	la | latin) printf 'lat' ;;
	zh | zho | chinese) printf 'chi' ;;
	ja | japanese) printf 'jpn' ;;
	pl | polish) printf 'pol' ;;
	[a-z][a-z][a-z]) printf '%s' "$CODE" ;;
	*) return 1 ;;
	esac
}

ask() {
	printf '%s%s%s ' "$YELLOW" "$1" "$NC"
	read -r ANSWER || {
		printf '\n'
		exit 0
	}
}

ask_questions() {
	printf '%sBook search. Press Enter to skip a question.%s\n\n' "$BLUE" "$NC"
	while :; do
		ask "Title:"
		TITLE="$ANSWER"
		ask "Author:"
		AUTHOR="$ANSWER"
		[ -n "${TITLE}${AUTHOR}" ] && break
		error "Type a title or an author."
	done
	while :; do
		ask "Year:"
		YEAR="$ANSWER"
		case "$YEAR" in
		'' | [0-9][0-9][0-9][0-9]) break ;;
		esac
		error "Type a year such as 1999, or press Enter to skip."
	done
	while :; do
		ask "Language (e.g. English or en):"
		BOOK_LANG="$(lang_code "$ANSWER")" && break
		error "Unknown language. Type a name such as English or a code such as en."
	done
}

# Takes the next address; this one comes last.
next_domain() {
	LIBGEN_DOMAINS="${LIBGEN_DOMAINS#* } ${LIBGEN_DOMAIN}"
	LIBGEN_DOMAIN="${LIBGEN_DOMAINS%% *}"
}

over_vps() {
	case "$(cat /run/wireguard-exit 2>/dev/null)" in
	vps*) return 0 ;;
	esac
	return 1
}

# curl for LibGen. The nas can be on its way over the VPS for a while; LibGen must not see that
# address, so nothing is sent then.
libgen() {
	over_vps && {
		error "Mullvad is not reachable right now, and LibGen may be opened only through it."
		return 1
	}
	curl --connect-timeout 20 -A "$USERAGENT" "$@"
}

# $1: file type, $2: LibGen columns to search in
search_type() {
	libgen -fsS --max-time 60 -o "${WORK}/page.${1}" \
		-G "https://${LIBGEN_DOMAIN}/index.php" --data-urlencode "req=${REQ} ext:${1}" \
		--data "${2}&objects%5B%5D=f&topics%5B%5D=l&topics%5B%5D=f&res=25&filesuns=all&gmode=on"
}

# $1: words to search, $2: LibGen columns to search them in
# Returns 1 when LibGen cannot be reached and 2 when its page cannot be read.
search() {
	# LibGen finds nothing for the Turkish capital İ, neither "İnce Memed" nor "İstanbul".
	REQ="$(printf '%s' "$1" | sed 's/İ/I/g; s/["*:+~<>()@-]/ /g')"
	[ -n "$YEAR" ] && REQ="${REQ} year:${YEAR}"
	[ -n "$BOOK_LANG" ] && REQ="${REQ} lang:${BOOK_LANG}"
	# LibGen takes one file type per search, so it is asked for both at the same time.
	search_type epub "$2" 2>/dev/null &
	search_type pdf "$2"
	status=$?
	wait "$!" && [ "$status" -eq 0 ] || return 1
	TOTAL=0
	for type in epub pdf; do
		awk -v type="$type" "$PARSE" "${WORK}/page.${type}" > "${WORK}/parsed"
		found="$(sed -n 1p "${WORK}/parsed")"
		sed 1d "${WORK}/parsed" > "${WORK}/${type}"
		# Every LibGen result page shows its file count, even when nothing matches.
		[ "$found" = "?" ] && return 2
		[ "$found" -gt 0 ] && [ ! -s "${WORK}/${type}" ] && return 2
		TOTAL=$((TOTAL + found))
	done
	# One list, in turn an EPUB and a PDF
	paste -d '\n' "${WORK}/epub" "${WORK}/pdf" | grep . | sed 25q > "${WORK}/books"
	COUNT="$(wc -l < "${WORK}/books")"
	return 0
}

# The words of the last search as an audiobook, the most shared first
search_audiobooks() {
	printf '\n'
	info "Searching audiobooks..."
	doas "$TORRENT" search 3030 "$QUERY" > "${WORK}/parsed" || {
		error "The search for audiobooks did not work. Try again later."
		return 1
	}
	TOTAL="$(wc -l < "${WORK}/parsed")"
	[ "$TOTAL" -gt 0 ] || {
		error "No audiobook found."
		return 1
	}
	sed 25q "${WORK}/parsed" > "${WORK}/books"
	COUNT="$(wc -l < "${WORK}/books")"
	KIND="audiobook"
}

show_results() {
	printf '\n'
	LINES="$SHOW"
	[ "$KIND" = "audiobook" ] && LINES="$SHOW_AUDIO"
	awk -v cy="$YELLOW" -v cb="$BLUE" -v cw="$BOLD" -v cn="$NC" "$LINES" "${WORK}/books"
	[ "$TOTAL" -gt "$COUNT" ] 2>/dev/null &&
		printf '%sShowing %d of %d. Add more details to narrow the list.%s\n' "$BLUE" "$COUNT" "$TOTAL" "$NC"
}

# $1 without characters that cannot be in a file name, cut to 180 bytes so the
# year and ".epub" still fit
file_name() {
	printf '%s\n' "$1" | awk '{
		gsub(/\//, "-")
		gsub(/[[:cntrl:]]/, "")
		gsub(/[[:space:]]+/, " ")
		sub(/^[ .-]+/, "")
		print
	}' | cut -b 1-180 | iconv -c -f UTF-8 -t UTF-8 2>/dev/null | sed 's/[ .]*$//'
}

# Size in bytes, 0 when the file does not exist
file_size() {
	if [ -f "$1" ]; then
		wc -c < "$1" | tr -d ' '
	else
		printf '0'
	fi
}

file_md5() {
	[ -f "$1" ] && md5sum < "$1" | cut -d ' ' -f 1
}

readable() {
	case "$B_TYPE" in
	# A zip file with this entry; it shows every reader where the book starts.
	epub) grep -q 'META-INF/container.xml' "$BOOK" ;;
	*) pdfinfo "$BOOK" >/dev/null 2>&1 ;;
	esac
}

get_book() {
	ROW="$(sed -n "${1}p" "${WORK}/books")"
	OLD_IFS="$IFS"
	IFS="$SEP"
	set -f
	set -- $ROW
	set +f
	IFS="$OLD_IFS"
	B_TITLE="$1" B_AUTHOR="$2" B_YEAR="$4" B_MD5="$7" B_TYPE="$9"

	printf '\n%sDownloading:%s %s\n' "$BLUE" "$NC" "$B_TITLE"
	BOOK="${WORK}/book.${B_TYPE}"
	rm -f "$BOOK"
	failed=0
	while :; do
		before="$(file_size "$BOOK")"
		# The download link carries a key, so it is fetched again for every try.
		LINK="$(libgen -fsS --max-time 60 "https://${LIBGEN_DOMAIN}/ads.php?md5=${B_MD5}" |
			sed -n 's/.*href="\(get\.php?md5=[^"]*\)".*/\1/p' | head -n 1 | sed 's/&amp;/\&/g')"
		status=1
		if [ -n "$LINK" ]; then
			# -C - continues the part that an earlier try left behind.
			libgen -fL -C - $PROGRESS --speed-limit 1024 --speed-time 60 \
				-o "$BOOK" "https://${LIBGEN_DOMAIN}/${LINK}"
			status=$?
		fi
		# LibGen names each file by its MD5, so a match means the book is complete.
		[ "$(file_md5 "$BOOK")" = "$B_MD5" ] && break
		case "$status" in
		0)
			rm -f "$BOOK"
			error "The downloaded file is damaged. Try another number."
			return 1
			;;
		33)
			# The server cannot continue a file, so the next try starts again.
			rm -f "$BOOK"
			;;
		esac
		if [ "$(file_size "$BOOK")" -gt "$before" ]; then
			failed=0
			error "Download broke off. Continuing in ${RETRY_DELAY} seconds..."
		else
			failed=$((failed + 1))
			[ "$failed" -ge "$TRIES" ] && {
				rm -f "$BOOK"
				error "Download did not work. Try another number."
				return 1
			}
			next_domain
			error "Download failed. Trying ${LIBGEN_DOMAIN} in ${RETRY_DELAY} seconds ($((failed + 1)) of ${TRIES})..."
		fi
		sleep "$RETRY_DELAY"
	done
	readable || {
		rm -f "$BOOK"
		error "This file is not a readable $(printf '%s' "$B_TYPE" | tr '[:lower:]' '[:upper:]'). Try another number."
		return 1
	}

	case "$B_YEAR" in
	[0-9][0-9][0-9][0-9]) ;;
	*) B_YEAR="" ;;
	esac
	# Only the first author
	B_AUTHOR="$(printf '%s\n' "$B_AUTHOR" | sed 's/[[:space:]]*;.*//; s/[[:space:],]*$//')"
	NAME="$B_MD5"
	[ -n "$B_TITLE" ] && NAME="$(file_name "${B_AUTHOR:+${B_AUTHOR} - }${B_TITLE}")${B_YEAR:+ (${B_YEAR})}"
	DIR="$BOOKS_DIR"
	if [ -x "$TORRENT" ]; then
		# Audiobookshelf reads author, year and title from the folders, and its group may write there.
		umask 002
		DIR="${DIR}/$(file_name "${B_AUTHOR:-Unknown}")/$(file_name "${B_YEAR:+${B_YEAR} - }${B_TITLE:-$B_MD5}")"
	fi
	DEST="${DIR}/${NAME}.${B_TYPE}"
	i=2
	while [ -e "$DEST" ]; do
		DEST="${DIR}/${NAME} (${i}).${B_TYPE}"
		i=$((i + 1))
	done
	mkdir -p "$DIR" && cp "$BOOK" "$DEST" || {
		error "Could not save the book in ${DIR}."
		return 1
	}
	# On the nas: Audiobookshelf finds the cover inside an EPUB, but not inside a PDF.
	command -v pdf-cover >/dev/null 2>&1 && pdf-cover "$DEST"
	printf '%sSaved:%s %s\n' "$GREEN" "$NC" "$DEST"
}

get_audiobook() {
	ROW="$(sed -n "${1}p" "${WORK}/books")"
	doas "$TORRENT" add audiobooks "${ROW##*"$SEP"}" >/dev/null || {
		error "This download did not start. Try another number."
		return 1
	}
	printf '\n%sDownloading:%s %s\n' "$GREEN" "$NC" "${ROW%%"$SEP"*}"
	info "It shows up in Audiobookshelf when it is complete."
}

# Returns when a new search is wanted; quits after q or a chosen book.
choose_book() {
	while :; do
		CHOICES="Enter for a new search, q to quit:"
		[ -x "$TORRENT" ] && [ "$KIND" = "book" ] && CHOICES="a for audiobooks, ${CHOICES}"
		[ "$COUNT" -gt 0 ] && CHOICES="Number to download, ${CHOICES}"
		printf '\n%s%s%s ' "$YELLOW" "$CHOICES" "$NC"
		read -r CHOICE || {
			printf '\n'
			exit 0
		}
		case "$CHOICE" in
		'')
			printf '\n'
			return
			;;
		q | Q) exit 0 ;;
		a | A)
			if [ -x "$TORRENT" ]; then
				search_audiobooks && show_results
				continue
			fi
			;;
		*[!0-9]*) ;;
		*)
			if [ "$CHOICE" -ge 1 ] 2>/dev/null && [ "$CHOICE" -le "$COUNT" ]; then
				if [ "$KIND" = "audiobook" ]; then
					get_audiobook "$CHOICE" && exit 0
				else
					get_book "$CHOICE" && exit 0
				fi
				continue
			fi
			;;
		esac
		if [ "$COUNT" -eq 0 ]; then
			error "There is nothing to download here."
		elif [ "$COUNT" -eq 1 ]; then
			error "Type 1 to download this book."
		else
			error "Type a number from 1 to ${COUNT}."
		fi
	done
}

case "${1:-}" in
-*)
	printf '%s\n' "Usage: get_books.sh [words from the title or author]" >&2
	exit 1
	;;
esac

command -v curl >/dev/null 2>&1 || {
	error "curl is missing. Install curl first."
	exit 1
}
command -v pdfinfo >/dev/null 2>&1 || {
	error "pdfinfo is missing. Install poppler first."
	exit 1
}

USERAGENT="$(get_useragent)"

WORK="$(mktemp -d)" || exit 1
trap 'rm -rf "$WORK"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

if [ -t 2 ]; then
	PROGRESS="--progress-bar"
else
	PROGRESS="--silent --show-error"
fi

WORDS="$*"
while :; do
	if [ -n "$WORDS" ]; then
		TITLE="" AUTHOR="" YEAR="" BOOK_LANG=""
		QUERY="$WORDS"
		FIELDS="columns%5B%5D=t&columns%5B%5D=a"
		WORDS=""
	else
		ask_questions
		QUERY="${TITLE} ${AUTHOR}"
		FIELDS=""
		[ -n "$TITLE" ] && FIELDS="columns%5B%5D=t"
		[ -n "$AUTHOR" ] && FIELDS="${FIELDS:+${FIELDS}&}columns%5B%5D=a"
	fi

	printf '\n'
	info "Searching LibGen..."
	for _ in $LIBGEN_DOMAINS; do
		search "$QUERY" "$FIELDS"
		status=$?
		{ [ "$status" -eq 0 ] || over_vps; } && break
		error "No usable answer from ${LIBGEN_DOMAIN}."
		next_domain
	done
	case "$status" in
	1)
		error "Could not reach LibGen. Check your connection and try again."
		exit 1
		;;
	2)
		error "LibGen sent a page this script cannot read. The site may be down or may have changed."
		exit 1
		;;
	esac
	KIND="book"
	if [ "$COUNT" -gt 0 ]; then
		show_results
	else
		error "No book found. Try fewer words, or leave the year and language empty."
		[ -x "$TORRENT" ] || {
			printf '\n'
			continue
		}
	fi
	choose_book
done

# Helpful navigation shortcuts for SteamVR
alias cdd='cd "$(steamvr path)/bin/linuxarm64/"'
alias cdc='cd "$(steamvr configpath)"'
alias cdl='cd "$(steamvr logpath)"'
alias cds='cd "${HOME}/.steam/steam/"'

streaming()
{
	case "${1}" in
		start)
			steamvr cmd --mailboxcmd web_steam_mailbox 'toggle_voicechat?enable=true'
			steamvr cmd --mailboxcmd web_steam_mailbox 'toggle_videobroadcast?enable=true'
			;;
		stop)
			steamvr cmd --mailboxcmd web_steam_mailbox 'toggle_videobroadcast?enable=false'
			steamvr cmd --mailboxcmd web_steam_mailbox 'toggle_voicechat?enable=false'
			;;
		restart)
			streaming stop
			streaming start
			;;
		*)
			echo "Usage: streaming [stop/start/restart]" >&2
			return 1
			;;
	esac
}
export -f streaming
complete -W "start stop restart" streaming

video_capture()
{
	# Parse arguments
	local TIMESTAMP="true"
	local OUTPUT_FILENAME="${HOME}/video_captures/video_capture-$(date "+%Y-%m-%d-%H-%M-%S").mp4"
	while [[ $# -gt 0 ]]; do
		case "$1" in
			--help)
				echo "Usage: $0 [--no-timestamp] [/path/to/output.mp4]"
				return 0
				;;
			--no-timestamp)
				TIMESTAMP="false"
				shift
				;;
			*)
				OUTPUT_FILENAME="$1"
				shift
				;;
		esac
	done

	# Make directory to store video capture into
	mkdir -p "$(dirname "${OUTPUT_FILENAME}")"
	chown $(id -u steamos):$(id -g steamos) "$(dirname "${OUTPUT_FILENAME}")"

	# Use ffmpeg to capture video and audio output
	echo "Capturing to ${OUTPUT_FILENAME}, use CTRL-C to stop..."

	DEFAULT_SINK=$(pactl info | grep 'Default Sink' | tr -d ' ' | cut -f 2 -d ':')

	FFMPEG_AUDIO_ARGS=(
		# Use pulse
		-f pulse
		# Read from our output monitor device
		-i "${DEFAULT_SINK}.monitor"
	)

	FFMPEG_VIDEO_ARGS=(
		# Use v4l2
		-f v4l2
		# Read from our special SteamVR loopback device
		-i /dev/video99
		# Use H264
		-c:v libx264 -preset ultrafast -pix_fmt yuv420p
		# Medium-ish quality
		-b:a 128k
		# Quiet, do what I say
		-loglevel error -hide_banner -y
	)

	if [[ "$TIMESTAMP" == "true" ]]; then
		# Add a video filter to insert a timestamp
		FFMPEG_VIDEO_ARGS+=(
			-vf drawtext=text='%{pts\\:hms}':fontcolor=white:fontsize=24:x=10:y=10
		)
	fi

	# Here we're just hoping to remove some blank frames at the start of the video 'most of the time', and trust that it actually starts
	timeout 1 ffmpeg -f v4l2 -i /dev/video99 -frames:v 4 -f null - -v error 2>/dev/null

	# Do the actual capture
	ffmpeg "${FFMPEG_AUDIO_ARGS[@]}" "${FFMPEG_VIDEO_ARGS[@]}" "${OUTPUT_FILENAME}"
}

screenshot()
{
	local OUTPUT_FILENAME="${1:-${HOME}/screenshots/screenshot-$(date "+%Y-%m-%d-%H-%M-%S").png}"
	local VRCMD="$(cdd && pwd)/run_vrcmd.sh"

	# Make directory to store video capture into
	mkdir -p "$(dirname "${OUTPUT_FILENAME}")"

	# Use ffmpeg to capture video and audio output
	echo "Capturing to ${OUTPUT_FILENAME}..."

	# VRCMD is async, wait for frames:
	# Even when recording is disabled, the video device outputs roughly 2 blank frames a second
	# Wait for 5 frames over a second, accounting for the async delay should be enough to confirm video has started
	# Not 100% reliable, it'll still capture a blank on occasion or declare that the video isn't active..
	if timeout 1 ffmpeg -f v4l2 -i /dev/video99 -frames:v 4 -f null - -v error 2>/dev/null; then
		# get our screenshot
		ffmpeg -f v4l2 -i /dev/video99 -frames:v 1 -q:v 1 -loglevel error -hide_banner -y "${OUTPUT_FILENAME}"
	else
		echo "Could not detect video."
	fi
}


# Lepton: `lepton`, `lepton11` and `lepton14` run the Lepton compat tool
# installed through Steam, from whichever Steam library holds it (internal
# storage, SD card, ...). `lepton` uses Lepton 11, or the only installed
# version, and warns when several are installed. `cdf`, `cdf11` and `cdf14`
# cd into the same directory.

# Version -> Steam app ID (see lepton-depot); the install directory comes
# from that app's appmanifest
declare -gA _LEPTON_APP_IDS=(
    [11]=3029110
    [14]=5181730
)
_LEPTON_DEFAULT_VERSION=11

# Print the unescaped value of every `"$1" "value"` line in the VDF files $2...
_lepton_vdf_values()
{
    local key="$1"
    shift
    sed -nE 's/\\"/"/g; s/\\\\/\\/g; s/^[[:space:]]*"'"${key}"'"[[:space:]]+"(.*)"[[:space:]]*$/\1/p' "$@" 2>/dev/null
}

# Fill the caller's _libs with every mounted Steam library, in Steam's order,
# and _missing with libraries Steam knows about that aren't there right now
# (e.g. an ejected SD card).
_lepton_collect_libraries()
{
    local path
    while IFS= read -r path; do
        if [[ -d "${path}/steamapps" ]]; then
            _libs+=("${path}")
        else
            _missing+=("${path}")
        fi
    done < <(_lepton_vdf_values path "${HOME}/.steam/steam/steamapps/libraryfolders.vdf")
}

# Print the install dir of Lepton version $1 found in the caller's _libs,
# going by the "installdir" in its appmanifest
_lepton_find_install()
{
    local lib dir
    for lib in "${_libs[@]}"; do
        while IFS= read -r dir; do
            dir="${lib}/steamapps/common/${dir}"
            [[ -f "${dir}/lepton" ]] && { printf '%s\n' "${dir}"; return 0; }
        done < <(_lepton_vdf_values installdir "${lib}/steamapps/appmanifest_${_LEPTON_APP_IDS[$1]}.acf")
    done
    return 1
}

# Print the install dir of Lepton version $1 (empty: the default one)
_lepton_dir()
{
    local version="$1" name="lepton$1" hint v
    local -a _libs=() _missing=() installed=()
    _lepton_collect_libraries

    hint="searched: ${_libs[*]:-(no Steam libraries found)}"
    if (( ${#_missing[@]} )); then
        hint+="; not mounted: ${_missing[*]}"
    fi

    if [[ -n "${version}" ]]; then
        _lepton_find_install "${version}" && return 0
        echo "${name}: Lepton ${version} (app ${_LEPTON_APP_IDS[${version}]}) is not installed in any Steam library (${hint})" >&2
        return 1
    fi

    for v in $(printf '%s\n' "${!_LEPTON_APP_IDS[@]}" | sort -n); do
        if _lepton_find_install "${v}" >/dev/null; then
            installed+=("${v}")
        fi
    done
    if (( ! ${#installed[@]} )); then
        echo "${name}: Lepton is not installed in any Steam library, install 'Lepton 11' or 'Lepton 14' from Steam (${hint})" >&2
        return 1
    fi

    version="${installed[0]}"
    for v in "${installed[@]}"; do
        [[ "${v}" != "${_LEPTON_DEFAULT_VERSION}" ]] || version="${v}"
    done
    _lepton_find_install "${version}"
}

_lepton_run()
{
    local dir
    dir="$(_lepton_dir "$1")" || return 1
    shift
    if [[ ! -x "${dir}/lepton" ]]; then
        echo "lepton: ${dir}/lepton is not executable (is its drive or SD card mounted noexec?)" >&2
        return 1
    fi
    "${dir}/lepton" "$@"
}

_lepton_cd()
{
    local dir
    dir="$(_lepton_dir "$1")" && cd "${dir}"
}

# Reuse the completions shipped with the Lepton install the command resolves
# to, without letting them define their own `lepton`/`cdf` aliases.
_lepton_wrapper_completions()
{
    local dir version=""
    [[ "$1" =~ ^lepton([0-9]+)$ ]] && version="${BASH_REMATCH[1]}"
    dir="$(_lepton_dir "${version}" 2>/dev/null)" || return 0
    [[ -f "${dir}/liblepton/completions.sh" ]] || return 0

    if [[ "${_LEPTON_COMPLETIONS_DIR:-}" != "${dir}" ]] || ! declare -F _lepton_completions >/dev/null; then
        # Functions shadow builtins: swallow the alias/complete calls in there
        alias() { :; }
        complete() { :; }
        source "${dir}/liblepton/completions.sh"
        unset -f alias complete
        _LEPTON_COMPLETIONS_DIR="${dir}"
    fi

    _lepton_completions "$@"
}

alias lepton='_lepton_run ""'
alias cdf='_lepton_cd ""'
for _version in "${!_LEPTON_APP_IDS[@]}"; do
    alias "lepton${_version}=_lepton_run ${_version}"
    alias "cdf${_version}=_lepton_cd ${_version}"
    complete -F _lepton_wrapper_completions "lepton${_version}"
done
complete -F _lepton_wrapper_completions lepton
unset _version

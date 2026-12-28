#!/usr/bin/env sh

LOBSTER_VERSION="5.1.2"

### Help Function ###
usage() {
    printf "
  Usage: %s [options] [query]
  If a query is provided, it will be used to search for a Movie/TV Show (or Anime with -a/--anime)

  Options:
    -a, --anime
      Search and watch anime with switchable sub and dub audio
    -c, --continue
      Continue watching from current history
    --clear-history, --delete-history
      Clear saved viewing history
    -d, --download [path]
      Downloads movie or episode that is selected (if no path is provided, it defaults to the current directory)
    --discord, --discord-presence, --rpc, --presence
      Enables discord rich presence (beta feature, but should work fine on Linux)
    --dub
      Select English dub audio for anime (implies --anime unless another provider is set)
    -e, --edit
      Edit config file using an editor defined with lobster_editor in the config (\$EDITOR by default)
    -h, --help
      Show this help message and exit
    -i, --image-preview
      Shows image previews during media selection (requires chafa, you can optionally use ueberzugpp)
    -j, --json
      Outputs the json containing video links, subtitle links, referrers etc. to stdout
    -l, --language [language]
      Specify the subtitle language (if no language is provided, it defaults to english)
    --rofi, --external-menu
      Use rofi instead of fzf
    -n, --no-subs
      Disable subtitles
    -p, --provider
      Select a catalog or stream provider (default: auto; use anime or miruro for anime)
    -q, --quality
      Prefer a video height when the source offers quality choices
    -r, --recent [movies|tv|anime]
      Lets you select from the most recent movies, tv shows, or anime (defaults to movies, or anime with --anime)
    -s, --syncplay
      Use Syncplay to watch with friends
    --sub
      Select Japanese audio with subtitles for anime (default)
    -t, --trending
      Lets you select from the most popular movies, shows, or anime
    -u, -U, --update
      Update the script
    -v, -V, --version
      Show the version of the script
    -x, --debug
      Write a debug trace to the temporary file printed on stderr

  Note:
    All arguments can be specified in the config file as well.
    If an argument is specified in both the config file and the command line, the command line argument will be used.

  Some example usages:
    ${0##*/} -i a silent voice --rofi
    ${0##*/} -l spanish -q 720 fight club -i -d
    ${0##*/} -l spanish blade runner --json
    ${0##*/} --anime --dub cowboy bebop

" "${0##*/}"
}

if [ "$#" -eq 1 ]; then
    case $1 in
        -h | --help)
            usage
            exit 0
            ;;
        -v | -V | --version)
            printf 'Lobster Version: %s\n' "$LOBSTER_VERSION"
            exit 0
            ;;
        *) : ;;
    esac
fi

### General Variables ###
script_dir=$(CDPATH='' cd -P -- "$(dirname -- "$0")" && pwd) || exit 1
config_file="${XDG_CONFIG_HOME:-$HOME/.config}/lobster/lobster_config.sh"
lobster_editor=${VISUAL:-${EDITOR:-}}
tmp_dir=$(mktemp -d "${TMPDIR:-/tmp}/lobster.XXXXXXXX") || exit 1
images_cache_dir="${XDG_CACHE_HOME:-$HOME/.cache}/lobster-images" # persistent across runs (optimization review #8)
partial_dir=''
presence_pid=''
previous_media_id=''
previous_episode=''
origin=''
audio_file=''
anime_mode_explicit='false'
explicit_subs_language='false'
explicit_provider='false'
interactive_catalog='false'
anime_single_track='false'
switch_target=''
switch_label=''
LOBSTER_UEBERZUG_SOCKET=''
STATE=""

# Constants
nl='
' # Literal newline for use in pattern matching
# These are not arbitrary, but determined by rofi kb-custom-1 and kb-custom-2 exit codes
BACK_CODE=10
FORWARD_CODE=11
API_URL="https://dec.eatmynerds.live"
API_FALLBACK_URL="https://decrypt.broggl.farm"

### Notifications ###
command -v notify-send >/dev/null 2>&1 && notify="true" || notify="false" # check if notify-send is installed
# send_notification [message] [timeout] [icon] [title]
send_notification() {
    [ "$json_output" = "true" ] && return 0
    if [ "$use_external_menu" = "false" ] || [ -z "$use_external_menu" ]; then
        [ -z "$4" ] && printf "\33[2K\r\033[1;34m%s\n\033[0m" "$1" && return
        [ -n "$4" ] && printf "\33[2K\r\033[1;34m%s - %s\n\033[0m" "$1" "$4" && return
    fi
    [ -z "$2" ] && timeout=3000 || timeout="$2" # default timeout is 3 seconds
    if [ "$notify" = "true" ]; then
        [ -z "$3" ] && notify-send "$1" "$4" -t "$timeout" -h string:x-dunst-stack-tag:vol # the -h string:x-dunst-stack-tag:vol is used for overriding previous notifications
        [ -n "$3" ] && notify-send "$1" "$4" -t "$timeout" -i "$3" -h string:x-dunst-stack-tag:vol
    fi
}

### HTML Decoding ###
command -v "hxunent" >/dev/null 2>&1 && hxunent="hxunent" || hxunent="cat" # use hxunent if installed, else do nothing

sed='sed'
ueberzugpp_tmp_dir=${TMPDIR:-/tmp}
case "$(uname -s)" in
    Darwin) sed=gsed ;;
    *) : ;;
esac

cleanup() {
    [ -z "$presence_pid" ] || kill "$presence_pid" 2>/dev/null
    if [ -n "$partial_dir" ]; then
        rm -f "$partial_dir/video.mkv"
        rmdir "$partial_dir" 2>/dev/null || :
    fi
    [ -z "$LOBSTER_UEBERZUG_SOCKET" ] || ueberzugpp cmd -s "$LOBSTER_UEBERZUG_SOCKET" -a exit 2>/dev/null
    [ "$remove_tmp_lobster" = "false" ] || rm -rf "$tmp_dir"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

### Dependencies Check ###
dep_ch() {
    for dep; do
        if ! command -v "$dep" >/dev/null; then
            printf 'lobster: %s is required for this operation.\n' "$dep" >&2
            exit 1
        fi
    done
}

### Default Configuration ###
# this function is ran after the user's config file is "checked" (source'd)
configuration() {
    [ -n "$XDG_CONFIG_HOME" ] && config_dir="$XDG_CONFIG_HOME/lobster" || config_dir="$HOME/.config/lobster"
    [ -n "$XDG_DATA_HOME" ] && data_dir="$XDG_DATA_HOME/lobster" || data_dir="$HOME/.local/share/lobster"
    [ ! -d "$config_dir" ] && mkdir -p "$config_dir"
    [ ! -d "$data_dir" ] && mkdir -p "$data_dir"
    #shellcheck disable=1090
    [ -f "$config_file" ] && . "${config_file}" # source the user's config file
    [ -z "$base" ] && base="flixhq.to"
    # Optional backup mirror, tried when $base fails (see #317). Must serve
    # the same FlixHQ endpoints (/search/<query>, /ajax/v2/...).
    [ -z "$base_fallback" ] && base_fallback=""
    [ -z "$player" ] && player="mpv"
    [ -z "$download_dir" ] && download_dir="$PWD"
    [ -z "$provider" ] && provider="auto"
    [ -z "$subs_language" ] && subs_language="english"
    [ -n "$histfile" ] || histfile="$data_dir/lobster_history.txt"
    [ -z "$history" ] && history=false
    [ -z "$use_external_menu" ] && use_external_menu="false"
    [ -z "$image_preview" ] && image_preview="false"
    [ -z "$high_quality_image_preview" ] && high_quality_image_preview="false"
    [ -z "$debug" ] && debug="false"
    [ -z "$preview_window_size" ] && preview_window_size=right:60%:wrap
    if [ -z "$use_ueberzugpp" ]; then
        use_ueberzugpp="false"
    elif [ "$use_ueberzugpp" = "true" ]; then
        [ -z "$ueberzug_x" ] && ueberzug_x=10
        [ -z "$ueberzug_y" ] && ueberzug_y=3
        [ -z "$ueberzug_max_width" ] && ueberzug_max_width=$(($(tput lines) / 2))
        [ -z "$ueberzug_max_height" ] && ueberzug_max_height=$(($(tput lines) / 2))
    fi
    [ -z "$remove_tmp_lobster" ] && remove_tmp_lobster="true"
    [ -z "$json_output" ] && json_output="false"
    [ -z "$discord_presence" ] && discord_presence="false"
    [ -z "$anime" ] && anime="false"
    [ -z "$anime_mode" ] && anime_mode="sub"
}

{
    ### Launchers stuff (rofi, fzf, etc.) ###
    # fzf --expect writes the key on its own line. Native Windows fzf
    # uses CRLF. Preserve the exit status while normalizing the selection.
    fzf_pick() {
        picked=$(fzf --bind shift-right:accept --expect=shift-left --cycle --reverse "$@")
        status=$?
        [ "$status" -eq 0 ] || return "$status"
        picked=$(printf '%s' "$picked" | tr -d '\r')
        case $picked in
            shift-left"$nl"*)
                printf '%s\n' "${picked#*"$nl"}"
                return "$BACK_CODE"
                ;;
            shift-left) return "$BACK_CODE" ;;
            "$nl"*) picked=${picked#"$nl"} ;;
            *) : ;; # Non-interactive fzf filters return just the selected row.
        esac
        printf '%s\n' "${picked%%"$nl"*}"
    }
    launcher() {
        case "$use_external_menu" in
            "true")
                prompt=$1
                columns=$2
                set -- -kb-mode-next "" -kb-mode-previous "" -kb-custom-1 Shift+Left -kb-custom-2 Shift+Right -sort -dmenu -i -p "" -mesg "$prompt"
                [ -z "$columns" ] || set -- "$@" -display-columns "$columns"
                rofi "$@"
                rc=$?
                ;;
            *)
                prompt=$1
                columns=$2
                set -- --prompt "$prompt"
                [ -z "$columns" ] || set -- "$@" --with-nth "$columns" -d '\t'
                fzf_pick "$@"
                rc=$?
                ;;
        esac
        return "$rc"
    }
    is_anime_media() {
        case "$media_id" in
            mr-*) return 0 ;;
            *) return 1 ;;
        esac
    }
    anime_track_label() {
        case "$1" in
            dub) printf '%s\n' 'Dub' ;;
            *) printf '%s\n' 'Sub' ;;
        esac
    }
    ### User Prompts ###
    prompt_to_continue() {
        if is_anime_media; then
            if [ "$season_id" = "dub" ]; then
                switch_target="sub"
                switch_label="Switch to Sub"
            else
                switch_target="dub"
                switch_label="Switch to Dub"
            fi
            can_switch="false"
            if [ "$media_type" = "movie" ]; then
                switch_tracks=$(season_rows 2>/dev/null)
                if printf '%s\n' "$switch_tracks" | awk -F '\t' -v t="$switch_target" '$2 == t {found=1} END {exit !found}'; then
                    can_switch="true"
                fi
            else
                switch_eps=$(source_tool episodes "$media_id" "$switch_target" 2>/dev/null)
                if printf '%s\n' "$switch_eps" | awk -F '\t' -v id="$data_id" '$2 == id {found=1} END {exit !found}'; then
                    can_switch="true"
                fi
            fi
            if [ "$media_type" = "tv" ]; then
                if [ "$can_switch" = "true" ]; then
                    menu_items="Next episode${nl}Replay episode${nl}${switch_label}${nl}Select episode${nl}Search${nl}Exit"
                else
                    menu_items="Next episode${nl}Replay episode${nl}Select episode${nl}Search${nl}Exit"
                fi
            else
                if [ "$can_switch" = "true" ]; then
                    menu_items="${switch_label}${nl}Replay${nl}Search${nl}Exit"
                else
                    menu_items="Replay${nl}Search${nl}Exit"
                fi
            fi
            continue_choice=$(printf '%s\n' "$menu_items" | launcher "Select (${season_title}): ")
        elif [ "$media_type" = "tv" ]; then
            continue_choice=$(printf "Next episode\nReplay episode\nExit\nSearch" | launcher "Select: ")
        else
            continue_choice=$(printf "Exit\nSearch" | launcher "Select: ")
        fi
        rc=$?
        [ "$rc" -eq "$BACK_CODE" ] && exit 0
    }

    ### Searching/Selecting ###
    get_input() {
        search_prompt="Search Movie/TV Show"
        if [ "$anime" = "true" ] || [ "$provider" = "anime" ] || [ "$provider" = "miruro" ]; then
            search_prompt="Search Anime"
        fi
        if [ "$use_external_menu" = "false" ]; then
            printf "%s: " "$search_prompt" >&2 && read -r query
        else
            if [ -n "$rofi_prompt_config" ]; then
                query=$(printf "" | rofi -kb-mode-next "" -kb-mode-previous "" -kb-custom-1 Shift+Left -theme "$rofi_prompt_config" -sort -dmenu -i -width 1500 -p "" -mesg "$search_prompt")
            else
                query=$(printf "" | launcher "$search_prompt")
            fi
        fi
        rc=$?
        # rofi return exit code 1 when user submits custom text, so check >1 for exit
        [ "$rc" -gt 1 ] && exit 0
        query=$(printf '%s' "$query" | tr -d '\r')
        if [ -z "$query" ]; then
            send_notification "Error" "1000" "" "No query provided"
            exit 1
        fi
    }
    source_tool() {
        operation=$1
        shift
        "$lobster_python" "$script_dir/lobster_sources.py" "$operation" "$tmp_dir" "$@"
    }
    # Fetch a path from $base, falling back to $base_fallback (#317).
    # The working host is remembered in $tmp_dir/base_host so later ajax
    # calls go straight to the mirror that answered (sticky fallback,
    # optimization review #5); needed because callers run in subshells.
    fetch_base() {
        _fetch_path=$1
        _fetch_hosts=""
        if [ -s "$tmp_dir/base_host" ]; then
            _fetch_hosts=$(cat "$tmp_dir/base_host")
        fi
        for _fetch_host in "$base" "$base_fallback"; do
            [ -n "$_fetch_host" ] || continue
            case " $_fetch_hosts " in *" $_fetch_host "*) ;; *) _fetch_hosts="$_fetch_hosts $_fetch_host" ;; esac
        done
        for _fetch_host in $_fetch_hosts; do
            if curl -qfsSL --compressed --connect-timeout 5 --max-time 16 \
                -o "$tmp_dir/fetch.out" "https://$_fetch_host/$_fetch_path" 2>/dev/null; then
                printf '%s' "$_fetch_host" >"$tmp_dir/base_host"
                cat "$tmp_dir/fetch.out"
                return 0
            fi
        done
        printf 'lobster: could not reach %s (tried:%s). The mirror may be down; set base/base_fallback in %s\n' \
            "$base" "$_fetch_hosts" "$config_file" >&2
        return 1
    }
    legacy_search() {
        response=$(fetch_base "search/$1" | $sed ':a;N;$!ba;s/\n//g;s/class="flw-item"/\n/g' |
            $sed -nE "s@.*img data-src=\"([^\"]*)\".*<a href=\"/((tv|movie)/watch-[^\"]*-([0-9]*))\".*title=\"([^\"]*)\".*class=\"fdi-item\">([^<]*)</span>.*@\1\t\4\t\3\t\5 [\6]\t\2@p" | $hxunent)
    }
    search() {
        case "$provider" in
            vidcloud | upcloud)
                slug=$(source_tool slug "$1") || exit 1
                legacy_search "$slug"
                [ -n "$response" ] || {
                    printf '%s\n' 'Legacy catalog unavailable or empty. Try --provider auto.' >&2
                    exit 1
                }
                ;;
            *) response=$(source_tool catalog "$provider" search "$1" "$anime_mode") || exit 1 ;;
        esac
    }
    choose_search() {
        if [ -z "$response" ]; then
            if [ -z "$query" ] && [ "$interactive_catalog" = "true" ]; then
                category=$(printf "Movies & TV\nAnime\n" | launcher "Choose a category: ")
                rc=$?
                if [ "$rc" -eq "$BACK_CODE" ] || { [ "$rc" -ne 0 ] && [ "$rc" -ne "$FORWARD_CODE" ]; }; then
                    exit 0
                fi
                case "$category" in
                    Anime)
                        anime="true"
                        provider="anime"
                        ;;
                    "Movies & TV")
                        anime="false"
                        provider="auto"
                        ;;
                    *) exit 0 ;;
                esac
            fi
            [ -z "$query" ] && get_input
            search "$query"
            [ -z "$response" ] && exit 1
        fi
        STATE="MEDIA"
    }
    choose_media() {
        media_prompt="Choose a movie or TV show: "
        if [ "$anime" = "true" ] || [ "$provider" = "anime" ] || [ "$provider" = "miruro" ]; then
            media_prompt="Choose an anime: "
        fi
        if [ "$image_preview" = "true" ]; then
            if [ "$use_external_menu" = false ] && [ "$use_ueberzugpp" = true ]; then dep_ch ueberzugpp; fi
            maybe_download_thumbnails "$response"
            select_desktop_entry ""
            rc=$?
            choice=$(printf '%s\n' "$response" | awk -F '\t' -v id="$media_id" -v type="$media_type" '$2==id && $3==type {print; exit}')
        else
            choice=$(printf '%s\n' "$response" | launcher "$media_prompt" "4")
            rc=$?
        fi
        image_link=$(printf '%s' "$choice" | cut -f1)
        media_id=$(printf '%s' "$choice" | cut -f2)
        media_type=$(printf '%s' "$choice" | cut -f3)
        label=$(printf '%s' "$choice" | cut -f4)
        title=${label% \[*\]}
        api_media_id=$(printf '%s' "$choice" | cut -f5)

        # Check if back button pressed
        if [ "$rc" -eq "$BACK_CODE" ]; then
            STATE="SEARCH"
            response=""
            query=""
            choice=""
            previous_media_id=''
            previous_episode=''
            resume_from=''
            return 0
        # Don't exit on rc="$FORWARD_CODE", it means rofi kb-custom-2 was pressed
        elif [ "$rc" -ne 0 ] && [ "$rc" -ne "$FORWARD_CODE" ]; then
            exit 0
        fi

        if is_anime_media; then
            anime_single_track="false"
            if [ "$anime_mode_explicit" = "true" ]; then
                seasons=$(season_rows) || exit 1
                track_count=$(printf '%s\n' "$seasons" | awk 'NF {n++} END {print n + 0}')
                [ "$track_count" -le 1 ] && anime_single_track="true"
                matched_track=$(printf '%s\n' "$seasons" | awk -F '\t' -v mode="$anime_mode" '$2 == mode {print; exit}')
                if [ -n "$matched_track" ]; then
                    season_id="$anime_mode"
                    season_title=$(anime_track_label "$season_id")
                else
                    requested_label=$(anime_track_label "$anime_mode")
                    if [ "$json_output" = "true" ] || [ "$download" = "true" ]; then
                        printf 'Lobster: %s is not available in %s.\n' "$title" "$requested_label" >&2
                        exit 1
                    fi
                    fallback_id=$(printf '%s\n' "$seasons" | head -n 1 | cut -f2)
                    fallback_label=$(anime_track_label "$fallback_id")
                    fallback_choice=$(printf 'Watch in %s\nBack\nExit\n' "$fallback_label" | launcher "$title is not available in $requested_label: ")
                    rc=$?
                    if [ "$rc" -eq "$BACK_CODE" ] || [ "$fallback_choice" = "Back" ]; then
                        STATE="MEDIA"
                        return 0
                    fi
                    if [ "$fallback_choice" != "Watch in $fallback_label" ]; then
                        exit 0
                    fi
                    season_id="$fallback_id"
                    season_title="$fallback_label"
                fi
                if [ "$media_type" = "tv" ]; then
                    STATE="EPISODE"
                else
                    data_id="1"
                    episode_id="1"
                    episode_title="$title"
                    api_media_id="$season_id"
                    keep_running="true"
                    STATE="PLAY"
                fi
            else
                STATE="SEASON"
            fi
        elif [ "$media_type" = "tv" ]; then
            STATE="SEASON"
        else
            keep_running="true"
            STATE="PLAY"
        fi
    }
    season_rows() {
        case "$media_id" in
            mr-*) source_tool seasons "$media_id" "$anime_mode" ;;
            tt* | ia-*) source_tool seasons "$media_id" "" ;;
            *) fetch_base "ajax/v2/tv/seasons/$media_id" |
                $sed -nE 's@.*href=".*-([0-9]*)">(.*)</a>@\2\t\1@p' ;;
        esac
    }
    episode_rows() {
        case "$media_id" in
            mr-* | tt* | ia-*) source_tool episodes "$media_id" "$season_id" ;;
            *) fetch_base "ajax/v2/season/episodes/$season_id" |
                $sed ':a;N;$!ba;s/\n//g;s/class="nav-item"/\n/g' |
                $sed -nE 's@.*data-id="([0-9]*)".*title="([^"]*)">.*@\2\t\1@p' | $hxunent ;;
        esac
    }
    choose_season() {
        seasons=$(season_rows) || exit 1
        [ -n "$seasons" ] || {
            printf '%s\n' 'No seasons available.' >&2
            exit 1
        }
        if is_anime_media; then
            track_count=$(printf '%s\n' "$seasons" | awk 'NF {n++} END {print n + 0}')
            if [ "$track_count" -eq 1 ]; then
                anime_single_track="true"
                season_line=$(printf '%s\n' "$seasons" | head -n 1)
            else
                anime_single_track="false"
                season_line=$(printf '%s\n' "$seasons" | launcher "Select audio (Sub/Dub)${previous_episode:+ ($previous_episode)}: " "1")
                rc=$?
                if [ "$rc" -eq "$BACK_CODE" ]; then
                    if [ -n "$response" ]; then
                        STATE=MEDIA
                    else
                        STATE=SEARCH
                    fi
                    return
                fi
                if [ "$rc" -ne 0 ] && [ "$rc" -ne "$FORWARD_CODE" ]; then exit 0; fi
            fi
            [ -n "$season_line" ] || exit 1
            season_id=$(printf '%s' "$season_line" | cut -f2)
            season_title=$(anime_track_label "$season_id")
            if [ "$media_type" = "movie" ]; then
                data_id="1"
                episode_id="1"
                episode_title="$title"
                api_media_id="$season_id"
                keep_running="true"
                STATE=PLAY
            else
                STATE=EPISODE
            fi
            return
        fi
        season_line=$(printf '%s\n' "$seasons" | launcher "Select a season${previous_episode:+ ($previous_episode)}: " "1")
        rc=$?
        if [ "$rc" -eq "$BACK_CODE" ]; then
            STATE=MEDIA
            return
        fi
        if [ "$rc" -ne 0 ] && [ "$rc" -ne "$FORWARD_CODE" ]; then exit 0; fi
        [ -n "$season_line" ] || exit 1
        season_title=$(printf '%s' "$season_line" | cut -f1)
        season_id=$(printf '%s' "$season_line" | cut -f2)
        STATE=EPISODE
    }
    choose_episode() {
        episodes=$(episode_rows) || exit 1
        [ -n "$episodes" ] || {
            printf '%s\n' 'No episodes available.' >&2
            exit 1
        }
        ep_line=$(printf '%s\n' "$episodes" | launcher "Select an episode${previous_episode:+ ($previous_episode)}: " "1")
        rc=$?
        if [ "$rc" -eq "$BACK_CODE" ]; then
            if is_anime_media && [ "$anime_single_track" = "true" ]; then
                if [ -n "$response" ]; then
                    STATE=MEDIA
                else
                    STATE=SEARCH
                fi
            else
                STATE=SEASON
            fi
            return
        fi
        if [ "$rc" -ne 0 ] && [ "$rc" -ne "$FORWARD_CODE" ]; then exit 0; fi
        [ -n "$ep_line" ] || exit 1
        episode_title=$(printf '%s' "$ep_line" | cut -f1)
        data_id=$(printf '%s' "$ep_line" | cut -f2)
        episode_id=$data_id
        keep_running=true
        STATE=PLAY
    }
    next_episode_exists() {
        episodes=$(episode_rows) || exit 1
        next_episode=$(printf '%s\n' "$episodes" | awk -F '\t' -v id="$data_id" 'found {print; exit} $2 == id {found=1}')
        [ -z "$next_episode" ] || return 0
        if is_anime_media; then
            return 0
        fi
        seasons=$(season_rows) || exit 1
        following=$(printf '%s\n' "$seasons" | awk -F '\t' -v id="$season_id" 'found {print; exit} $2 == id {found=1}')
        [ -n "$following" ] || return 0
        season_title=$(printf '%s' "$following" | cut -f1)
        season_id=$(printf '%s' "$following" | cut -f2)
        episodes=$(episode_rows) || exit 1
        next_episode=$(printf '%s\n' "$episodes" | head -n 1)
    }

    ### Image Preview ###
    poster_path_for_media() {
        poster_id=$(printf '%s' "$3" | tr -c 'a-zA-Z0-9_-' '_')
        printf '%s/%s-%s.jpg\n' "$images_cache_dir" "$2" "$poster_id"
    }
    maybe_download_thumbnails() {
        mkdir -p "$images_cache_dir" || exit 1
        tab=$(printf '\t')
        count=0
        while IFS="$tab" read -r cover_url id type title _; do
            case "$cover_url" in
                https://* | http://*) ;;
                *) continue ;;
            esac
            poster_path=$(poster_path_for_media "$title" "$type" "$id")
            [ -s "$poster_path" ] && continue
            curl -fsSL --connect-timeout 4 --max-time 12 --output "$poster_path" -- "$cover_url" 2>/dev/null &
            count=$((count + 1))
            if [ "$count" -eq 8 ]; then
                wait
                count=0
            fi
        done <<EOF
$1
EOF
        wait
    }
    # defaults to chafa
    image_preview_fzf() {
        preview_input=$(
            printf "%s\n" "$response" |
                while IFS="$(printf '\t')" read -r cover_url id type title _; do
                    [ -z "$cover_url" ] && continue
                    poster_path=$(poster_path_for_media "$title" "$type" "$id")
                    printf "%s\t%s (%s)\t%s\t%s\t%s\n" \
                        "$poster_path" \
                        "$title" "$type" "$id" "$type" "$title"
                done
        )

        if [ "$use_ueberzugpp" = "true" ]; then
            UB_PID_FILE="$tmp_dir/ueberzug.pid"
            if [ -z "$ueberzug_output" ]; then
                ueberzugpp layer --no-stdin --silent --use-escape-codes --pid-file "$UB_PID_FILE"
            else
                ueberzugpp layer -o "$ueberzug_output" --no-stdin --silent --use-escape-codes --pid-file "$UB_PID_FILE"
            fi
            UB_PID="$(cat "$UB_PID_FILE")"
            LOBSTER_UEBERZUG_SOCKET="$ueberzugpp_tmp_dir/ueberzugpp-$UB_PID.socket"
            choice=$(printf '%s\n' "$preview_input" | fzf_pick -i -q "$1" --preview-window="$preview_window_size" --preview="ueberzugpp cmd -s $LOBSTER_UEBERZUG_SOCKET -i fzfpreview -a add -x $ueberzug_x -y $ueberzug_y --max-width $ueberzug_max_width --max-height $ueberzug_max_height -f {1}" --with-nth 2 -d "$(printf '\t')")
            rc=$?
            ueberzugpp cmd -s "$LOBSTER_UEBERZUG_SOCKET" -a exit
        else
            dep_ch "chafa" || true
            [ "${TERM_PROGRAM:-}" = "vscode" ] && fmt="--margin-bottom 8"
            dim="-s ${chafa_dims:-40x30}"
            if [ "$high_quality_image_preview" = "true" ]; then
                chafa_cmd="chafa --animate off $fmt $dim"
            else
                chafa_cmd="chafa --format symbols --polite on --animate off $fmt $dim"
            fi
            choice=$(printf '%s\n' "$preview_input" | fzf_pick -i -q "$1" \
                --preview-window="$preview_window_size" --preview="$chafa_cmd {1}" \
                --with-nth 2 -d "$(printf '\t')")
            rc=$?
        fi
        return "$rc"
    }
    select_desktop_entry() {
        if [ "$use_external_menu" = "true" ]; then
            # Rofi's icon field is separate from the display text. Request the
            # zero-based row index so titles and source IDs can be arbitrary.
            set -- -dmenu -i -show-icons -format i -p "Choose a title" -kb-mode-next "" -kb-mode-previous "" -kb-custom-1 Shift+Left -kb-custom-2 Shift+Right
            [ -z "$image_config_path" ] || set -- "$@" -theme "$image_config_path"
            index=$(
                while IFS="$(printf '\t')" read -r _ id type title _; do
                    poster=$(poster_path_for_media "$title" "$type" "$id")
                    printf '%s (%s)\000icon\037%s\n' "$title" "$type" "$poster"
                done <<EOF | rofi "$@"
$response
EOF
            )
            rc=$?
            if [ "$rc" -eq "$BACK_CODE" ]; then return "$rc"; fi
            if [ "$rc" -ne 0 ] && [ "$rc" -ne "$FORWARD_CODE" ]; then exit 0; fi
            case "$index" in '' | *[!0-9]*) exit 0 ;; *) : ;; esac
            choice=$(printf '%s\n' "$response" | sed -n "$((index + 1))p")
            media_id=$(printf '%s' "$choice" | cut -f2)
            media_type=$(printf '%s' "$choice" | cut -f3)
            rc=0
        else
            image_preview_fzf "$1"
            rc=$?
            media_id=$(printf "%s" "$choice" | cut -f3)
            media_type=$(printf "%s" "$choice" | cut -f4)
            title=$(printf "%s" "$choice" | cut -f5)
        fi
        return "$rc"
    }

    legacy_resolve() {
        case "$provider" in upcloud) server=UpCloud ;; *) server=Vidcloud ;; esac
        if [ "$media_type" = movie ]; then
            page=$(fetch_base "ajax/movie/episodes/$media_id") || return 1
            episode_id=$(printf '%s\n' "$page" | $sed ':a;N;$!ba;s/\n//g;s/class="nav-item"/\n/g' |
                $sed -nE "s@.*href=\"[^\"]*\.([0-9]+)\"[[:space:]]*title=\"$server\".*@\1@p" | head -n 1)
        elif [ -n "$data_id" ]; then
            page=$(fetch_base "ajax/v2/episode/servers/$data_id") || return 1
            episode_id=$(printf '%s\n' "$page" | $sed ':a;N;$!ba;s/\n//g;s/class="nav-item"/\n/g' |
                $sed -nE "s@.*data-id=\"([0-9]+)\".*title=\"$server\".*@\1@p" | head -n 1)
        fi
        [ -n "$episode_id" ] || return 1
        embed_link=$(fetch_base "ajax/episode/sources/$episode_id" |
            source_tool legacy-link) || return 1
        body=$(source_tool legacy-request "$embed_link" "$api_media_id") || return 1
        for resolver in "$API_URL" "$API_FALLBACK_URL"; do
            curl -qfsSL --connect-timeout 5 --max-time 12 -H 'Content-Type: application/json' \
                --data-binary "$body" "$resolver" >"$tmp_dir/source.json" || continue
            source_tool playback "$subs_language" "$no_subs" "$quality" <"$tmp_dir/source.json" >"$tmp_dir/playback" && return 0
        done
        return 1
    }
    resolve_media() {
        native_only=false
        if [ "$download" = true ] || [ "$player" = syncplay ]; then native_only=true; fi
        playback_no_subs="$no_subs"
        if is_anime_media && [ "$season_id" = "dub" ] && [ "$download" = "true" ] && [ "$explicit_subs_language" != "true" ]; then
            playback_no_subs="true"
        fi
        case "$media_id" in
            ia-* | tt* | mr-*)
                source_tool resolve "$media_id" "$media_type" "$season_id" "$data_id" "$quality" "$provider" "$native_only" "$no_subs" >"$tmp_dir/source.json" || exit 1
                source_tool playback "$subs_language" "$playback_no_subs" "$quality" <"$tmp_dir/source.json" >"$tmp_dir/playback" || exit 1
                ;;
            *)
                legacy_resolve || {
                    printf '%s\n' 'Legacy source unavailable. Search again with --provider auto.' >&2
                    exit 1
                }
                ;;
        esac
        if [ "$json_output" = true ]; then
            cat "$tmp_dir/source.json"
            exit 0
        fi
        {
            IFS= read -r video_link
            IFS= read -r browser_url
            IFS= read -r referer
            IFS= read -r origin
            IFS= read -r audio_file
            subtitle_urls=$(cat)
        } <"$tmp_dir/playback"
        if [ -n "$browser_url" ]; then
            if [ "$native_only" = true ]; then
                printf '%s\n' 'This selection uses a browser. Select Cineruv or Archive for native playback and downloads.' >&2
                exit 1
            fi
            if [ "$provider" != vidsrc ]; then
                choice=$(printf '%s\n' 'Open VidSrc in browser' 'Exit' | launcher 'Native stream unavailable: ')
                [ "$choice" = 'Open VidSrc in browser' ] || exit 0
            fi
            printf 'Opening browser player: %s\n' "$browser_url" >&2
            source_tool open "$browser_url"
            exit "$?"
        fi
        [ -n "$video_link" ] || exit 1
    }

    check_history() {
        [ "$history" = "true" ] && [ -s "$histfile" ] || return 0
        resume_from=$(awk -F '\t' -v id="$media_id" -v type="$media_type" -v ep="$data_id" -v season="$season_id" \
            '$3 == id && $4 == type && (type == "movie" || ($9 == ep && ($5 == season || id ~ /^mr-/))) { print $2; exit }' "$histfile")
        [ -z "$resume_from" ] || send_notification "Resuming from $resume_from"
    }
    history_write() {
        "$lobster_python" "$script_dir/lobster_runtime.py" history "$histfile" "$media_id" "$media_type" "$previous_media_id" "$@"
    }
    save_history() (
        if [ "$completed" = true ]; then
            if [ "$media_type" = movie ]; then
                history_write
                return
            fi
            next_episode_exists
            if [ -z "$next_episode" ]; then
                history_write
                return
            fi
            position=00:00:00
            episode_title=$(printf '%s' "$next_episode" | cut -f1)
            data_id=$(printf '%s' "$next_episode" | cut -f2)
            episode_id=$data_id
        fi
        if [ "$media_type" = tv ]; then
            history_write "$title" "$position" "$media_id" "$media_type" "$season_id" "$episode_id" \
                "$season_title" "$episode_title" "$data_id" "$image_link" "$api_media_id"
        else
            history_write "$title" "$position" "$media_id" "$media_type" "$image_link" "$api_media_id"
        fi
    )
    play_from_history() {
        if [ ! -s "$histfile" ]; then
            printf '%s\n' 'No saved history.' >&2
            exit 1
        fi
        if [ "$image_preview" = true ]; then
            response=$(awk -F '\t' '{ cover=($4=="tv" ? $10 : $5); print (cover ? cover : "-") "\t" $3 "\t" $4 "\t" $1 }' "$histfile")
            maybe_download_thumbnails "$response"
            select_desktop_entry "" || exit 0
            choice=$(awk -F '\t' -v id="$media_id" -v type="$media_type" '$3==id && $4==type {print;exit}' "$histfile")
        else
            choice=$(awk -F '\t' '{line[NR]=$0} END {for (i=NR; i; --i) print line[i]}' "$histfile" | launcher "Continue watching: " "1,2,7,8") || exit 0
        fi
        [ -n "$choice" ] || exit 0
        title=$(printf '%s' "$choice" | cut -f1)
        resume_from=$(printf '%s' "$choice" | cut -f2)
        media_id=$(printf '%s' "$choice" | cut -f3)
        media_type=$(printf '%s' "$choice" | cut -f4)
        if [ "$media_type" = tv ]; then
            season_id=$(printf '%s' "$choice" | cut -f5)
            episode_id=$(printf '%s' "$choice" | cut -f6)
            season_title=$(printf '%s' "$choice" | cut -f7)
            episode_title=$(printf '%s' "$choice" | cut -f8)
            data_id=$(printf '%s' "$choice" | cut -f9)
            image_link=$(printf '%s' "$choice" | cut -f10)
            api_media_id=$(printf '%s' "$choice" | cut -f11)
        else
            image_link=$(printf '%s' "$choice" | cut -f5)
            api_media_id=$(printf '%s' "$choice" | cut -f6)
        fi
        # Saved FlixHQ IDs predate the new catalogs. Let the viewer match the
        # title and episode, then carry their time into the selected source.
        # Never contact a different service when the selected provider excludes this ID.
        case "$provider:$media_id" in
            auto:ia-* | auto:tt* | auto:mr-* | archive:ia-* | cineruv:tt* | vidsrc:tt* | anime:mr-* | miruro:mr-*) ;;
            *:ia-* | *:tt* | *:mr-*)
                printf 'Saved title is unavailable with provider %s. Search again or use --provider auto.\n' "$provider" >&2
                exit 1
                ;;
            vidcloud:* | upcloud:*) ;;
            *)
                previous_media_id=$media_id
                if [ "$media_type" = tv ]; then previous_episode="$season_title, $episode_title"; fi
                search "$title"
                response=$(printf '%s\n' "$response" | awk -F '\t' -v type="$media_type" '$3 == type')
                if [ -z "$response" ]; then
                    printf 'No matching %s in this catalog for %s.\n' "$media_type" "$title" >&2
                    exit 1
                fi
                printf 'Choose the new source for %s%s to resume at %s.\n' "$title" "${previous_episode:+ ($previous_episode)}" "$resume_from" >&2
                main
                return
                ;;
        esac
        if is_anime_media; then
            if [ "$media_type" = "movie" ]; then
                case "$api_media_id" in
                    dub) season_id="dub" ;;
                    *) season_id="sub" ;;
                esac
                data_id="1"
                episode_id="1"
                episode_title="$title"
            fi
            if [ "$anime_mode_explicit" = "true" ]; then
                season_id="$anime_mode"
                if [ "$media_type" = "movie" ]; then
                    api_media_id="$season_id"
                fi
            fi
            season_title=$(anime_track_label "$season_id")
        fi
        keep_running=true
        main PLAY
    }

    ### Video Playback ###
    play_video() {
        if [ "$media_type" = "tv" ]; then
            displayed_title="$title - $season_title - $episode_title"
        elif is_anime_media; then
            displayed_title="$title ($season_title)"
        else
            displayed_title="$title"
        fi
        hide_subs="$no_subs"
        if is_anime_media && [ "$season_id" = "dub" ] && [ "$explicit_subs_language" != "true" ]; then
            hide_subs="true"
        fi
        case "$player" in mpv_android | iSH) ;; *) dep_ch "$player" ;; esac
        position=""
        completed=false
        if [ "$discord_presence" = true ]; then
            "$lobster_python" "$script_dir/lobster_runtime.py" presence "$title" "$displayed_title" "$image_link" &
            presence_pid=$!
        fi
        case "$player" in
            mpv | mpv.exe | iina | iina-cli | celluloid)
                case "$player" in
                    iina | iina-cli)
                        set -- "$player" --no-stdin
                        flag=--mpv-
                        ;;
                    celluloid)
                        set -- "$player"
                        flag=--mpv-
                        ;;
                    *)
                        # Reconnect when a host goes silent, and refill the buffer
                        # properly instead of stuttering on a slow one.
                        set -- "$player" --network-timeout=10 --cache-pause-initial=yes --cache-pause-wait=4 \
                            --stream-lavf-o-append=reconnect_on_network_error=1
                        # The libcurl backend added in mpv 0.42 ignores network-timeout,
                        # so one dead connection freezes playback. Older builds lack the option.
                        if "$player" --no-config --curl-enabled=no --version >/dev/null 2>&1; then
                            set -- "$@" --curl-enabled=no
                        fi
                        flag=--
                        ;;
                esac
                set -- "$@" "${flag}force-media-title=$displayed_title"
                [ "$hide_subs" != true ] || set -- "$@" "${flag}sid=no"
                [ -n "$resume_from" ] || [ -n "$continue_choice" ] || check_history
                [ -z "$resume_from" ] || set -- "$@" "${flag}start=$resume_from"
                [ -z "$referer" ] || set -- "$@" "${flag}referrer=$referer"
                [ -z "$origin" ] || set -- "$@" "${flag}http-header-fields=Origin: $origin"
                [ -z "$audio_file" ] || set -- "$@" "${flag}audio-file=$audio_file"
                while IFS= read -r sub; do
                    [ -z "$sub" ] || set -- "$@" "${flag}sub-file=$sub"
                done <<EOF
$subtitle_urls
EOF
                if [ "$history" = true ] || is_anime_media; then
                    progress_hook="$script_dir/lobster-progress.lua"
                    LOBSTER_PROGRESS_FILE="$tmp_dir/progress"
                    if command -v cygpath >/dev/null 2>&1; then
                        progress_hook=$(cygpath -am "$progress_hook")
                        LOBSTER_PROGRESS_FILE=$(cygpath -am "$LOBSTER_PROGRESS_FILE")
                    fi
                    export LOBSTER_PROGRESS_FILE
                    rm -f "$tmp_dir/progress"
                    set -- "$@" "${flag}script=$progress_hook"
                fi
                "$@" "$video_link" || return 1
                if [ -s "$tmp_dir/progress" ]; then
                    read -r seconds total_duration reason <"$tmp_dir/progress"
                    if [ "$reason" = eof ] || { [ "$total_duration" -gt 0 ] && [ "$((seconds * 100 / total_duration))" -gt 90 ]; }; then
                        completed=true
                    fi
                    if [ "$completed" = true ] || [ "$seconds" -gt 0 ]; then
                        position=$(printf "%02d:%02d:%02d" "$((seconds / 3600))" "$((seconds / 60 % 60))" "$((seconds % 60))")
                    fi
                fi
                ;;
            vlc)
                set -- vlc --meta-title "$displayed_title"
                [ "$hide_subs" != true ] || set -- "$@" --no-spu
                [ -z "$referer" ] || set -- "$@" "--http-referrer=$referer"
                [ -z "$audio_file" ] || set -- "$@" "--input-slave=$audio_file"
                while IFS= read -r sub; do
                    [ -z "$sub" ] || set -- "$@" "--sub-file=$sub"
                done <<EOF
$subtitle_urls
EOF
                "$@" "$video_link"
                ;;
            mpv_android) nohup am start --user 0 -a android.intent.action.VIEW -d "$video_link" -n is.xyz.mpv/.MPVActivity -e "title" "$displayed_title" >/dev/null 2>&1 & ;;
            iSH)
                first_sub=$(printf '%s' "$subtitle_urls" | head -n 1)
                printf '\033]8;;vlc-x-callback://x-callback-url/stream?url=%s&sub=%s\007~ Tap to open VLC ~\033]8;;\007\n' "$video_link" "$first_sub"
                sleep 5
                ;;
            syncplay)
                set -- syncplay "$video_link" -- "--force-media-title=$displayed_title"
                [ "$hide_subs" != true ] || set -- "$@" --sid=no
                [ -z "$referer" ] || set -- "$@" "--referrer=$referer"
                [ -z "$origin" ] || set -- "$@" "--http-header-fields=Origin: $origin"
                [ -z "$audio_file" ] || set -- "$@" "--audio-file=$audio_file"
                while IFS= read -r sub; do
                    [ -z "$sub" ] || set -- "$@" "--sub-file=$sub"
                done <<EOF
$subtitle_urls
EOF
                "$@"
                ;;
            *) "$player" "$video_link" ;;
        esac
    }

    ### Misc ###
    update_script() {
        if [ -n "$LOBSTER_WINDOWS_UPDATE" ]; then
            updater=$(cygpath -w "$LOBSTER_WINDOWS_UPDATE") || exit 1
            if [ "$1" = --rollback ]; then
                powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$updater" -Rollback
            else
                powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$updater"
            fi
        else
            sh "$script_dir/update.sh" "$@"
        fi
        exit "$?"
    }
    download_video() {
        filename=$("$lobster_python" "$script_dir/lobster_runtime.py" filename "$2") || return 1
        mkdir -p "$download_dir" || return 1
        destination="$download_dir/$filename.mkv"
        if [ -e "$destination" ]; then
            printf 'File exists: %s\n' "$destination" >&2
            return 1
        fi
        # Publish the completed file only after FFmpeg has closed it.
        partial_dir=$(mktemp -d "$download_dir/.lobster.XXXXXXXX") || return 1
        video_input=$1
        ext_picky=""
        case "$video_input:$audio_file" in
            *m3u8*)
                if ffmpeg -hide_banner -h demuxer=hls 2>/dev/null | grep -q 'extension_picky'; then
                    ext_picky="true"
                fi
                ;;
            *) ;;
        esac
        origin_header=""
        if [ -n "$origin" ]; then
            cr=$(printf '\r')
            origin_header="Origin: ${origin}${cr}${nl}"
        fi
        set -- ffmpeg -nostdin -v error -stats
        case "$video_input" in
            *m3u8*) [ "$ext_picky" != "true" ] || set -- "$@" -extension_picky 0 ;;
            *) ;;
        esac
        [ -z "$referer" ] || set -- "$@" -referer "$referer"
        [ -z "$origin_header" ] || set -- "$@" -headers "$origin_header"
        set -- "$@" -i "$video_input"
        sub_start=1
        if [ -n "$audio_file" ]; then
            case "$audio_file" in
                *m3u8*) [ "$ext_picky" != "true" ] || set -- "$@" -extension_picky 0 ;;
                *) ;;
            esac
            [ -z "$referer" ] || set -- "$@" -referer "$referer"
            [ -z "$origin_header" ] || set -- "$@" -headers "$origin_header"
            set -- "$@" -i "$audio_file"
            sub_start=2
        fi
        count=0
        while IFS= read -r sub; do
            [ -z "$sub" ] && continue
            [ -z "$referer" ] || set -- "$@" -referer "$referer"
            [ -z "$origin_header" ] || set -- "$@" -headers "$origin_header"
            set -- "$@" -i "$sub"
            count=$((count + 1))
        done <<EOF
$subtitle_urls
EOF
        if [ -n "$audio_file" ]; then
            set -- "$@" -map '0:v:0?' -map '1:a:0?'
        else
            set -- "$@" -map '0:v?' -map '0:a?'
        fi
        i=$sub_start
        sub_end=$((sub_start + count - 1))
        while [ "$i" -le "$sub_end" ]; do
            set -- "$@" -map "$i:s:0"
            i=$((i + 1))
        done
        if "$@" -c copy -c:s srt -f matroska "$partial_dir/video.mkv" &&
            mv -n "$partial_dir/video.mkv" "$destination" && [ ! -e "$partial_dir/video.mkv" ]; then
            result=0
            printf 'Downloaded %s\n' "$destination"
        else
            result=1
        fi
        rm -f "$partial_dir/video.mkv"
        rmdir "$partial_dir"
        partial_dir=''
        return "$result"
    }

    legacy_browse() {
        path=$1
        section=$2
        if [ "$path" = "home" ]; then
            response=$(fetch_base "${path}" | $sed -n "/id=\"${section}\"/,/class=\"block_area block_area_home section-id-02\"/p" | $sed ':a;N;$!ba;s/\n//g;s/class="flw-item"/\n/g' |
                $sed -nE "s@.*img data-src=\"([^\"]*)\".*<a href=\".*/((tv|movie)/watch-[^\"]*-([0-9]*))\".*title=\"([^\"]*)\".*class=\"fdi-item\">([^<]*)</span>.*@\1\t\4\t\3\t\5 [\6]\t\2@p" | $hxunent)
        else
            response=$(fetch_base "${path}" | $sed ':a;N;$!ba;s/\n//g;s/class="flw-item"/\n/g' |
                $sed -nE "s@.*img data-src=\"([^\"]*)\".*<a href=\".*/((tv|movie)/watch-[^\"]*-([0-9]*))\".*title=\"([^\"]*)\".*class=\"fdi-item\">([^<]*)</span>.*@\1\t\4\t\3\t\5 [\6]\t\2@p" | $hxunent)
        fi
    }

    choose_from_trending_or_recent() {
        case "$provider" in
            vidcloud | upcloud)
                legacy_browse "$1" "$2"
                [ -n "$response" ] || {
                    printf '%s\n' 'Legacy catalog unavailable or empty. Try --provider auto.' >&2
                    exit 1
                }
                ;;
            *) response=$(source_tool catalog "$provider" "$1" "" "$anime_mode") || exit 1 ;;
        esac
    }

    ### Main ###
    loop() {
        while [ "$keep_running" = "true" ]; do
            resolve_media
            if [ "$download" = true ]; then
                name=$title
                if [ "$media_type" = tv ]; then
                    name="$title - $season_title - $episode_title"
                elif is_anime_media; then
                    name="$title ($season_title)"
                fi
                download_video "$video_link" "$name"
                exit "$?"
            fi
            play_video || exit 1
            if [ -n "$presence_pid" ]; then
                kill "$presence_pid" 2>/dev/null
                wait "$presence_pid" 2>/dev/null
                presence_pid=""
            fi
            next_episode=""
            if [ -n "$position" ] && [ "$history" = "true" ]; then
                if save_history; then
                    previous_media_id=''
                    previous_episode=''
                fi
            fi
            prompt_to_continue
            case "$continue_choice" in
                "Next episode")
                    resume_from=""
                    if [ -z "$next_episode" ]; then
                        next_episode_exists
                    fi
                    if [ -n "$next_episode" ]; then
                        episode_title=$(printf "%s" "$next_episode" | cut -f1)
                        data_id=$(printf "%s" "$next_episode" | cut -f2)
                        episode_id=$data_id
                        send_notification "Watching the next episode" "5000" "" "$episode_title"
                    else
                        send_notification "No more episodes" "5000" "" "$title"
                        exit 0
                    fi
                    continue
                    ;;
                "Replay episode" | "Replay")
                    resume_from=""
                    continue
                    ;;
                "Switch to Sub" | "Switch to Dub")
                    season_id="$switch_target"
                    season_title=$(anime_track_label "$season_id")
                    anime_mode="$season_id"
                    if [ "$media_type" = "movie" ]; then
                        api_media_id="$season_id"
                    fi
                    if [ "$completed" != "true" ] && [ -n "$position" ]; then
                        resume_from="$position"
                    else
                        resume_from=""
                    fi
                    send_notification "Switching to $season_title" "5000" "" "$title"
                    continue
                    ;;
                "Select episode")
                    resume_from=""
                    continue_choice=""
                    STATE=EPISODE
                    keep_running=false
                    return
                    ;;
                "Search")
                    : # keep cached posters across searches (optimization review #8)
                    query=""
                    response=""
                    season_id=""
                    episode_id=""
                    episode_title=""
                    title=""
                    data_id=""
                    resume_from=""
                    continue_choice=""
                    previous_media_id=''
                    previous_episode=''
                    STATE=SEARCH
                    keep_running=false
                    return
                    ;;
                *) exit 0 ;;
            esac
        done
    }
    main() {
        STATE=${1:-SEARCH}
        while :; do
            case "$STATE" in
                SEARCH) choose_search ;;
                MEDIA) choose_media ;;
                SEASON) choose_season ;;
                EPISODE) choose_episode ;;
                PLAY) loop ;;
                EXIT) break ;;
                *) break ;;
            esac
        done
    }

    configuration

    query=""
    # Command line arguments parsing
    while [ $# -gt 0 ]; do
        case "$1" in
            --)
                shift
                query="$query${query:+ }$*"
                break
                ;;
            -a | --anime)
                anime="true"
                if [ "$explicit_provider" != true ]; then provider=anime; fi
                shift
                ;;
            -c | --continue)
                from_history=true
                shift
                ;;
            --clear-history | --delete-history)
                clear_history=true
                shift
                ;;
            --dub)
                anime_mode="dub"
                anime_mode_explicit="true"
                shift
                ;;
            -e | --edit)
                mkdir -p "$(dirname "$config_file")" && touch "$config_file" || exit 1
                "${lobster_editor:-vi}" "$config_file"
                exit "$?"
                ;;
            --discord | --discord-presence | --rpc | --presence) discord_presence="true" && shift ;;
            -d | --download)
                download="true"
                shift
                case "$1" in '' | -*) ;; *)
                    download_dir=$1
                    shift
                    ;;
                esac
                ;;
            -h | --help) usage && exit 0 ;;
            -i | --image-preview) image_preview="true" && shift ;;
            -j | --json) json_output="true" && shift ;;
            -l | --language)
                explicit_subs_language="true"
                shift
                case "$1" in '' | -*) subs_language=english ;; *)
                    subs_language=$1
                    shift
                    ;;
                esac
                ;;
            --rofi | --external-menu) use_external_menu="true" && shift ;;
            -p | --provider)
                explicit_provider="true"
                shift
                case "$1" in '' | -*) provider=auto ;; *)
                    provider=$1
                    shift
                    ;;
                esac
                ;;
            -q | --quality)
                shift
                case "$1" in '' | -*) quality=1080 ;; *)
                    quality=$1
                    shift
                    ;;
                esac
                case "$quality" in '' | *[!0-9]* | 0)
                    printf 'Expected a positive video height.\n' >&2
                    exit 2
                    ;;
                *) : ;; esac
                ;;
            -r | --recent)
                shift
                case "$1" in '' | -*) recent=default ;; *)
                    recent=$1
                    shift
                    ;;
                esac
                ;;
            -s | --syncplay) player="syncplay" && shift ;;
            --sub)
                anime_mode="sub"
                anime_mode_explicit="true"
                shift
                ;;
            -t | --trending) trending="1" && shift ;;
            -u | -U | --update) shift && update_script "$@" ;;
            -v | -V | --version)
                printf 'Lobster Version: %s\n' "$LOBSTER_VERSION"
                exit 0
                ;;
            -x | --debug)
                debug="true"
                shift
                ;;
            -n | --no-subs)
                no_subs="true" && shift
                ;;
            *)
                if [ "${1#-}" != "$1" ]; then
                    printf 'Unknown option: %s\n' "$1" >&2
                    exit 2
                else
                    query="$query${query:+ }$1"
                fi
                shift
                ;;
        esac
    done
    if [ "$debug" = true ]; then
        lobster_logfile=$(mktemp "${TMPDIR:-/tmp}/lobster-debug.XXXXXXXX") || exit 1
        printf 'Debug log: %s\n' "$lobster_logfile" >&2
        exec 2>"$lobster_logfile"
        set -x
    fi
    lobster_python=""
    for interpreter in "${LOBSTER_PYTHON:-}" python3 python; do
        [ -n "$interpreter" ] || continue
        if "$interpreter" -c 'import sys; sys.exit(sys.version_info < (3, 8))' >/dev/null 2>&1; then
            lobster_python=$interpreter
            break
        fi
    done
    if [ -z "$lobster_python" ]; then
        printf '%s\n' 'Lobster requires Python 3.8 or newer.' >&2
        exit 1
    fi
    if [ "$clear_history" = true ]; then
        "$lobster_python" "$script_dir/lobster_runtime.py" history "$histfile" '' all
        exit "$?"
    fi
    dep_ch awk grep curl
    if [ "$use_external_menu" = true ]; then dep_ch rofi; else dep_ch fzf; fi
    if [ "$json_output" != true ]; then
        if [ "$download" = true ]; then
            dep_ch ffmpeg
        else
            if [ "$player" = mpv ] && ! command -v mpv >/dev/null; then
                case "$(uname -a)" in
                    *ndroid*) player=mpv_android ;;
                    *iSH* | *ish*) player=iSH ;;
                    *) if command -v mpv.exe >/dev/null; then player=mpv.exe; fi ;;
                esac
            fi
        fi
    fi
    provider=$(printf '%s' "$provider" | tr '[:upper:]' '[:lower:]')
    anime_mode=$(printf '%s' "$anime_mode" | tr '[:upper:]' '[:lower:]')
    case "$anime_mode" in
        sub | dub) ;;
        *)
            printf 'Unknown anime mode: %s (choose sub or dub)\n' "$anime_mode" >&2
            exit 2
            ;;
    esac
    # A command-line category overrides a configured default. An explicit
    # provider always wins. A bare --dub/--sub on resume only changes audio.
    if [ "$explicit_provider" != true ] && {
        [ "$recent" = anime ] || { [ "$anime_mode_explicit" = true ] && [ "$from_history" != true ]; }
    }; then
        provider=anime
    fi
    if [ "$anime" = true ] && [ "$explicit_provider" != true ] && [ "$provider" = auto ]; then
        provider=anime
    fi
    case "$provider" in
        anime | miruro) anime=true ;;
        *) anime=false ;;
    esac
    case "$provider" in vidcloud | upcloud) dep_ch "$sed" ;; *) : ;; esac
    if [ "$from_history" = true ]; then
        play_from_history
        exit "$?"
    fi
    case "$recent" in
        "") ;;
        default)
            if [ "$anime" = "true" ]; then
                recent=anime
            else
                recent=movie
            fi
            ;;
        tv | movie | anime) ;;
        movies) recent=movie ;;
        *)
            printf 'Unknown recent category: %s\n' "$recent" >&2
            exit 2
            ;;
    esac
    if [ "$recent" = anime ] && [ "$anime" != true ] && [ "$provider" != auto ]; then
        printf 'Cannot browse recent anime with provider %s.\n' "$provider" >&2
        exit 2
    fi
    [ "$trending" = "1" ] && choose_from_trending_or_recent "home" "trending-movies"
    [ "$recent" = "movie" ] && choose_from_trending_or_recent "movie" ""
    [ "$recent" = "tv" ] && choose_from_trending_or_recent "tv-show" ""
    [ "$recent" = "anime" ] && choose_from_trending_or_recent "anime" ""
    if [ -z "$query" ] && [ -z "$response" ] && [ "$anime" != "true" ] && [ "$provider" = "auto" ] && [ "$explicit_provider" != "true" ] && [ "$json_output" != "true" ]; then
        interactive_catalog="true"
    fi

    main

}

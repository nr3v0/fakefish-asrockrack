#!/bin/bash
# Virtual-CD library for ASRock Rack boards whose BMC has the newer AMI web interface
# (MegaRAC SP-X: "POST /api/session", a CSRF token, "/api/settings/..."). The BMC mounts an ISO
# from an NFS share by itself ("Remote Media"); this drives it with the calls its own web
# interface makes. The older AMI interface ("/rpc/WEBSES/create.asp") is what fakefish-ipmi speaks.
#
# Inputs: BMC_ENDPOINT, BMC_USERNAME, BMC_PASSWORD (from FakeFish: the caller's Basic Auth)
#         VMEDIA_NFS_SERVER, VMEDIA_NFS_EXPORT, VMEDIA_NFS_SUBDIR   where the BMC reads the ISO
#         (only am_attach needs them)
# Exit code 3 means the BMC rejected the user name or password: FakeFish answers 401 for it.
set -o pipefail
: "${BMC_ENDPOINT:?BMC_ENDPOINT not set}" "${BMC_USERNAME:?BMC_USERNAME not set}"
. "${FAKEFISH_LIB:-/opt/fakefish/lib/fakefish-lib.sh}"

case "$BMC_ENDPOINT" in *://*) AM_BASE="${BMC_ENDPOINT%/}" ;; *) AM_BASE="https://$BMC_ENDPOINT" ;; esac
AM_TIMEOUT="${AM_TIMEOUT:-60}"
# How often, and how many times, the BMC is asked again while it mounts the share or starts the CD.
MEDIA_POLL_SECONDS="${MEDIA_POLL_SECONDS:-5}"
MEDIA_POLL_TRIES="${MEDIA_POLL_TRIES:-12}"
AM_MEDIA=/api/settings/media
# media_type / image_type as the BMC numbers them: 1 CD/DVD, 2 floppy, 4 hard disk.
AM_CD=1

# redirection_status as the BMC's web interface names it. 0 is idle, 1 is started; 2 to 17 are
# reasons a start failed, and the slot keeps them until it is stopped. Some firmware shows 100
# for a few seconds between the start request and "started"; its web interface has no name for it.
am_status_name() {
  case "$1" in
    0) echo "idle" ;; 1) echo "started" ;; 2) echo "connection denied" ;; 3) echo "login failed" ;;
    4) echo "maximum sessions reached" ;; 5) echo "permission denied" ;; 6) echo "unknown error" ;;
    7) echo "media detach stage" ;; 8) echo "maximum users reached" ;; 9) echo "unable to connect" ;;
    10) echo "invalid image" ;; 11) echo "mount error" ;; 12) echo "unable to open the image" ;;
    13) echo "media licence expired" ;; 14) echo "connection lost" ;; 15) echo "mount cancelled by user" ;;
    16) echo "device ejected" ;; 17) echo "session terminated" ;; 100) echo "still starting" ;; *) echo "status $1" ;;
  esac
}

_am_tmp=$(mktemp -d)
_am_token=

# am_login: opens a web session. The password goes to curl on stdin, never on a command line.
am_login() {
  local u=${BMC_USERNAME//\\/\\\\} p=${BMC_PASSWORD//\\/\\\\} http
  ff_tls "$AM_BASE" || return 1
  http=$(printf 'data-urlencode = "username=%s"\ndata-urlencode = "password=%s"\n' "${u//\"/\\\"}" "${p//\"/\\\"}" |
    ff_curl -K - -sS --max-time 30 -c "$_am_tmp/cookies" -o "$_am_tmp/r" -w '%{http_code}' "$AM_BASE/api/session") ||
    { log_error "cannot reach the BMC web interface at $BMC_ENDPOINT"; return 1; }
  case "$http" in
    200) ;;
    401|403) log_error "the BMC at $BMC_ENDPOINT rejected the credentials"; return "$FF_AUTH_EXIT" ;;
    *) log_error "BMC web login: HTTP $http $(_am_error)"; return 1 ;;
  esac
  _am_token=$(jq -r '.CSRFToken // empty' "$_am_tmp/r" 2>/dev/null)
  [ -n "$_am_token" ] || { log_error "BMC web login: no CSRF token in the answer"; return 1; }
}

# am_logout: closes the session (the BMC has few of them) and removes the work folder.
am_logout() {
  if [ -n "$_am_token" ]; then
    ff_curl -sS --max-time 15 -X DELETE -b "$_am_tmp/cookies" -H "X-CSRFTOKEN: $_am_token" -o /dev/null "$AM_BASE/api/session" 2>/dev/null || true
  fi
  _am_token=
  rm -rf "$_am_tmp"
}

_am_error() { jq -r '.error // empty' "$_am_tmp/r" 2>/dev/null; }

# am_api METHOD PATH [json-body]: one call in the open session; the answer on stdout.
# AM_QUIET=1 keeps a failure out of the log (for calls that are repeated until they work).
am_api() {
  local method=$1 path=$2 body=${3:-} http args
  args=(-sS --max-time "$AM_TIMEOUT" -X "$method" -b "$_am_tmp/cookies" -H "X-CSRFTOKEN: $_am_token" -o "$_am_tmp/r" -w '%{http_code}')
  [ -n "$body" ] && args+=(-H 'Content-Type: application/json' --data-raw "$body")
  http=$(ff_curl "${args[@]}" "$AM_BASE$path") || { log_error "$method $path: cannot reach the BMC at $BMC_ENDPOINT"; return 1; }
  case "$http" in
    2*) cat "$_am_tmp/r"; return 0 ;;
  esac
  # Kept in a file: callers run this in a subshell, so a variable would be lost.
  printf 'HTTP %s %s' "$http" "$(_am_error)" > "$_am_tmp/err"
  [ -n "${AM_QUIET:-}" ] || log_error "$method $path: $(cat "$_am_tmp/err")"
  return 1
}

# The BMC's CD slot: {media_type, media_index, image_name, redirection_status, session_index}.
# Empty while Remote Media is off or the share is not mounted.
am_cd_slot() {
  local d; d=$(am_api GET "$AM_MEDIA/remote/configurations") || return $?
  jq -c --arg t "$AM_CD" 'if type == "array" then (map(select((.media_type | tostring) == $t)) | .[0] // empty) else empty end' <<<"$d"
}

# Prints the name of the attached image, or nothing. redirection_status 1 is "started".
am_attached_image() {
  local s; s=$(am_cd_slot) || return $?
  [ -n "$s" ] || return 0
  jq -r 'if (.redirection_status | tostring) == "1" then (.image_name // "attached") else empty end' <<<"$s"
}

# am_stop: stop the virtual CD. Succeeds if it was not running. A slot left in a failed state
# (see am_status_name) is cleared too: the BMC refuses the next start until it is.
am_stop() {
  local s i st
  s=$(am_cd_slot) || return $?
  st=$(jq -r '.redirection_status | tostring' <<<"${s:-null}" 2>/dev/null)
  if [ -z "$s" ] || { [ "$st" = 0 ] && [ -z "$(jq -r '.image_name // ""' <<<"$s")" ]; }; then
    log_info "virtual CD is not running"; return 0
  fi
  am_api POST "$AM_MEDIA/remote/stop-media" \
    "$(jq -c '{image_name: .image_name, image_type: .media_type, image_index: .media_index}' <<<"$s")" >/dev/null || return 1
  for i in $(seq 1 "$MEDIA_POLL_TRIES"); do
    s=$(am_cd_slot) || return $?
    if [ -z "$s" ] || [ "$(jq -r '.redirection_status | tostring' <<<"$s")" = 0 ]; then log_info "virtual CD stopped"; return 0; fi
    sleep "$MEDIA_POLL_SECONDS"
  done
  log_error "the BMC still reports the virtual CD as $(am_status_name "$(jq -r '.redirection_status' <<<"$s")")"; return 1
}

# am_configure: Remote Media on, CD images from the NFS share. Nothing is written when the BMC
# already has these settings. The settings are read back and written again until they hold: a
# BMC that has Remote Media off switches it on and ignores "mount_cd" in the same request, so
# the share would stay unmounted ("Could not mount the remote path").
am_configure() {
  : "${VMEDIA_NFS_SERVER:?VMEDIA_NFS_SERVER not set (the NFS server the BMC reads ISOs from, by address)}"
  : "${VMEDIA_NFS_EXPORT:?VMEDIA_NFS_EXPORT not set (the exported folder on that server)}"
  local path="$VMEDIA_NFS_EXPORT${VMEDIA_NFS_SUBDIR:+/$VMEDIA_NFS_SUBDIR}" cur i wrote=
  for i in 1 2 3 4; do
    cur=$(am_api GET "$AM_MEDIA/general") || return 1
    if jq -e --arg ip "$VMEDIA_NFS_SERVER" --arg path "$path" \
        '.remote_media_support == 1 and .mount_cd == 1 and .cd_remote_server_address == $ip and .cd_remote_source_path == $path and .cd_remote_share_type == "nfs"' <<<"$cur" >/dev/null; then
      [ -z "$wrote" ] || log_info "Remote Media set to NFS $VMEDIA_NFS_SERVER:$path"
      return 0
    fi
    [ "$i" = 4 ] && break
    am_api PUT "$AM_MEDIA/general" "$(jq -c --arg ip "$VMEDIA_NFS_SERVER" --arg path "$path" \
      '. + {remote_media_support: 1, same_settings: 0, mount_cd: 1, cd_remote_server_address: $ip, cd_remote_source_path: $path,
            cd_remote_share_type: "nfs", cd_remote_domain_name: "", cd_remote_user_name: "", cd_remote_password: ""}
       | .fd_remote_password //= "" | .hd_remote_password //= ""' <<<"$cur")" >/dev/null || return 1
    wrote=1
    sleep "$MEDIA_POLL_SECONDS"
  done
  log_error "the BMC did not keep the Remote Media settings for $VMEDIA_NFS_SERVER:$path"; return 1
}

# am_attach <name.iso>: point the BMC at the share, wait until it lists the file, start it.
am_attach() {
  local name=$1 i d entry=
  [[ $name == *.iso && $name != */* ]] || { log_error "bad image name '$name' (a file name ending in .iso)"; return 1; }
  am_stop || return 1
  am_configure || return 1
  # The BMC mounts the share when it is asked for the list, and may need a moment after a change.
  for i in $(seq 1 "$MEDIA_POLL_TRIES"); do
    if d=$(AM_QUIET=1 am_api GET "$AM_MEDIA/remote/images"); then
      entry=$(jq -c --arg n "$name" --arg t "$AM_CD" \
        'if type == "array" then (map(select(.image_name == $n and (.image_type | tostring) == $t)) | .[0] // empty) else empty end' <<<"$d")
      printf '%s' "the share is mounted, but $name is not in its list of CD images" > "$_am_tmp/err"
    fi
    [ -n "$entry" ] && break
    sleep "$MEDIA_POLL_SECONDS"
  done
  [ -n "$entry" ] || { log_error "the BMC cannot offer $name from ${VMEDIA_NFS_SERVER}: $(cat "$_am_tmp/err" 2>/dev/null || echo "no answer"). Check that the export lets the BMC's own address mount it"; return 1; }
  am_api POST "$AM_MEDIA/remote/start-media" "$(jq -c '{image_name, image_type, image_index}' <<<"$entry")" >/dev/null || return 1
  local s st=0
  for i in $(seq 1 "$MEDIA_POLL_TRIES"); do
    s=$(am_cd_slot) || return $?
    st=$(jq -r '.redirection_status? // 0 | tostring' <<<"${s:-null}" 2>/dev/null)
    case "$st" in
      1) [ "$(jq -r '.image_name' <<<"$s")" = "$name" ] && { log_info "virtual CD started: $name"; return 0; } ;;
      [2-9]|1[0-7]) break ;;   # a named failure: no point in waiting
      *) ;;                    # idle, or a state in between (100): ask again
    esac
    sleep "$MEDIA_POLL_SECONDS"
  done
  log_error "the BMC did not start $name: $(am_status_name "${st:-0}")"
  am_stop >/dev/null 2>&1 || true
  return 1
}

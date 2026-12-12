#!/bin/bash
# Exercises the virtual-media scripts against tests/fake-ami.py. No BMC, NFS server or container
# needed:
#   tests/run.sh            (uses ../fakefish-ipmi/lib unless FAKEFISH_LIB is set)
# The power and boot scripts are fakefish-ipmi's and are tested there.
set -u
here=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d); port=$((20000 + RANDOM % 20000))
mkdir -p "$work/share" "$work/bin"
# nfs-cp <file> nfs://<server><dir>/<name>?version=3: the stand-in copies into the folder the fake BMC lists.
cat > "$work/bin/nfs-cp" <<EOF
#!/bin/bash
echo "nfs-cp \$2" >> "$work/calls.log"
name=\${2##*/}; cp "\$1" "$work/share/\${name%%\?*}"
EOF
chmod 755 "$work/bin/nfs-cp"
export PATH="$work/bin:$PATH"
export FAKEFISH_LIB="${FAKEFISH_LIB:-$here/../fakefish-ipmi/lib/fakefish-lib.sh}" FAKEFISH_LOCK_DIR="$work/locks"
export BMC_ENDPOINT="http://127.0.0.1:$port" BMC_USERNAME=admin BMC_PASSWORD='s3cret"x\y' MEDIA_POLL_SECONDS=0 MEDIA_POLL_TRIES=3
export VMEDIA_NFS_SERVER=192.0.2.14 VMEDIA_NFS_EXPORT=/export VMEDIA_NFS_SUBDIR=isos
python3 "$here/tests/fake-ami.py" "$port" "$work/calls.log" "$work/share" & srv=$!
trap 'kill $srv 2>/dev/null; rm -r "$work"' EXIT
for i in 1 2 3 4 5 6 7 8 9 10; do curl -s -o /dev/null "http://127.0.0.1:$port/isos/x" && break; sleep 0.2; done
s="$here/asrockrack_scripts"; fails=0
check() { # description, expected exit code (or "fail" for any non-zero), command...
  local what=$1 want=$2; shift 2
  "$@" >"$work/out" 2>"$work/err"; local rc=$?
  if [ "$rc" = "$want" ] || { [ "$want" = fail ] && [ "$rc" != 0 ]; }; then echo "ok    $what"; else echo "FAIL  $what (exit $rc, wanted $want)"; sed 's/^/        /' "$work/err"; fails=$((fails + 1)); fi
}
bad() { echo "FAIL  $1"; fails=$((fails + 1)); }
out_is() { [ "$(cat "$work/out")" = "$1" ] || bad "expected output '$1', got '$(cat "$work/out")'"; }
called() { grep -q -- "$1" "$work/calls.log" || bad "expected a call matching: $1"; }
not_called() { ! grep -q -- "$1" "$work/calls.log" || bad "unexpected call matching: $1"; }
count() { grep -c -- "$1" "$work/calls.log"; }
iso="http://127.0.0.1:$port/isos/agent.x86_64.iso"
name="fakefish-http---127-0-0-1-$port.iso"

check "media status prints nothing when empty"     0 "$s/mediastatus.sh";  out_is ""
check "unmount with nothing mounted"               0 "$s/unmountcd.sh";    not_called stop-media
[ "$(count 'POST /api/session')" = "$(count 'DELETE /api/session')" ] || bad "a session was left open"
check "a rejected password exits 3: mount"         3 env BMC_PASSWORD=wrong "$s/mountcd.sh" "$iso"
check "a rejected password exits 3: unmount"       3 env BMC_PASSWORD=wrong "$s/unmountcd.sh"
check "a rejected password exits 3: media status"  3 env BMC_PASSWORD=wrong "$s/mediastatus.sh"
not_called nfs-cp
check "an unreachable BMC exits 1, not 3"          1 env BMC_ENDPOINT=http://127.0.0.1:1 "$s/mediastatus.sh"
check "mount rejects a non-http URL"               1 "$s/mountcd.sh" "file:///etc/passwd"
check "mount needs the NFS server"                 fail env -u VMEDIA_NFS_SERVER "$s/mountcd.sh" "$iso"
grep -q "VMEDIA_NFS_SERVER not set" "$work/err" || bad "the missing setting was not named"
not_called nfs-cp; not_called 'PUT /api/settings/media/general'

: > "$work/calls.log"
check "mount downloads, copies to the share, starts the CD" 0 "$s/mountcd.sh" "$iso"
called "nfs-cp nfs://192.0.2.14/export/isos/$name?version=3"
[ "$(cat "$work/share/$name")" = "ISO /isos/agent.x86_64.iso" ] || bad "the file on the share is not the download"
[ "$(count 'PUT /api/settings/media/general')" = 2 ] || bad "expected the settings to be written twice (Remote Media on, then the mount), got $(count 'PUT /api/settings/media/general')"
called '"remote_media_support":1'; called '"cd_remote_server_address":"192.0.2.14"'; called '"cd_remote_source_path":"/export/isos"'; called '"cd_remote_share_type":"nfs"'
called "POST /api/settings/media/remote/start-media {\"image_name\":\"$name\",\"image_type\":1,\"image_index\":0}"
not_called s3cret
check "media status prints the started image"      0 "$s/mediastatus.sh";  out_is "$name"

: > "$work/calls.log"
check "mounting again stops, copies and starts"    0 "$s/mountcd.sh" "http://127.0.0.1:$port/isos/other.iso"
[ "$(grep -o 'stop-media\|nfs-cp\|start-media' "$work/calls.log" | tr '\n' ' ')" = "stop-media nfs-cp start-media " ] || bad "expected stop, copy, start; got: $(grep -o 'stop-media\|nfs-cp\|start-media' "$work/calls.log" | tr '\n' ' ')"
not_called 'PUT /api/settings/media/general'
[ "$(cat "$work/share/$name")" = "ISO /isos/other.iso" ] || bad "the file on the share was not replaced"
check "media status still prints the image"        0 "$s/mediastatus.sh";  out_is "$name"

: > "$work/calls.log"
check "unmount stops the CD"                       0 "$s/unmountcd.sh"
called "POST /api/settings/media/remote/stop-media {\"image_name\":\"$name\",\"image_type\":1,\"image_index\":0}"
check "media status is empty again"                0 "$s/mediastatus.sh";  out_is ""
[ -f "$work/share/$name" ] || bad "unmount removed the image from the share"

touch "$work/share/unmountable"
check "a share the BMC cannot mount fails and says why" 1 "$s/mountcd.sh" "$iso"
grep -q "Could not mount the remote path" "$work/err" || bad "the BMC's reason was not passed on"
rm "$work/share/unmountable"

touch "$work/share/unopenable"; : > "$work/calls.log"
check "an image the BMC cannot open fails with its reason" 1 "$s/mountcd.sh" "$iso"
grep -q "unable to open the image" "$work/err" || bad "the BMC's reason was not passed on"
called stop-media
rm "$work/share/unopenable"
check "the failed slot was cleared"                0 "$s/mediastatus.sh";  out_is ""
check "and the next mount works"                   0 "$s/mountcd.sh" "$iso"

touch "$work/share/slowstart"
check "a start that reads 'starting' first is waited for" 0 "$s/mountcd.sh" "$iso"
check "and the image is reported as started"       0 "$s/mediastatus.sh";  out_is "$name"
rm "$work/share/slowstart"

check "another share: the settings are written again" 0 env VMEDIA_NFS_SUBDIR= "$s/mountcd.sh" "$iso"
called '"cd_remote_source_path":"/export"'
check "bad image names are refused by the library" 1 bash -c ". '$s/vmedia.sh'; am_login && am_attach '../x.iso'; rc=\$?; am_logout; exit \$rc"
[ "$(count 'POST /api/session')" = "$(count 'DELETE /api/session')" ] || bad "a session was left open ($(count 'POST /api/session') logins, $(count 'DELETE /api/session') logouts)"

[ "$fails" = 0 ] && echo "all passed" || { echo "$fails failed"; exit 1; }

#!/bin/bash
# Redfish VirtualMedia.InsertMedia: mountcd.sh <image URL>
# The BMC can only read ISOs from a share ("Remote Media"), so:
#   1. stop any virtual CD that is attached
#   2. download the URL into the container
#   3. copy it to the NFS share as fakefish-<bmc-address>.iso with libnfs nfs-cp (no mount, no root)
#   4. point the BMC at the share and start that file as its virtual CD (see vmedia.sh)
# The script does not change power state or boot order; a Redfish Boot PATCH runs bootfromcdonce.sh.
set -euo pipefail
. "$(dirname "$0")/vmedia.sh"
trap am_logout EXIT

url=${1:?usage: mountcd.sh <image URL>}
[[ $url =~ ^https?:// ]] || { log_error "only http(s) image URLs are supported"; exit 1; }
: "${VMEDIA_NFS_SERVER:?VMEDIA_NFS_SERVER not set (the NFS server the BMC reads ISOs from, by address)}"
: "${VMEDIA_NFS_EXPORT:?VMEDIA_NFS_EXPORT not set (the exported folder on that server)}"
dir="$VMEDIA_NFS_EXPORT${VMEDIA_NFS_SUBDIR:+/$VMEDIA_NFS_SUBDIR}"
name="fakefish-${BMC_ENDPOINT//[^0-9A-Za-z]/-}.iso"

am_login
am_stop

umask 022
iso="$_am_tmp/image.iso"
log_info "downloading $url"
ff_tls "$url" || exit 1
ff_curl -fsSL --proto '=http,https' --retry 3 -o "$iso" -- "$url"
[[ -s $iso ]] || { log_error "the downloaded image is empty"; exit 1; }

log_info "copying $(stat -c %s "$iso") bytes to $VMEDIA_NFS_SERVER:$dir/$name"
nfs-cp "$iso" "nfs://$VMEDIA_NFS_SERVER$dir/$name?version=3" >&2
rm -f "$iso"

am_attach "$name"

#!/bin/bash
# Redfish VirtualMedia.EjectMedia: stop the BMC's virtual CD. The ISO stays on the share.
set -euo pipefail
. "$(dirname "$0")/vmedia.sh"
trap am_logout EXIT
am_login
am_stop

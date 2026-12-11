#!/bin/bash
# Prints the name of the ISO the BMC has started as its virtual CD, or nothing if none is.
# FakeFish runs this for GET VirtualMedia/Cd, so the answer survives a container restart.
set -uo pipefail
. "$(dirname "$0")/vmedia.sh"
trap am_logout EXIT
am_login || exit $?
am_attached_image

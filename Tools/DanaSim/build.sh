#!/bin/sh
# Builds dana-mac-sim, the Dana-i without its window, for the Sport Mode Simulator rig. No Xcode project: the pump's
# sources and the tool's own, in one module.
#
#   build.sh [output]     default build/dana-mac-sim in this repository
set -eu
here=$(cd "$(dirname "$0")/../.." && pwd)
dest=${1:-$here/build/dana-mac-sim}
mkdir -p "$(dirname "$dest")"
swiftc -O -module-name DanaMacSim -target "$(uname -m)-apple-macos15.6" -o "$dest.new" \
	$(find "$here/PumpSimulatorKit/DanaKit" "$here/PumpSimulatorKit/Utils" -name '*.swift') \
	"$here"/Tools/Shared/*.swift "$here"/Tools/DanaSim/*.swift
# Renamed into place: a running copy keeps its own file
mv -f "$dest.new" "$dest"
echo "built $dest"

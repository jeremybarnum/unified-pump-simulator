#!/bin/sh
# Builds medtrum-mac-sim, the Medtrum patch without its window, for the Sport Mode Simulator rig
# (sim-harness/sportmode-sim: its `sim.sh build` runs this). No Xcode project: the patch's sources and
# the tool's own, in one module.
#
#   build.sh [output]     default build/medtrum-mac-sim in this repository
set -eu
here=$(cd "$(dirname "$0")/../.." && pwd)
dest=${1:-$here/build/medtrum-mac-sim}
mkdir -p "$(dirname "$dest")"
swiftc -O -module-name MedtrumMacSim -target "$(uname -m)-apple-macos15.6" -o "$dest.new" \
	$(find "$here/PumpSimulatorKit/MedtrumKit" "$here/PumpSimulatorKit/Utils" -name '*.swift') \
	"$here"/Tools/Shared/*.swift "$here"/Tools/MedtrumSim/*.swift
# Renamed into place: a running copy keeps its own file
mv -f "$dest.new" "$dest"
echo "built $dest"

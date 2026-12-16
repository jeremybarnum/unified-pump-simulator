#!/bin/sh
# Builds medtrum-mac-sim, the Medtrum patch without its window, for the Sport Mode Simulator rig
# (sim-harness/sportmode-sim, POD_SIM in .sims-medtrum-mac). No Xcode project: the patch's sources and
# the tool's own, in one module.
set -eu
here=$(cd "$(dirname "$0")/../.." && pwd)
mkdir -p "$here/build"
swiftc -O -module-name MedtrumMacSim -target "$(uname -m)-apple-macos15.6" -o "$here/build/medtrum-mac-sim.new" \
	$(find "$here/PumpSimulatorKit/MedtrumKit" "$here/PumpSimulatorKit/Utils" -name '*.swift') \
	"$here"/Tools/MedtrumSim/*.swift
# Renamed into place: a running copy keeps its own file
mv -f "$here/build/medtrum-mac-sim.new" "$here/build/medtrum-mac-sim"
echo "built $here/build/medtrum-mac-sim"

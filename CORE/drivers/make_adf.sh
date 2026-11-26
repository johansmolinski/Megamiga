#!/bin/sh
# Megamiga: the driver disk Megamiga_Drivers.adf - everything the Amiga side of the core needs,
# with an Installer script (Install-Megamiga) and the user guide (Megamiga.guide):
#   graphics card  ../rtg: Megamiga.card (build.sh, vasm) + MiSTer's monitor and Picasso96 settings
#                  from the Minimig submodule's MiSTer_RTG.lha, renamed by ../rtg/rename_board.py
#   network card   ../eth: megamiga-eth.device and ethtest (build.sh, vbcc + NDK 3.2), roadshow/
#   SDCard:        ../share: MegamigaFS, ShareInfo, dummy.device, SD, MountList (tracked)
# Build the drivers first; this script only collects them. Needs python3, amitools' xdftool
# (XDFTOOL=...) and lha or 7z for the .lha archive. The disk is not bootable: it is opened from
# Workbench, and the icons (make_icons.py) are what Workbench shows.
set -e
cd "$(dirname "$0")"
X=${XDFTOOL:-xdftool}
A=${1:-Megamiga_Drivers.adf}
LHA_ARC=${LHA_ARC:-../Minimig_MiSTerMEGA65/extra/rtg_driver/MiSTer_RTG.lha}

for f in ../rtg/Megamiga.card ../eth/megamiga-eth.device ../eth/ethtest \
         ../share/MegamigaFS ../share/ShareInfo ../share/dummy.device ../share/SD ../share/MountList \
         "$LHA_ARC"; do
    [ -f "$f" ] || { echo "make_adf.sh: $f is missing - build it first (see the header)" >&2; exit 1; }
done

T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
ARC=$(cd "$(dirname "$LHA_ARC")" && pwd)/$(basename "$LHA_ARC")
if command -v lha >/dev/null 2>&1; then
    (cd "$T" && lha -xq "$ARC")
else
    (cd "$T" && 7z x -bd -y "$ARC" >/dev/null)
fi
python3 ../rtg/rename_board.py "$T"
python3 make_icons.py "$T"

rm -f "$A"
"$X" "$A" create + format "Megamiga Drivers" \
   + makedir C + makedir L + makedir Libs + makedir Libs/Picasso96 + makedir Devs \
   + makedir Devs/Monitors + makedir Devs/Networks + makedir Devs/DOSDrivers + makedir Roadshow \
   + write Install-Megamiga Install-Megamiga \
   + write "$T/Install-Megamiga.info" Install-Megamiga.info \
   + write Megamiga.guide Megamiga.guide \
   + write "$T/Megamiga.guide.info" Megamiga.guide.info \
   + write ReadMe.txt ReadMe \
   + write "$T/ReadMe.info" ReadMe.info \
   + write ../rtg/Megamiga.card Libs/Picasso96/Megamiga.card \
   + write "$T/Devs/Monitors/Megamiga" Devs/Monitors/Megamiga \
   + write "$T/Devs/Monitors/Megamiga.info" Devs/Monitors/Megamiga.info \
   + write "$T/Devs/Picasso96Settings" Devs/Picasso96Settings \
   + write ../eth/megamiga-eth.device Devs/Networks/megamiga-eth.device \
   + write ../eth/ethtest C/ethtest \
   + write ../eth/roadshow/MegamigaEth Roadshow/MegamigaEth \
   + write ../eth/roadshow/routes Roadshow/routes \
   + write ../eth/roadshow/name_resolution Roadshow/name_resolution \
   + write ../share/MegamigaFS L/MegamigaFS \
   + write ../share/ShareInfo C/ShareInfo \
   + write ../share/dummy.device Devs/dummy.device \
   + write ../share/SD Devs/DOSDrivers/SD \
   + write ../share/MountList Devs/MountList
"$X" "$A" list

Megamiga Drivers
================

The Amiga side of Megamiga, the Amiga core for the MEGA65: the drivers for
its graphics card, its network card and the SDCard: shared folder, and
Megamiga.guide, the user guide (double-click it, or read it with MultiView).

Install
-------
Double-click "Install-Megamiga". The Installer lets you choose the parts,
checks your system and asks before it replaces anything. It is the Installer
of your Workbench: newer Workbenches (3.1.4, 3.2, 3.9) install it with the
system - 3.2 in SYS:System. Workbench 3.1 has it only on its Install3.1 disk:
copy the Installer from there to your C: drawer first, or install by hand as
described below.

What is on this disk
--------------------
  Libs/Picasso96/Megamiga.card      graphics card driver (Picasso96)
  Devs/Monitors/Megamiga(.info)     its monitor file
  Devs/Picasso96Settings            the "Megamiga:" screen modes
  Devs/Networks/megamiga-eth.device network card driver (SANA-II, unit 0)
  C/ethtest                         network card test, no TCP/IP needed
  Roadshow/                         MegamigaEth (DHCP), routes and
                                    name_resolution examples
  L/MegamigaFS                      file system of SDCard:
  Devs/dummy.device                 needed by the SD: mount entry
  Devs/DOSDrivers/SD                mount entry (Kickstart 2.0+)
  Devs/MountList                    mount entry for Kickstart 1.3
  C/ShareInfo                       shows the state of SDCard:
  Megamiga.guide                    the user guide

Installing by hand
------------------
Graphics card (needs Kickstart 3.x, Workbench 3.x, Picasso96 2.0 from
Aminet: driver/video/Picasso96.lha, and a profile with a 68020 or 68040):
  Copy Libs/Picasso96/Megamiga.card   to LIBS:Picasso96/
  Copy Devs/Monitors/Megamiga(.info)  to DEVS:Monitors/
  Copy Devs/Picasso96Settings         to DEVS:  (replaces your screen modes)
  Reboot, then pick a "Megamiga:" mode in Prefs/ScreenMode.
  Coming from Megamiga 0.5.2 or older (the board was called MiSTer there):
  first delete DEVS:Monitors/MiSTer, DEVS:Monitors/MiSTer.info and
  LIBS:Picasso96/MiSTer.card.

Network card (Kickstart 2.04 or newer):
  Copy Devs/Networks/megamiga-eth.device to DEVS:Networks/
  Copy C/ethtest to C:
  Roadshow: copy Roadshow/MegamigaEth to DEVS:NetInterfaces/ (address by
  DHCP; for a fixed address edit it and DEVS:Internet/routes and
  name_resolution). Other stacks: megamiga-eth.device, unit 0.
  Test: "ethtest" shows the card, "ethtest 192.168.1.1" (your router)
  sends an ARP probe and shows the reply.

SDCard: shared folder, Kickstart 2.0 and newer:
  Copy L/MegamigaFS to L:, Devs/dummy.device to DEVS:,
  Devs/DOSDrivers/SD to DEVS:DOSDrivers/ and C/ShareInfo to C:
  "Mount SD:" mounts it at once; after a reboot it is always there.
SDCard: shared folder, Kickstart 1.3:
  Copy L/MegamigaFS to L: and Devs/dummy.device to DEVS:, add the entry
  from Devs/MountList to DEVS:MountList and put "Mount SD:" into
  S:Startup-Sequence.
  The volume shows the /amiga folder of the SD card in the back slot while
  "Mount SDCard" is switched on in the core's menu (Help key).

Credits and licences
--------------------
Megamiga.card: MiSTer's Picasso96 driver for the Minimig (Replay/FPGAArcade
and MiSTer contributors, LGPL 2.1), rebuilt for Megamiga. The monitor file
and the screen modes come from MiSTer_RTG.lha.
megamiga-eth.device and ethtest: based on a314eth.device by Niklas Ekstrom
(CC0).
MegamigaFS: based on MiSTerFileSystem by Alexey Melnikov and a314fs by
Niklas Ekstrom.
The Megamiga parts are licensed under the GNU GPL v3.
Sources: https://github.com/johansmolinski/Megamiga (CORE/rtg, CORE/eth,
CORE/share, CORE/drivers).

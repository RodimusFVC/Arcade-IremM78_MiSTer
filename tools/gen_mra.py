#!/usr/bin/env python3
"""Generate MRAs for the IremM78 core straight from MAME source. Engine: RodimusCoresMaster_MiSTer/tools/mra_lib.py
(its docstring has the release layout, the ioctl index map and the game-ID block).

Usage:
    gen_mra.py <releases_dir> [set ...]      (no sets: every supported set)
    gen_mra.py --check                       every GAME() in DRIVERS accounted for, every ROM_START parsed
    gen_mra.py --rom-budget                  passaudit 5c: block-RAM pages the index-0 map touches vs max-game packing

Index-0 layout (= the dispatcher's Shared ROM blocks, address-only load decode):
    0x00000-0x2FFFF  tiles     3 x 64K bit planes (c0 / c1 / c2), one packed store (banks 128K + 64K)
    0x30000-0x37FFF  maincpu   first 32K of 2.mp.ic29 (the Z80 maps 0000-7FFF; MAME: upper half = 00)
    0x38000-0x3BFFF  audiocpu  first 16K of 1.sp.ic23 (the Z80 maps 0000-3FFF; MAME: upper 48K = 00)
    0x3C000-0x3C1FF  proms     82s129 ic67 + ic69 (palette), own 512-byte block (ROM_PARALLEL)
tiles2 = identical copy of tiles (same CRCs, the second layer's ROM set on the PCB): not loaded, both layers read the
one store. m72_audio = NO_DUMP (empty sockets): no load, the sample port reads 00 (MAME ROMREGION_ERASE00).
"""
import sys
sys.path.insert(0, "/Work/Projects/RodimusCoresMaster_MiSTer/tools")
import mra_lib


class Core(mra_lib.Core):
    RBF = "IremM78"
    DRIVERS = ["m78.cpp"]           # MAME driver files in Useful Information/mame/
    MACRO_HEADERS = []              # headers whose input / ROM macros the drivers use (e.g. konamipt.h)
    # rtl/pll outclk_0 = 48 MHz (3 x the 16 MHz video XTAL); board raster 640 x 448 at 16 MHz pixel (#unverified)
    CLK_HZ, FRAME_HZ = 48_000_000, 16_000_000 / (640 * 448)
    ART_NATIVE = (512, 384)         # MAME's guessed raster (unrotated); the board fixes it. No artwork zip for bj92.
    REGIONS = {                     # MAME region -> (index 0 base, size): the dispatcher's Shared ROM blocks layout
        "tiles":    (0x00000, 0x30000),
        "maincpu":  (0x30000, 0x08000),
        "audiocpu": (0x38000, 0x04000),
        "proms":    (0x3C000, 0x00200),
    }
    REGION_TRUNCATE = {("bj92", "maincpu"), ("bj92", "audiocpu")}   # only the CPU-mapped part of each 64K file
    IGNORED_REGIONS = {"tiles2", "m72_audio"}                       # identical copy of tiles / NO_DUMP sample ROMs
    ROM_PARALLEL = {"proms": "palette PROM lookup every pixel, same clock as the tile-plane fetches and the two "
                             "Z80 program fetches on the packed store's two ports"}
    SUPPORTED = {("bj92", "empty_init"): 1}                         # variant 1 = m78 board (0 = test card)
    ARTWORK = False                     # no artwork zip exists for bj92; the core has no artwork module
    NVRAM = {"bj92": 0x800}         # battery on the main PCB (MAME notes): main RAM E000-E7FF is the NVRAM #unverified
    CTL_BY_MACHINE = {"bj92": {("GAMBLE_TAKE", 0): 5, ("GAMBLE_DEAL", 0): 6}}   # Stand = Btn 1, Hit = Btn 2
    BUTTONS_BY_MACHINE = {"bj92": {1: "Stand", 2: "Hit", 3: "Bet", 4: "Double", 5: "Split", 6: "Bet x10"}}
    DEFAULT_CATEGORY, PLAYERS = "Casino", "1"
    WORKING_HERE = {"bj92"}         # MAME: not working (no dealer unit); here the board's dealer stand-in plays it
    HISCORE_INIT_FRAME = {}         # reference set -> MAME frame its hiscore.dat ranges hold their defaults
    FOUR_PLAYERS = True             # the top level feeds players 3 / 4 (joystick_2 / joystick_3, 7-bit control ids)
    PORT_SLOTS = 6                  # input port slots in the game-ID block: 8 with top level NP = 8 (README)


    # The program reads these (Claude/iremm78_core_2026-12-10.md): IN1 bit 2 = Bet (+1), bit 4 = Double, bit 5 = Split,
    # bit 7 = Bet x10, all active high (MAME lists bits 2-7 as DIPs); IN0 bit 5 = the coin switch (the board turns a press
    # into the coin mech's bit 4 / bit 5 sequence); DSW1 bit 3 = 1: the seat only shows the betting screen while bets
    # are closed (no bet can be placed: display-only), 0: normal play -> DIP "Bet Window", default Free; bit 4 = clear
    # the meters at power-up.
    IN1_BUTTONS = {0x04: "BUTTON3", 0x10: "BUTTON4", 0x20: "BUTTON5", 0x80: "BUTTON6"}

    def port_fixup(self, g, ports):
        out = dict(ports)
        if "IN1" in out:
            nf = []
            for f in out["IN1"]:
                if f["mask"] in self.IN1_BUTTONS:
                    nf.append(dict(mask=f["mask"], kind="input", default=0, type=self.IN1_BUTTONS[f["mask"]], player=1,
                                   name=None, settings=[], fourway=False))
                elif f["kind"] == "dip":
                    nf.append(dict(mask=f["mask"], kind="unused", default=0))
                else:
                    nf.append(f)
            out["IN1"] = nf
        if "IN0" in out:
            out["IN0"] = [dict(f, mask=f["mask"] & ~0x20, default=f["default"] & ~0x20) for f in out["IN0"]
                          if f["mask"] & ~0x20] + [dict(mask=0x20, kind="input", default=0, type="COIN1", player=0,
                                                        name=None, settings=[], fourway=False)]
        if "DSW1" in out:
            nf = [f for f in out["DSW1"] if not f["mask"] & 0x18]
            nf.append(dict(mask=0x08, kind="dip", default=0x00, name="Bet Window", settings=[(0x00, "Free"), (0x08, "Dealer")]))
            nf.append(dict(mask=0x10, kind="dip", default=0x00, name="Clear Meters", settings=[(0x00, "Off"), (0x10, "On")]))
            out["DSW1"] = nf
        return out


if __name__ == "__main__":
    Core().main(sys.argv)

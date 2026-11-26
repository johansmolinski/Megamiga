----------------------------------------------------------------------------------
-- Amiga 500 for MEGA65 (AExp)
--
-- MEGA65 main file that contains the whole machine
--
-- The Amiga's memories live here as BRAM, dual-ported between the core
-- (28.375 MHz, port A) and QNICE (50 MHz falling edge, port B):
--   2 x 256K x 8  Chip RAM  (512 KB)   QNICE device 0x0101
--   2 x 256K x 8  Slow RAM  (512 KB)   QNICE device 0x0102
--   2 x 128K x 8  Kickstart (256 KB)   QNICE device 0x0100 (mandatory auto-load)
-- Each memory is split into two 8-bit lanes: lane U = data bits 15:8 = the
-- byte at the even (big-endian first) address, lane L = bits 7:0 = odd byte.
-- A raw Kickstart ROM dump streamed byte-by-byte by the QNICE Shell therefore
-- lands correctly without any byte swapping.
--
-- The core side is the BANKED word address from minimig_sram_bridge.v
-- (see CORE/Minimig_MiSTerMEGA65/rtl/minimig_sram_bridge.v:70-74):
--   chip 512 KB at ram_addr(22:19)="0000"
--   slow 512 KB at ram_addr(22:19)="1000"  (CPU $C00000-$C7FFFF)
--   kick 256 KB at ram_addr(22:19)="1111"  (CPU $F80000-$FFFFFF, bit 18
--                                           ignored = F8/FC mirror)
--
-- Based on the MiSTer2MEGA65 framework template, done by sy2002 and MJoergen
-- in 2022 and licensed under GPL v3.
-- Amiga 500 port (AExp) done by sy2002 in 2026.
----------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library work;
use work.globals.all;
use work.types_pkg.all;
use work.video_modes_pkg.all;
use work.physical_fdd_pkg.all;
use work.qnice_csr_pkg.all;
use work.sdhost_pkg.all;

entity MEGA65_Core is
generic (
   G_BOARD : string                                         -- Which platform are we running on.
);
port (
   --------------------------------------------------------------------------------------------------------
   -- QNICE Clock Domain
   --------------------------------------------------------------------------------------------------------

   -- Get QNICE clock from the framework: for the vdrives as well as for RAMs and ROMs
   qnice_clk_i             : in  std_logic;
   qnice_rst_i             : in  std_logic;

   -- Video and audio mode control
   qnice_dvi_o             : out std_logic;              -- 0=HDMI (with sound), 1=DVI (no sound)
   qnice_video_mode_o      : out video_mode_type;        -- Defined in video_modes_pkg.vhd
   qnice_osm_cfg_scaling_o : out std_logic_vector(8 downto 0);
   qnice_scandoubler_o     : out std_logic;              -- 0 = no scandoubler, 1 = scandoubler
   qnice_audio_mute_o      : out std_logic;
   qnice_audio_filter_o    : out std_logic;
   qnice_zoom_crop_o       : out std_logic;
   qnice_ascal_mode_o      : out std_logic_vector(1 downto 0);
   qnice_ascal_polyphase_o : out std_logic;
   qnice_ascal_triplebuf_o : out std_logic;
   qnice_retro15kHz_o      : out std_logic;              -- 0 = normal frequency, 1 = retro 15 kHz frequency
   qnice_csync_o           : out std_logic;              -- 0 = normal HS/VS, 1 = Composite Sync

   -- Flip joystick ports
   qnice_flip_joyports_o   : out std_logic;

   -- On-Screen-Menu selections
   qnice_osm_control_i     : in  std_logic_vector(255 downto 0);

   -- QNICE general purpose register
   qnice_gp_reg_i          : in  std_logic_vector(255 downto 0);

   -- Core-specific devices
   qnice_dev_id_i          : in  std_logic_vector(15 downto 0);
   qnice_dev_addr_i        : in  std_logic_vector(27 downto 0);
   qnice_dev_data_i        : in  std_logic_vector(15 downto 0);
   qnice_dev_data_o        : out std_logic_vector(15 downto 0);
   qnice_dev_ce_i          : in  std_logic;
   qnice_dev_we_i          : in  std_logic;
   qnice_dev_wait_o        : out std_logic;

   --------------------------------------------------------------------------------------------------------
   -- HyperRAM Clock Domain
   --------------------------------------------------------------------------------------------------------

   hr_clk_i                : in  std_logic;
   hr_rst_i                : in  std_logic;
   hr_core_write_o         : out std_logic;
   hr_core_read_o          : out std_logic;
   hr_core_address_o       : out std_logic_vector(31 downto 0);
   hr_core_writedata_o     : out std_logic_vector(15 downto 0);
   hr_core_byteenable_o    : out std_logic_vector( 1 downto 0);
   hr_core_burstcount_o    : out std_logic_vector( 7 downto 0);
   hr_core_readdata_i      : in  std_logic_vector(15 downto 0);
   hr_core_readdatavalid_i : in  std_logic;
   hr_core_waitrequest_i   : in  std_logic;
   hr_high_i               : in  std_logic;  -- Core is too fast
   hr_low_i                : in  std_logic;  -- Core is too slow

   --------------------------------------------------------------------------------------------------------
   -- Video Clock Domain
   --------------------------------------------------------------------------------------------------------

   video_clk_o             : out std_logic;
   video_rst_o             : out std_logic;
   video_ce_o              : out std_logic;
   video_ce_ovl_o          : out std_logic;
   video_red_o             : out std_logic_vector(7 downto 0);
   video_green_o           : out std_logic_vector(7 downto 0);
   video_blue_o            : out std_logic_vector(7 downto 0);
   video_vs_o              : out std_logic;
   video_hs_o              : out std_logic;
   video_hblank_o          : out std_logic;
   video_vblank_o          : out std_logic;
   video_fl_o              : out std_logic;  -- interlace field flag for ascal weave deinterlacing

   -- M2M-UPSTREAM rtg-framebuffer (Megamiga 2026-10-09): the RTG graphics card - ascal shows
   -- the framebuffer in HyperRAM instead of the Amiga picture while fb_ena_o = '1' (HDMI only:
   -- the analog output keeps the Amiga picture). Core clock domain, slowly changing.
   fb_ena_o                : out std_logic;
   fb_hsize_o              : out std_logic_vector(11 downto 0);
   fb_vsize_o              : out std_logic_vector(11 downto 0);
   fb_format_o             : out std_logic_vector( 5 downto 0);
   fb_base_o               : out std_logic_vector(31 downto 0);  -- HyperRAM byte address
   fb_stride_o             : out std_logic_vector(13 downto 0);
   fb_pal_clk_o            : out std_logic;
   fb_pal_a_o              : out std_logic_vector( 7 downto 0);
   fb_pal_dw_o             : out std_logic_vector(23 downto 0);
   fb_pal_wr_o             : out std_logic;
   fb_pal_dr_i             : in  std_logic_vector(23 downto 0) := (others => '0');

   --------------------------------------------------------------------------------------------------------
   -- Core Clock Domain
   --------------------------------------------------------------------------------------------------------

   clk_i                   : in  std_logic;              -- 100 MHz clock

   -- Share clock and reset with the framework
   main_clk_o              : out std_logic;              -- CORE's 28.375 MHz clock
   main_rst_o              : out std_logic;              -- CORE's reset, synchronized

   -- M2M's reset manager provides 2 signals:
   --    m2m:   Reset the whole machine: Core and Framework
   --    core:  Only reset the core
   main_reset_m2m_i        : in  std_logic;
   main_reset_core_i       : in  std_logic;

   main_pause_core_i       : in  std_logic;

   -- On-Screen-Menu selections
   main_osm_control_i      : in  std_logic_vector(255 downto 0);

   -- QNICE general purpose register converted to main clock domain
   main_qnice_gp_reg_i     : in  std_logic_vector(255 downto 0);

   -- Audio output (Signed PCM)
   main_audio_left_o       : out signed(15 downto 0);
   main_audio_right_o      : out signed(15 downto 0);

   -- M2M Keyboard interface (incl. power led and drive led)
   main_kb_key_num_i       : in  integer range 0 to 79;  -- cycles through all MEGA65 keys
   main_kb_key_pressed_n_i : in  std_logic;              -- low active: debounced feedback: is kb_key_num_i pressed right now?
   main_kb_key_raw_n_i     : in  std_logic;              -- the same, also while the OSM is open (M2M osm-hotkey)
   main_power_led_o        : out std_logic;
   main_power_led_col_o    : out std_logic_vector(23 downto 0);
   main_drive_led_o        : out std_logic;
   main_drive_led_col_o    : out std_logic_vector(23 downto 0);

   -- OSM-open key selection (issue #8): the core decodes the "OSM: %s" radio and
   -- tells the framework's m2m_keyb which key(s) drive the menu-open bit
   -- (qnice_keys bit 7). Threaded core->framework->m2m_keyb, exactly like video_fl_o.
   osm_key_a_o             : out integer range 0 to 79;
   osm_key_b_o             : out integer range 0 to 79;
   osm_combo_o             : out std_logic;
   -- Megamiga (M2M-UPSTREAM osm-hotkey): '1' = the menu key must not open the menu now
   -- (CTRL+MEGA are held: CTRL+MEGA+HELP is the cartridge's freeze button)
   osm_block_o             : out std_logic;

   -- Joysticks and paddles input
   main_joy_1_up_n_i       : in  std_logic;
   main_joy_1_down_n_i     : in  std_logic;
   main_joy_1_left_n_i     : in  std_logic;
   main_joy_1_right_n_i    : in  std_logic;
   main_joy_1_fire_n_i     : in  std_logic;
   main_joy_1_up_n_o       : out std_logic;
   main_joy_1_down_n_o     : out std_logic;
   main_joy_1_left_n_o     : out std_logic;
   main_joy_1_right_n_o    : out std_logic;
   main_joy_1_fire_n_o     : out std_logic;
   main_joy_2_up_n_i       : in  std_logic;
   main_joy_2_down_n_i     : in  std_logic;
   main_joy_2_left_n_i     : in  std_logic;
   main_joy_2_right_n_i    : in  std_logic;
   main_joy_2_fire_n_i     : in  std_logic;
   main_joy_2_up_n_o       : out std_logic;
   main_joy_2_down_n_o     : out std_logic;
   main_joy_2_left_n_o     : out std_logic;
   main_joy_2_right_n_o    : out std_logic;
   main_joy_2_fire_n_o     : out std_logic;

   main_pot1_x_i           : in  std_logic_vector(7 downto 0);
   main_pot1_y_i           : in  std_logic_vector(7 downto 0);
   main_pot2_x_i           : in  std_logic_vector(7 downto 0);
   main_pot2_y_i           : in  std_logic_vector(7 downto 0);
   main_rtc_i              : in  std_logic_vector(64 downto 0);

   -- CBM-488/IEC serial port
   iec_reset_n_o           : out std_logic;
   iec_atn_n_o             : out std_logic;
   iec_clk_en_o            : out std_logic;
   iec_clk_n_i             : in  std_logic;
   iec_clk_n_o             : out std_logic;
   iec_data_en_o           : out std_logic;
   iec_data_n_i            : in  std_logic;
   iec_data_n_o            : out std_logic;
   iec_srq_en_o            : out std_logic;
   iec_srq_n_i             : in  std_logic;
   iec_srq_n_o             : out std_logic;

   -- MEGA65 internal floppy drive (Hardware Floppy feature): the 34-pin
   -- connector, threaded as plain wires from the board tops (M2M-UPSTREAM
   -- floppy-pins; the C64MEGA65 issue-#90 pattern). All active low. Drive B
   -- (f_motorb/f_selectb) stays tied '1' at the top level; the WRITE pins
   -- f_wdata/f_wgate are driven by physical_fdd_writer since WIP-V2-A9.
   f_wdata_o               : out std_logic;
   f_wgate_o               : out std_logic;
   f_motora_o              : out std_logic;
   f_selecta_o             : out std_logic;
   f_side1_o               : out std_logic;
   f_stepdir_o             : out std_logic;
   f_step_o                : out std_logic;
   f_density_o             : out std_logic;
   f_index_i               : in  std_logic;
   f_track0_i              : in  std_logic;
   f_writeprotect_i        : in  std_logic;
   f_rdata_i               : in  std_logic;
   f_diskchanged_i         : in  std_logic;

   -- SDRAM (R4/R5/R6 only: IS42S16320F, 32M x 16): the 8 MB Zorro II Fast RAM,
   -- threaded as plain wires from the board tops (M2M-UPSTREAM sdram-pins, the
   -- floppy-pins pattern). The R3 top has no SDRAM and leaves these unconnected;
   -- the R3 build then also ignores the Fast RAM menu bit (see C_HAS_SDRAM).
   sdram_clk_o             : out   std_logic;
   sdram_cke_o             : out   std_logic;
   sdram_ras_n_o           : out   std_logic;
   sdram_cas_n_o           : out   std_logic;
   sdram_we_n_o            : out   std_logic;
   sdram_cs_n_o            : out   std_logic;
   sdram_ba_o              : out   std_logic_vector(1 downto 0);
   sdram_a_o               : out   std_logic_vector(12 downto 0);
   sdram_dqml_o            : out   std_logic;
   sdram_dqmh_o            : out   std_logic;
   sdram_dq_io             : inout std_logic_vector(15 downto 0);

   -- PMOD headers (R4/R5/R6 only): the Amiga serial port on PMOD1, threaded as
   -- plain wires from the board tops (M2M-UPSTREAM pmod-pins, the floppy-pins
   -- pattern). All pins stay high-Z and both headers unpowered unless the
   -- "Serial port on PMOD" menu item is on. The R3 top leaves these unconnected.
   p1lo_io                 : inout std_logic_vector(3 downto 0);
   p1hi_io                 : inout std_logic_vector(3 downto 0);
   p2lo_io                 : inout std_logic_vector(3 downto 0);
   p2hi_io                 : inout std_logic_vector(3 downto 0);
   pmod1_en_o              : out   std_logic;
   pmod2_en_o              : out   std_logic;

   -- Ethernet PHY KSZ8081: the network card (eth_card.vhd), threaded as plain wires from the
   -- board tops (M2M-UPSTREAM eth-pins, the floppy-pins pattern); the R3 top routes them too
   -- (Megamiga, November 2026).
   eth_clock_o             : out   std_logic;
   eth_led2_o              : out   std_logic;
   eth_mdc_o               : out   std_logic;
   eth_mdio_io             : inout std_logic;
   eth_reset_o             : out   std_logic;
   eth_rxd_i               : in    std_logic_vector(1 downto 0) := "00";
   eth_rxdv_i              : in    std_logic := '0';
   eth_rxer_i              : in    std_logic := '0';
   eth_txd_o               : out   std_logic_vector(1 downto 0);
   eth_txen_o              : out   std_logic;

   -- The engine port of the SD host controller (M2M-UPSTREAM sd-host, sdhost_pkg; QNICE
   -- clock domain): the IDE board's sector engine streams HDF sectors through it
   sd_eng_i                : in    std_logic_vector(63 downto 0) := (others => '0');
   sd_eng_o                : out   std_logic_vector(75 downto 0);

   -- C64 Expansion Port (aka Cartridge Port)
   cart_en_o               : out std_logic;  -- Enable port, active high
   cart_phi2_o             : out std_logic;
   cart_dotclock_o         : out std_logic;
   cart_dma_i              : in  std_logic;
   cart_reset_oe_o         : out std_logic;
   cart_reset_i            : in  std_logic;
   cart_reset_o            : out std_logic;
   cart_game_oe_o          : out std_logic;
   cart_game_i             : in  std_logic;
   cart_game_o             : out std_logic;
   cart_exrom_oe_o         : out std_logic;
   cart_exrom_i            : in  std_logic;
   cart_exrom_o            : out std_logic;
   cart_nmi_oe_o           : out std_logic;
   cart_nmi_i              : in  std_logic;
   cart_nmi_o              : out std_logic;
   cart_irq_oe_o           : out std_logic;
   cart_irq_i              : in  std_logic;
   cart_irq_o              : out std_logic;
   cart_roml_oe_o          : out std_logic;
   cart_roml_i             : in  std_logic;
   cart_roml_o             : out std_logic;
   cart_romh_oe_o          : out std_logic;
   cart_romh_i             : in  std_logic;
   cart_romh_o             : out std_logic;
   cart_ctrl_oe_o          : out std_logic; -- 0 : tristate (i.e. input), 1 : output
   cart_ba_i               : in  std_logic;
   cart_rw_i               : in  std_logic;
   cart_io1_i              : in  std_logic;
   cart_io2_i              : in  std_logic;
   cart_ba_o               : out std_logic;
   cart_rw_o               : out std_logic;
   cart_io1_o              : out std_logic;
   cart_io2_o              : out std_logic;
   cart_addr_oe_o          : out std_logic; -- 0 : tristate (i.e. input), 1 : output
   cart_a_i                : in  unsigned(15 downto 0);
   cart_a_o                : out unsigned(15 downto 0);
   cart_data_oe_o          : out std_logic; -- 0 : tristate (i.e. input), 1 : output
   cart_d_i                : in  unsigned( 7 downto 0);
   cart_d_o                : out unsigned( 7 downto 0)
);
end entity MEGA65_Core;

architecture synthesis of MEGA65_Core is

---------------------------------------------------------------------------------------------
-- Clocks and active high reset signals for each clock domain
---------------------------------------------------------------------------------------------

signal main_clk               : std_logic;               -- Core main clock
signal main_clk4x             : std_logic;               -- 113.5 MHz, SDRAM controller
signal main_clkcpu            : std_logic;               -- Megamiga (cpu040): 42.04 MHz, the AP68040
signal main_fram_state        : std_logic_vector(1 downto 0);
signal main_cpu_cacr          : std_logic_vector(3 downto 0);
signal main_dbg_cpu_addr      : std_logic_vector(31 downto 0);   -- Megamiga 0.7 diagnostics
signal main_dbg_cpu_state     : std_logic_vector(7 downto 0);
signal main_dbg_cpu_stall     : std_logic_vector(23 downto 0);
-- Megamiga (cpu040): the AP68040's Fast RAM port, main.vhd -> amiga_sdram.vhd
signal main_fp_req            : std_logic;
signal main_fp_we             : std_logic;
signal main_fp_line           : std_logic;
signal main_fp_addr           : std_logic_vector(25 downto 2);   -- (0.7: 25 = column bit 9)
signal main_fp_be             : std_logic_vector(3 downto 0);
signal main_fp_wdata          : std_logic_vector(31 downto 0);
signal main_fp_rdata          : std_logic_vector(127 downto 0);
signal main_fp_ack            : std_logic;
signal main_c7m               : std_logic;
signal qnice_kick_ce          : std_logic;
signal qnice_kick_wait        : std_logic;
-- Kickstart selector (Memory menu): the M2M CSR of the kick device, window 0xFFFF
signal qnice_kick_dev_ce      : std_logic;
signal qnice_kick_csr         : std_logic;
signal qnice_kick_csr_data    : std_logic_vector(15 downto 0);
signal qnice_kick_csr_wait    : std_logic;
signal qnice_kick_req         : std_logic_vector(3 downto 0);
signal qnice_kick_resp        : std_logic_vector(3 downto 0);
signal qnice_kick_ldng        : std_logic;
signal qnice_kick_len         : std_logic_vector(22 downto 0);   -- Megamiga 0.7: file size (CSR)
signal qnice_kick_1mb         : std_logic;                        -- a 1 MB (AROS) Kickstart
signal main_kick_ldng         : std_logic;
signal main_kick_busy         : std_logic;
-- Megamiga 0.7 NTSC: the standard the core clock runs at (amiga_cold_boot), the SDRAM drain for
-- its switch, and the Amiga's field rate for HDMI (main.vhd), settled in the QNICE clock domain
signal main_ntsc              : std_logic;
signal main_sdram_pause       : std_logic;
signal main_maint_idle        : std_logic;
signal main_sdram_quiet       : std_logic := '0';
signal main_vid60             : std_logic;
signal qnice_vid60_cdc        : std_logic;
signal qnice_vid60_last       : std_logic := '0';
signal qnice_vid60_cnt        : natural range 0 to 5_000_000 := 0;   -- C_RTGV_SETTLE
signal qnice_vid60            : std_logic := '0';
signal main_kick_hold         : std_logic;
-- read-only data of the firmware (m2m-rodata.asm), QNICE device C_DEV_AMIGA_RODATA
signal qnice_rodata_q         : std_logic_vector(15 downto 0);
signal main_rst               : std_logic;

---------------------------------------------------------------------------------------------
-- main_clk (MiSTer core's clock)
---------------------------------------------------------------------------------------------

-- Amiga memory bus (SRAM-style, served by the BRAMs below)
signal main_ram_addr          : std_logic_vector(22 downto 1);  -- banked word address
signal main_ram_wrdata        : std_logic_vector(15 downto 0);
signal main_ram_rddata        : std_logic_vector(15 downto 0);
signal main_chip48            : std_logic_vector(47 downto 0);   -- Megamiga: AGA wide read
signal main_ram_bhe_n         : std_logic;
signal main_ram_ble_n         : std_logic;
signal main_ram_we_n          : std_logic;
signal main_ram_oe_n          : std_logic;

-- 8 MB Zorro II Fast RAM: cpu_wrapper's "ram*" port, served by fastram_sdram
-- below in the same clock domain (no CDC). main_fastram_en is the menu bit gated
-- by the board: R3 has no SDRAM, so there the Amiga never sees the board.
constant C_HAS_SDRAM          : boolean := G_BOARD /= "MEGA65_R3";
function f_sdram_sl(b : string) return std_logic is
begin
   if b = "MEGA65_R3" then return '0'; else return '1'; end if;
end function f_sdram_sl;
constant C_SDRAM_SL           : std_logic := f_sdram_sl(G_BOARD);   -- C_HAS_SDRAM as a bit

-- Megamiga, November 2026: rubber banding on R3 (doc/developers/rubber-band.md): up to 2 MB chip
-- RAM in HyperRAM behind chip_hr.vhd. The Amiga - main.vhd and everything in this file that talks
-- to it - runs on amiga_clk, a gated copy of the free-running rb_clk (clk.vhd); its real-time I/O
-- goes through rb_bridge.vhd's FIFOs, the framework's main_clk signals reach it synchronized.
-- Without rubber banding amiga_clk is main_clk, amiga_rst is main_rst and every bridge is a wire.
constant C_RB_ENABLE          : boolean := C_R3_RUBBER;   -- globals.vhd
constant C_RB                 : boolean := C_RB_ENABLE and not C_HAS_SDRAM;
signal amiga_clk              : std_logic;               -- the Amiga's clock (gated with C_RB)
signal amiga_rst              : std_logic;
signal rb_clk                 : std_logic;               -- the free-running clock (C_RB)
signal rb_rst                 : std_logic;
signal rb_gate                : std_logic;               -- the Amiga takes the next rb_clk edge
signal rb_edge                : std_logic;               -- ... this one (= rb_gate)
signal rb_chip_go             : std_logic;
-- the framework's main_clk signals in the Amiga's clock domain
signal a_osm                  : std_logic_vector(255 downto 0);
signal a_rtc                  : std_logic_vector(64 downto 0);
signal a_reset_m2m            : std_logic;
signal a_reset_core           : std_logic;
signal a_pause                : std_logic;
signal rb_meta_rst            : std_logic_vector(2 downto 0) := (others => '0');
signal rb_sync_rst            : std_logic_vector(2 downto 0) := (others => '0');
-- the real-time inputs, a word per main_clk: key number 7, key pressed 1, joysticks 2 x 5
-- (up, down, left, right, fire), pots 4 x 8, serial RXD and CTS
constant C_RB_IN_W            : natural := 52;
signal rb_rt_in               : std_logic_vector(C_RB_IN_W - 1 downto 0);
signal rb_a_in                : std_logic_vector(C_RB_IN_W - 1 downto 0);
signal a_kb_key_num           : integer range 0 to 79;
signal a_kb_key_pressed_n     : std_logic;
signal a_joy_1                : std_logic_vector(4 downto 0);
signal a_joy_2                : std_logic_vector(4 downto 0);
signal a_pots                 : std_logic_vector(31 downto 0);
signal a_uart_rxd             : std_logic;
signal a_uart_cts_n           : std_logic;
-- the real-time outputs, a word per Amiga clock: video 32 (ce, ce_ovl, R, G, B, vs, hs, hblank,
-- vblank, fl, 60 Hz), Paula's raw audio 32 (left, right, the filters' ce, power LED), LEDs 3,
-- osm_block, serial TXD and RTS
constant C_RB_OUT_W           : natural := 70;
signal rb_a_out               : std_logic_vector(C_RB_OUT_W - 1 downto 0);
signal rb_rt_out              : std_logic_vector(C_RB_OUT_W - 1 downto 0);
signal rb_rt_valid            : std_logic;
signal rb_under               : unsigned(15 downto 0);
-- the FIFOs and the lag budget: in-level + out-level = G_DELAY, also after an underflow (rb_bridge
-- restarts the reader only with the backlog gone, 2026-11-04), so the depth needs only a margin
-- above it. 2026-11-04: 8192 of 16K still underflowed in Workbench with the prefetch (bursts of
-- blitter misses at the top of the field)
constant C_RB_DEPTH_LOG2      : natural := 14;
constant C_RB_DELAY           : natural := 2 ** C_RB_DEPTH_LOG2 - 512;   -- 15872 = 559 us
signal rb_minlvl              : unsigned(C_RB_DEPTH_LOG2 downto 0);
signal rb_stall               : unsigned(31 downto 0) := (others => '0');   -- rb_clk clocks with chip_hr's go = '0'
signal rb_lagmax              : unsigned(23 downto 0);
signal rb_lagclr              : std_logic := '0';
signal rb_lagwin              : unsigned(25 downto 0) := (others => '0');   -- 1.36 s windows
signal rb_lagsnap             : unsigned(15 downto 0) := (others => '0');   -- the last window's max lag / 16
signal a_video_ce             : std_logic;
signal a_video_ce_ovl         : std_logic;
signal a_video_red            : std_logic_vector(7 downto 0);
signal a_video_green          : std_logic_vector(7 downto 0);
signal a_video_blue           : std_logic_vector(7 downto 0);
signal a_video_vs             : std_logic;
signal a_video_hs             : std_logic;
signal a_video_hblank         : std_logic;
signal a_video_vblank         : std_logic;
signal a_video_fl             : std_logic;
signal a_flt_audio_l          : signed(15 downto 0);     -- main.vhd's filtered audio
signal a_flt_audio_r          : signed(15 downto 0);
signal a_aud_raw_l            : std_logic_vector(14 downto 0);
signal a_aud_raw_r            : std_logic_vector(14 downto 0);
signal a_aud_ce               : std_logic;
signal a_osm_block            : std_logic;
signal a_uart_txd             : std_logic;
signal a_uart_rts_n           : std_logic;
signal rt_vid60               : std_logic;
signal rt_fdd_led             : std_logic;
signal rt_adf_any_dirty       : std_logic;
signal rt_hd_led              : std_logic;
signal rt_audio_l             : signed(15 downto 0);
signal rt_audio_r             : signed(15 downto 0);
signal rt_aud_ce              : std_logic;
-- chip RAM in HyperRAM (chip_hr.vhd, rb_clk): the chipset port as chip_hr sees it (the cold-boot
-- scrub owns it while amiga_chip_scrub), its answer, and its HyperRAM master
signal ch_ram_addr            : std_logic_vector(22 downto 1);
signal ch_ram_wrdata          : std_logic_vector(15 downto 0);
signal ch_ram_bhe_n           : std_logic;
signal ch_ram_ble_n           : std_logic;
signal ch_ram_we_n            : std_logic;
signal ch_ram_oe_n            : std_logic;
signal ch_ram_rddata          : std_logic_vector(15 downto 0);
signal ch_chip48              : std_logic_vector(47 downto 0);
signal ch_hr_addr             : std_logic_vector(22 downto 1);   -- the HyperRAM word
signal ch_valid               : std_logic;                       -- a chip or slow RAM bank
signal ch_hr_we_n             : std_logic;
signal ch_hr_oe_n             : std_logic;
signal ch_hr_rddata           : std_logic_vector(15 downto 0);
-- Megamiga, November 2026 (R3): the HyperRAM side's reset in the Amiga's domains. The framework
-- resets the HyperRAM controller, its arbiter and every avm_fifo's hr_clk half (hr_rst) on BOTH reset
-- buttons (reset_m2m_n and reset_core_n), but chip_hr and amiga_mem_r3 only saw the clock-generator
-- reset: a read in flight at the reset never got its data, chip_hr held go low for ever, the Amiga's
-- clock stopped, and amiga_mem_r3 (stuck in S_FILL) stopped draining the Kickstart FIFO, so the
-- Shell stalled on its wait line after a long reset (R3 board, build rb-e, 2026-11-06).
signal ch_rst                 : std_logic := '1';        -- chip_hr + its avm_fifo (rb_clk)
signal r3_mem_rst             : std_logic := '1';        -- amiga_mem_r3 (amiga_clk)
signal ch_hr_chip48           : std_logic_vector(47 downto 0);
signal ch_avm_write           : std_logic;
signal ch_avm_read            : std_logic;
signal ch_avm_address         : std_logic_vector(31 downto 0);
signal ch_avm_writedata       : std_logic_vector(15 downto 0);
signal ch_avm_byteenable      : std_logic_vector(1 downto 0);
signal ch_avm_burstcount      : std_logic_vector(7 downto 0);
signal ch_avm_readdata        : std_logic_vector(15 downto 0);
signal ch_avm_readdatavalid   : std_logic;
signal ch_avm_waitrequest     : std_logic;
signal hr_ch_avm_write        : std_logic;
signal hr_ch_avm_read         : std_logic;
signal hr_ch_avm_address      : std_logic_vector(31 downto 0);
signal hr_ch_avm_writedata    : std_logic_vector(15 downto 0);
signal hr_ch_avm_byteenable   : std_logic_vector(1 downto 0);
signal hr_ch_avm_burstcount   : std_logic_vector(7 downto 0);
signal hr_ch_avm_readdata     : std_logic_vector(15 downto 0);
signal hr_ch_avm_readdatavalid : std_logic;
signal hr_ch_avm_waitrequest  : std_logic;
signal ch_n_read              : unsigned(31 downto 0);
signal ch_n_miss              : unsigned(31 downto 0);
signal ch_n_pfhit            : unsigned(31 downto 0);
signal ch_n_flush             : unsigned(31 downto 0);
-- ide_board's diagnostics counters 12/13 (IDE_DIAG firmware: on the debug UART): the CPU's
-- address/state/stall, or with rubber banding the underflows, the lowest out-FIFO level since the
-- reset and chip_hr's line fills
signal main_dbg_word          : std_logic_vector(63 downto 0);
signal a_rb_stat              : std_logic_vector(28 downto 0);
signal main_fastram_en        : std_logic;
signal main_fram_sel          : std_logic;
signal main_fram_we           : std_logic;
signal main_fram_addr         : std_logic_vector(25 downto 1);   -- SDRAM word address (0.7: 25 = column bit 9)
signal main_cpu_020           : std_logic;                       -- Megamiga: a 32-bit CPU (68020 or 68040)
signal main_cpu_040           : std_logic;                       -- Megamiga: the 68040 (AP68040), not TG68K
signal main_z3_ram            : std_logic;                       -- Megamiga: 16 MB Zorro III board
signal main_z3b_ram           : std_logic;                       -- Megamiga 0.7: 32 MB Zorro III board
signal main_gayle             : std_logic;                       -- Megamiga 0.7: IDE as the Gayle
signal main_ide_none          : std_logic;                       -- Megamiga 0.7: no hard disk controller
signal main_rtg_card          : std_logic;                       -- Megamiga 0.7: the graphics card is in
signal main_eth_card          : std_logic;                       -- Megamiga 0.7: the network card is in
signal main_ide_irq           : std_logic;                       -- Megamiga 0.7: Gayle IDE interrupt
signal main_chipset           : std_logic_vector(1 downto 0);    -- Megamiga: 00 OCS, 01 ECS, 10 AGA
signal main_chip_size         : std_logic_vector(1 downto 0);    -- Megamiga: 00 512K, 01 1M, 11 2M chip RAM

-- Megamiga: freezer cartridges (HRTmon built in, Action Replay III with its own ROM)
signal main_cart_hrt_sel      : std_logic;                       -- the profile's radio: HRTmon
signal main_cart_ar3_sel      : std_logic;                       -- the profile's radio: AR3
signal main_cart_req          : std_logic_vector(1 downto 0);    -- 00 none, 01 HRTmon, 10 AR3 (with ROM)
signal main_cart_type         : std_logic_vector(1 downto 0);    -- what is plugged in (amiga_cold_boot)
signal main_cart_hrtmon       : std_logic;                       -- main_cart_type decoded
signal main_cart_ar3          : std_logic;
signal main_cart_init         : std_logic;
signal main_cart_busy         : std_logic;
signal main_ar3_ok            : std_logic;                       -- a complete 256 KB AR3 ROM is loaded
signal main_ar3_ldng          : std_logic;
signal main_frz_t             : std_logic;                       -- menu freeze toggle (from QNICE)
signal main_frz_d             : std_logic := '0';
signal main_frz_cnt           : unsigned(16 downto 0) := (others => '0');
signal main_menu_freeze       : std_logic := '0';                -- the menu's freeze, ~4.6 ms
signal qnice_ar3_ce           : std_logic;                       -- AR3 ROM bytes into amiga_sdram
signal qnice_ar3_dev_ce       : std_logic;
signal qnice_ar3_csr          : std_logic;
signal qnice_ar3_csr_data     : std_logic_vector(15 downto 0);
signal qnice_ar3_csr_wait     : std_logic;
signal qnice_ar3_req          : std_logic_vector(3 downto 0);
signal qnice_ar3_resp         : std_logic_vector(3 downto 0);
signal qnice_ar3_ldng         : std_logic;
signal qnice_ar3_ok           : std_logic := '0';
signal qnice_ar3_bad          : std_logic := '0';
signal qnice_frz_t            : std_logic := '0';
signal main_slow_ram          : std_logic;                       -- Megamiga: 512 KB Slow RAM present
signal main_fram_uds_n        : std_logic;
signal main_fram_lds_n        : std_logic;
signal main_fram_wrdata       : std_logic_vector(15 downto 0);
signal main_fram_rddata       : std_logic_vector(15 downto 0);
signal main_fram_ready        : std_logic;
-- Megamiga: the RTG board memory ($02xxxxxx, 68020) is a fram_* cycle that goes to HyperRAM
-- (rtg_vram) instead of the SDRAM; the SDRAM port only sees the others
signal main_fram_rtg          : std_logic;
signal main_sdram_fram_sel    : std_logic;
signal main_sdram_rddata      : std_logic_vector(15 downto 0);
signal main_sdram_ready       : std_logic;
-- Megamiga, November 2026 (R3): the outputs of amiga_sdram, rtg_vram and rtg_blitter, and of
-- amiga_mem_r3, before C_HAS_SDRAM selects (the instances keep their names on every board)
signal sd_ram_rddata, sd_fram_rddata                 : std_logic_vector(15 downto 0);
signal sd_chip48                                     : std_logic_vector(47 downto 0);
signal sd_fram_ready, sd_kick_wait, sd_kick_busy     : std_logic;
signal sd_maint_idle, sd_cart_busy, sd_fp_ack        : std_logic;
signal sd_dm_ack                                     : std_logic;
signal sd_fp_rdata                                   : std_logic_vector(127 downto 0);
signal r3_ram_rddata, r3_fram_rddata                 : std_logic_vector(15 downto 0) := (others => '0');
signal r3_chip48                                     : std_logic_vector(47 downto 0) := (others => '0');
signal r3_fram_ready, r3_kick_wait, r3_kick_busy     : std_logic := '0';
signal r3_maint_idle                                 : std_logic := '1';
signal r3_avm_write, r3_avm_read                     : std_logic := '0';
signal r3_avm_address                                : std_logic_vector(31 downto 0) := (others => '0');
signal r3_avm_writedata                              : std_logic_vector(15 downto 0) := (others => '0');
signal r3_avm_byteenable                             : std_logic_vector(1 downto 0) := (others => '0');
signal r3_avm_burstcount                             : std_logic_vector(7 downto 0) := (others => '0');
signal rtg_avm_write, rtg_avm_read                   : std_logic;
signal rtg_avm_address                               : std_logic_vector(31 downto 0);
signal rtg_avm_writedata                             : std_logic_vector(15 downto 0);
signal rtg_avm_byteenable                            : std_logic_vector(1 downto 0);
signal rtg_avm_burstcount                            : std_logic_vector(7 downto 0);
signal blt_dout                                      : std_logic_vector(15 downto 0);
signal blt_busy, blt_flush                           : std_logic;
signal blt_avm_write, blt_avm_read                   : std_logic;
signal blt_avm_address                               : std_logic_vector(31 downto 0);
signal blt_avm_writedata                             : std_logic_vector(15 downto 0);
signal blt_avm_byteenable                            : std_logic_vector(1 downto 0);
signal blt_avm_burstcount                            : std_logic_vector(7 downto 0);
signal main_vram_rddata       : std_logic_vector(15 downto 0);
signal main_vram_ready        : std_logic;
signal main_vram_rst          : std_logic;
signal main_vram_avm_write    : std_logic;
signal main_vram_avm_read     : std_logic;
signal main_vram_avm_address  : std_logic_vector(31 downto 0);
signal main_vram_avm_writedata : std_logic_vector(15 downto 0);
signal main_vram_avm_byteenable : std_logic_vector(1 downto 0);
signal main_vram_avm_burstcount : std_logic_vector(7 downto 0);
signal main_vram_avm_readdata : std_logic_vector(15 downto 0);
signal main_vram_avm_readdatavalid : std_logic;
signal main_vram_avm_waitrequest : std_logic;
signal hr_vram_avm_write      : std_logic;
signal hr_vram_avm_read       : std_logic;
signal hr_vram_avm_address    : std_logic_vector(31 downto 0);
signal hr_vram_avm_writedata  : std_logic_vector(15 downto 0);
signal hr_vram_avm_byteenable : std_logic_vector(1 downto 0);
signal hr_vram_avm_burstcount : std_logic_vector(7 downto 0);
signal hr_vram_avm_readdata   : std_logic_vector(15 downto 0);
signal hr_vram_avm_readdatavalid : std_logic;
signal hr_vram_avm_waitrequest : std_logic;
-- the RTG registers (MiSTer's rtg.v in main.vhd)
signal main_rtg_format        : std_logic_vector(4 downto 0);
signal main_blt_sel           : std_logic;
signal main_blt_wr            : std_logic;
signal main_blt_rs            : std_logic_vector(7 downto 1);
signal main_blt_din           : std_logic_vector(15 downto 0);
signal main_blt_dout          : std_logic_vector(15 downto 0);
signal main_blt_busy          : std_logic;
signal hr_wcomb_idle          : std_logic;
signal hr_wcomb_flush         : std_logic;
signal hr_vram_quiet          : std_logic;
signal hr_wc_avm_write        : std_logic;
signal hr_wc_avm_read         : std_logic;
signal hr_wc_avm_address      : std_logic_vector(31 downto 0);
signal hr_wc_avm_writedata    : std_logic_vector(15 downto 0);
signal hr_wc_avm_byteenable   : std_logic_vector(1 downto 0);
signal hr_wc_avm_burstcount   : std_logic_vector(7 downto 0);
signal hr_wc_avm_readdata     : std_logic_vector(15 downto 0);
signal hr_wc_avm_readdatavalid : std_logic;
signal hr_wc_avm_waitrequest  : std_logic;
signal hr_blt_avm_write       : std_logic;
signal hr_blt_avm_read        : std_logic;
signal hr_blt_avm_address     : std_logic_vector(31 downto 0);
signal hr_blt_avm_writedata   : std_logic_vector(15 downto 0);
signal hr_blt_avm_byteenable  : std_logic_vector(1 downto 0);
signal hr_blt_avm_burstcount  : std_logic_vector(7 downto 0);
signal hr_blt_avm_readdata    : std_logic_vector(15 downto 0);
signal hr_blt_avm_readdatavalid : std_logic;
signal hr_blt_avm_waitrequest : std_logic;

-- IDE board (ide_board.vhd): cpu_wrapper's ext_* port. Address, direction, strobes and
-- write data are shared with the Fast RAM port above (main_fram_*).
signal main_ide_ena           : std_logic;
signal main_ide_sel           : std_logic;
signal main_ide_rddata        : std_logic_vector(15 downto 0);
signal main_ide_ready         : std_logic;
signal main_ide_rst           : std_logic;
signal main_ide_activity      : std_logic;                -- IDE command running
-- Megamiga 0.7: the IDE data stream between the board and the AP68040's island
signal main_ids_rdy           : std_logic;
signal main_ids_we            : std_logic;
signal main_ids_data          : std_logic_vector(15 downto 0);
signal main_ids_last          : std_logic;
signal main_ids_cons          : std_logic_vector(1 downto 0);
-- Megamiga 0.7: IDE DMA - the Fast RAM map and the board's client of the fp_* slots
signal main_fmap_z2           : std_logic;
signal main_fmap_z3           : std_logic;
signal main_fmap_z3base       : std_logic_vector(7 downto 0);
signal main_fmap_z3b          : std_logic;
signal main_fmap_z3bbase      : std_logic_vector(6 downto 0);
signal ide_dm_req             : std_logic;
signal ide_dm_we              : std_logic;
signal ide_dm_line            : std_logic;
signal ide_dm_addr            : std_logic_vector(25 downto 2);
signal ide_dm_be              : std_logic_vector(3 downto 0);
signal ide_dm_wdata           : std_logic_vector(31 downto 0);
signal ide_dm_ack             : std_logic;
signal main_hd_led            : std_logic := '0';         -- stretched for the drive LED
signal main_hd_led_cnt        : unsigned(20 downto 0) := (others => '0');
constant C_HD_LED_HOLD        : natural := CORE_CLK_SPEED / 20;  -- 50 ms
signal main_iderom_avm_read          : std_logic;
signal main_iderom_avm_address       : std_logic_vector(31 downto 0);
signal main_iderom_avm_readdata      : std_logic_vector(15 downto 0);
signal main_iderom_avm_readdatavalid : std_logic;
signal main_iderom_avm_waitrequest   : std_logic;

-- bank selects (combinational decode of the banked address)
signal main_chip_sel          : std_logic;
signal main_slow_sel          : std_logic;
signal main_kick_sel          : std_logic;

-- registered read-mux select: matches the 1-cycle BRAM read latency
signal main_rd_sel            : std_logic_vector(1 downto 0);   -- 00=chip, 01=slow, 10=kick

-- per-lane read data
signal main_chip_q_u          : std_logic_vector(7 downto 0);
signal main_chip_q_l          : std_logic_vector(7 downto 0);
signal main_slow_q_u          : std_logic_vector(7 downto 0);
signal main_slow_q_l          : std_logic_vector(7 downto 0);
signal main_kick_q_u          : std_logic_vector(7 downto 0);
signal main_kick_q_l          : std_logic_vector(7 downto 0);

-- Amiga-local cold boot for memory-topology changes (Slow RAM / A501). The
-- controller resets only Minimig and uses a short override of Chip RAM port A
-- to invalidate the warm-boot SysBase pointer at $000004-$000007.
signal amiga_cold_reset       : std_logic;
signal amiga_chip_scrub       : std_logic;
signal amiga_chip_scrub_addr  : std_logic_vector(17 downto 0);
signal main_chip_addr         : std_logic_vector(17 downto 0);
signal main_chip_data_u       : std_logic_vector(7 downto 0);
signal main_chip_data_l       : std_logic_vector(7 downto 0);
signal main_chip_wren_u       : std_logic;
signal main_chip_wren_l       : std_logic;

-- LEDs of the emulated Amiga
signal main_pwr_led           : std_logic;
signal main_fdd_led           : std_logic;

-- Master volume: OSM "Volume" radio decoded into a step index (0 = mute .. 20 = 100%)
signal main_volume            : natural range 0 to 20;

-- Stereo crossfeed: OSM "Stereo" radio decoded into MiSTer's aud_mix encoding
signal main_stereo_mix        : std_logic_vector(1 downto 0);

-- ADF floppy: track engine's HyperRAM read port (main_clk side, post avm_cache
-- in main.vhd) and the mount status CDC'd from the QNICE domain
signal main_adf_avm_write         : std_logic;
signal main_adf_avm_read          : std_logic;
signal main_adf_avm_address       : std_logic_vector(31 downto 0);
signal main_adf_avm_writedata     : std_logic_vector(15 downto 0);
signal main_adf_avm_byteenable    : std_logic_vector( 1 downto 0);
signal main_adf_avm_burstcount    : std_logic_vector( 7 downto 0);
signal main_adf_avm_readdata      : std_logic_vector(15 downto 0);
signal main_adf_avm_readdatavalid : std_logic;
signal main_adf_avm_waitrequest   : std_logic;
-- Simulated ADF drives, one bit / byte per Amiga unit (index 0 = df0)
signal main_adf_mounted           : std_logic_vector(2 downto 0);
signal main_adf_tracks            : std_logic_vector(23 downto 0);  -- 3 x 8 bit, unit u at 8u+7 .. 8u
signal main_adf_writable          : std_logic_vector(2 downto 0);
signal main_adf_dirty             : std_logic_vector(2 downto 0);
signal main_adf_any_dirty         : std_logic;
-- Megamiga: the ADF images straight from the SD card (adf_sd.vhd): the track engine's read
-- error flag, the dirty state of the track buffer, the QNICE side, the shared engine port
signal main_adf_avm_rderr         : std_logic;
signal main_adfsd_dirty           : std_logic;
signal qnice_adfsd_ce             : std_logic;
signal qnice_adfsd_map            : std_logic;
signal qnice_adfsd_unit           : std_logic_vector(1 downto 0);
signal qnice_adfsd_data           : std_logic_vector(15 downto 0);
signal qnice_ide_c2q              : t_sd_c2q;
signal qnice_ide_q2c              : t_sd_q2c;
signal qnice_ide_gnt              : std_logic;
signal qnice_adfsd_c2q            : t_sd_c2q;
signal qnice_adfsd_q2c            : t_sd_q2c;
signal qnice_adfsd_req            : std_logic;
signal qnice_adfsd_gnt            : std_logic;
signal main_adf_wr_track          : std_logic_vector(7 downto 0);
signal main_adf_wr_req            : std_logic_vector(2 downto 0);
signal main_adf_wr_ack            : std_logic_vector(2 downto 0);

-- Drive configuration (main_clk side): the decoded Drive Settings radios,
-- the CIA-B taps from minimig, the conditioned real drive status (CDC'd from
-- the 50 MHz front-end below) and the reconstructed word stream to the engine
signal main_drv_mode              : std_logic_vector(5 downto 0);  -- 2 bits per unit, see C_DRV_*
signal main_drv_count             : std_logic_vector(1 downto 0);  -- number of Amiga units minus one
signal main_drv_map               : std_logic_vector(7 downto 0);  -- {count, mode per unit}
signal main_hwf_en                : std_logic;                     -- physical unit exists
signal main_hwf_unit              : std_logic_vector(1 downto 0);  -- physical unit
signal main_adf_en                : std_logic_vector(2 downto 0);  -- unit is a simulated ADF drive
signal main_hwf_ctrl              : std_logic_vector(7 downto 0);  -- {motor_n,sel3..0_n,side,direc,step_n}
signal main_hwf_motor_on          : std_logic_vector(3 downto 0);
signal main_hwf_selected          : std_logic := '0';
signal main_hwf_motor             : std_logic;
signal main_hwf_change_n          : std_logic;
signal main_hwf_wprot_n           : std_logic;
signal main_hwf_track0_n          : std_logic;
signal main_hwf_ready_n           : std_logic;
signal main_hwf_index             : std_logic;
signal main_hwf_present           : std_logic;
signal main_hwf_rd_data           : std_logic_vector(15 downto 0);
signal main_hwf_rd_empty          : std_logic;
signal main_hwf_rd_en             : std_logic;
signal main_hwf_dsksync           : std_logic_vector(15 downto 0);
signal main_hwf_sideinv           : std_logic;                     -- diag side-invert, synced
signal main_hwf_served_gray       : std_logic_vector(15 downto 0); -- engine served-word count (Gray)
signal main_hwf_eng_sig           : std_logic_vector(15 downto 0); -- store-signature pair: engine side
signal main_hwf_eng_ses           : std_logic_vector(7 downto 0);
signal main_hwf_eng_done          : std_logic;
signal main_hwf_eng_c64           : std_logic_vector(15 downto 0);
signal main_hwf_eng_c256          : std_logic_vector(15 downto 0);
signal main_hwf_pau_sig           : std_logic_vector(15 downto 0); -- store-signature pair: Paula side
signal main_hwf_pau_att           : std_logic_vector(7 downto 0);
signal main_hwf_pau_c64           : std_logic_vector(15 downto 0);
signal main_hwf_pau_c256          : std_logic_vector(15 downto 0);
signal main_hwf_pau_tap           : std_logic_vector(127 downto 0);
signal main_hwf_pau_ws            : std_logic;
signal main_hwf_serving           : std_logic;                     -- engine phys_stream (read session open)
signal main_hwf_serving_data      : std_logic;                     -- ... and past the serve-start sync
signal main_hwf_obs_legacy        : std_logic;                     -- DSKBYTR obs A/B (diag 0x35 bit 8), qnice->main
-- WIP-V2-A9: the physical WRITE datapath (engine <-> front end)
signal main_hwf_wr_valid          : std_logic;                     -- engine tap pulse
signal main_hwf_wr_data           : std_logic_vector(15 downto 0);
signal main_hwf_wr_session        : std_logic;                     -- episode level
signal main_hwf_selpin_n          : std_logic := '1';              -- mirror of f_selecta_o
signal main_hwf_wr_abort          : std_logic;                     -- abort level
signal main_hwf_wr_precomp        : std_logic;                     -- precomp for the episode
signal main_hwf_wr_track          : std_logic_vector(7 downto 0);  -- episode track
signal main_hwf_wr_level          : unsigned(2 downto 0);          -- write-FIFO occupancy
signal main_hwf_wr_busy           : std_logic;                     -- writer not IDLE (50M->main)
signal main_hwf_wr_ok             : std_logic;                     -- tab qualified (50M->main)
signal main_hwf_precmode          : std_logic_vector(1 downto 0);  -- 0x7C mode (50M->main)
signal main_fdd_step_n            : std_logic := '1';              -- registered mirrors of the f_step /
signal main_fdd_dir               : std_logic := '1';              -- f_stepdir pins for the diag cyl tracker
constant C_SND_SETTLE   : natural := 1023;   -- 0.7 drive sound: 36 us selected before /DSKCHG is read
constant C_SND_TMR_BITS : natural := 24;     -- probe period 2^24 clocks = 0.59 s
constant C_SND_PRB_BITS : natural := 13;     -- probe length 2^13 clocks = 289 us
signal main_snd_cyl               : natural range 0 to 79 := 0;    -- 0.7 drive sound: where the real head is
signal main_snd_step_q            : std_logic := '1';              -- 0.7 drive sound: the forwarded step, last clock
signal main_snd_pin               : std_logic := '1';              -- 0.7 drive sound: the f_step pin
signal main_snd_disk              : std_logic := '0';              -- 0.7 drive sound: a real disk is in the drive
signal main_snd_settle            : natural range 0 to C_SND_SETTLE := 0;   -- clocks the drive has been selected
signal main_snd_tmr               : unsigned(C_SND_TMR_BITS - 1 downto 0) := (others => '0');   -- probe period
signal main_key_down              : std_logic_vector(0 to 79) := (others => '0');   -- 0.7 key events: the keys held
signal main_key_seq               : unsigned(3 downto 0) := (others => '0');        -- 0.7 key events: counts them
signal main_key_shift             : std_logic := '0';                                -- Shift held at the last one
signal main_key_last              : unsigned(6 downto 0) := (others => '0');        -- its key number
signal qnice_key_event            : std_logic_vector(15 downto 0);                   -- in the QNICE domain
signal main_qnice_rst             : std_logic;  -- QNICE reset synced into main_clk: the
                                                -- front-end FIFO's read-side reset MUST
                                                -- derive from the same event as the
                                                -- write side (Gray-pointer discipline)

---------------------------------------------------------------------------------------------
-- qnice_clk
---------------------------------------------------------------------------------------------

-- write enables and read data of the QNICE side of the Kickstart ROM.
-- NOTE: Chip and Slow RAM deliberately have NO QNICE port: their 256 BRAM
-- tiles are spread over the whole die and the QNICE address bus could not
-- meet the falling-edge half-period (10 ns) to the farthest tiles (first R3
-- run: WNS -0.757 ns on exactly these paths). The kick ROM port (64 tiles)
-- is required for the mandatory ROM auto-load and meets timing.
signal qnice_kick_we_u        : std_logic;
signal qnice_kick_we_l        : std_logic;
signal qnice_kick_q_u         : std_logic_vector(7 downto 0);
signal qnice_kick_q_l         : std_logic_vector(7 downto 0);

-- ADF mount buffer devices 0x0103 / 0x0105 / 0x0106 (three adf_mount_wrapper
-- instances, index 0 = df0). The dirty-track event carries a per-drive request
-- toggle and a SHARED track payload: the engine serves one event at a time, so
-- the payload is stable for the whole round trip of the selected drive.
type t_adf_byte is array (0 to 2) of std_logic_vector( 7 downto 0);
type t_adf_word is array (0 to 2) of std_logic_vector(15 downto 0);
type t_adf_addr is array (0 to 2) of std_logic_vector(31 downto 0);
type t_adf_be   is array (0 to 2) of std_logic_vector( 1 downto 0);

signal qnice_adf_ce           : std_logic_vector(2 downto 0);
signal qnice_adf_data         : t_adf_word;
signal qnice_adf_wait         : std_logic_vector(2 downto 0);
signal qnice_adf_mounted      : std_logic_vector(2 downto 0);
signal qnice_adf_tracks       : t_adf_byte;
signal qnice_adf_write_en     : std_logic_vector(2 downto 0);
signal qnice_adf_any_dirty    : std_logic_vector(2 downto 0);
signal qnice_adf_wrt_track    : std_logic_vector(7 downto 0);
signal qnice_adf_wrt_req      : std_logic_vector(2 downto 0);
signal qnice_adf_wrt_ack      : std_logic_vector(2 downto 0);

-- IDE board: firmware interface (0x0107) and the boot ROM loader (0x0108)
signal qnice_ide_ce           : std_logic;
signal qnice_ide_data         : std_logic_vector(15 downto 0);
signal qnice_ide_wait         : std_logic;
signal qnice_ide1_ce          : std_logic;   -- the slave HDF line: CSR only
signal qnice_shr_ce           : std_logic;   -- the shared folder memory
signal qnice_shr_data         : std_logic_vector(15 downto 0);
signal qnice_ide1_data        : std_logic_vector(15 downto 0);
signal qnice_ide1_wait        : std_logic;
signal qnice_ide1_req_status  : std_logic_vector(3 downto 0);
signal qnice_ide1_resp_status : std_logic_vector(3 downto 0);
signal qnice_ideq_ce          : std_logic;   -- Megamiga 0.7: the quick HDF line: CSR only
signal qnice_ideq_data        : std_logic_vector(15 downto 0);
signal qnice_ideq_wait        : std_logic;
signal qnice_ideq_req_status  : std_logic_vector(3 downto 0);
signal qnice_ideq_resp_status : std_logic_vector(3 downto 0);
signal qnice_iderom_ce        : std_logic;
signal qnice_iderom_data      : std_logic_vector(15 downto 0);
signal qnice_iderom_wait      : std_logic;

-- Hardware Floppy front-end (physical_fdd_top runs on qnice_clk; every
-- magnetic constant is hardware-proven at exactly 50 MHz) + diag device 0x0104
signal qnice_fdd_track0_n     : std_logic;
signal qnice_fdd_wprot_n      : std_logic;
signal qnice_fdd_change_n     : std_logic;
signal qnice_fdd_ready_n      : std_logic;
signal qnice_fdd_index        : std_logic;
signal qnice_fdd_present      : std_logic;
signal qnice_fdd_status       : std_logic_vector(15 downto 0);
signal qnice_fdd_sync         : std_logic_vector(15 downto 0);
signal qnice_fdd_est          : unsigned(11 downto 0);
signal qnice_fdd_level        : unsigned(5 downto 0);
signal qnice_fdd_idxper       : unsigned(31 downto 0);
signal qnice_fdd_idxwid       : unsigned(31 downto 0);
signal qnice_fdd_cnt_index    : unsigned(15 downto 0);
signal qnice_fdd_cnt_sync     : unsigned(15 downto 0);
signal qnice_fdd_cnt_word     : unsigned(15 downto 0);
signal qnice_fdd_cnt_runt     : unsigned(15 downto 0);
signal qnice_fdd_cnt_lol      : unsigned(15 downto 0);
signal qnice_fdd_cnt_drop     : unsigned(15 downto 0);
signal qnice_fdd_data         : std_logic_vector(15 downto 0);
signal qnice_hwf_map3         : std_logic_vector(2 downto 0);  -- {unit[1:0], enable} for diag
signal qnice_fdd_cap_flags    : std_logic_vector(3 downto 0);
signal qnice_fdd_cap_count    : unsigned(15 downto 0);
signal qnice_fdd_cap_words    : t_fdd_cap_words;
signal qnice_fdd_sideinv      : std_logic := '0';              -- diag reg 0x1F bit 0
signal qnice_fdd_rev_mask     : std_logic_vector(10 downto 0);
signal qnice_fdd_rev_caps     : unsigned(7 downto 0);
signal qnice_fdd_rev_lol      : unsigned(7 downto 0);
signal qnice_fdd_fmt_bad      : unsigned(15 downto 0);
-- diag map v7: margin-engine control (reg 0x35), dump nonce, new taps
signal qnice_fdd_ctrl         : std_logic_vector(8 downto 0) := (others => '0');  -- bit 8 = DSKBYTR obs A/B (0x0100)
signal qnice_fdd_dpll_cell    : unsigned(11 downto 0);
-- diag map v10: sync-seam instruments
signal qnice_fdd_realign      : unsigned(15 downto 0);
-- WIP-V2-A9: the write instruments (diag map 0x000D) + the 0x7C register
signal qnice_fdd_precmode     : std_logic_vector(1 downto 0) := "00";
signal qnice_fdd_wr_track     : std_logic_vector(7 downto 0);
signal qnice_fdd_wr_epi       : unsigned(15 downto 0);
signal qnice_fdd_wr_wlast     : unsigned(15 downto 0);
signal qnice_fdd_wr_wtot      : unsigned(15 downto 0);
signal qnice_fdd_wr_glo       : unsigned(15 downto 0);
signal qnice_fdd_wr_ghi       : unsigned(15 downto 0);
signal qnice_fdd_wr_undr      : unsigned(15 downto 0);
signal qnice_fdd_wr_disc      : unsigned(15 downto 0);
signal qnice_fdd_wr_tail      : unsigned(15 downto 0);
signal qnice_fdd_wr_prec      : unsigned(15 downto 0);
signal qnice_fdd_wr_fl79      : std_logic_vector(15 downto 0);
signal qnice_fdd_wr_gopen     : unsigned(15 downto 0);
signal qnice_fdd_wr_reason    : std_logic_vector(7 downto 0);
signal qnice_fdd_wr_ctrl      : std_logic_vector(4 downto 0);
signal qnice_fdd_wr_busy      : std_logic;
signal qnice_fdd_wr_ok        : std_logic;
signal qnice_fdd_wr_ovf       : unsigned(15 downto 0);
signal qnice_fdd_realign_ctx  : std_logic_vector(15 downto 0);
signal qnice_fdd_presync      : t_fdd_cap_words;
signal qnice_fdd_srv_sec      : std_logic_vector(15 downto 0);
signal qnice_fdd_lol_srv      : unsigned(15 downto 0);
signal qnice_fdd_lol_idle     : unsigned(15 downto 0);
signal qnice_fdd_chain_win    : unsigned(15 downto 0);
signal qnice_fdd_frame_stat   : std_logic_vector(3 downto 0);
signal qnice_fdd_clear        : std_logic := '0';              -- 1-cycle strobe (0x35 write, bit 15)
signal qnice_fdd_nonce        : unsigned(15 downto 0) := (others => '0');
signal qnice_fdd_rd0_q        : std_logic := '0';              -- edge filter for the nonce
signal qnice_fdd_uptime       : unsigned(31 downto 0);
signal qnice_fdd_cnt_step     : unsigned(15 downto 0);
signal qnice_fdd_cyl          : unsigned(6 downto 0);
signal qnice_fdd_min_margin   : unsigned(15 downto 0);
signal qnice_fdd_min_est      : unsigned(11 downto 0);
signal qnice_fdd_min_gap      : unsigned(15 downto 0);
signal qnice_fdd_margin_stat  : std_logic_vector(15 downto 0);
signal qnice_fdd_win_opens    : unsigned(15 downto 0);
signal qnice_fdd_gap_count    : unsigned(15 downto 0);
signal qnice_fdd_lol_gate     : unsigned(15 downto 0);
signal qnice_fdd_sync_gate    : unsigned(15 downto 0);
signal qnice_fdd_est_min      : unsigned(11 downto 0);
signal qnice_fdd_est_max      : unsigned(11 downto 0);
signal qnice_fdd_hist         : t_fdd_hist;
signal qnice_fdd_miss         : t_fdd_miss;
signal qnice_fdd_qual_revs    : unsigned(15 downto 0);

-- engine served-word Gray counter: 2-FF sync into the QNICE domain (single-
-- step Gray - engine increments are >= one io-word handshake apart, far
-- slower than this clock samples), then decoded/registered as binary
signal qnice_fdd_served_m     : std_logic_vector(15 downto 0);
signal qnice_fdd_served_s     : std_logic_vector(15 downto 0);
signal qnice_fdd_served       : unsigned(15 downto 0) := (others => '0');
attribute async_reg           : string;
attribute async_reg of qnice_fdd_served_m : signal is "true";

-- store-signature pair into the QNICE domain (quasi-static after each read
-- attempt; cdc_stable below)
signal qnice_fdd_eng_sig      : std_logic_vector(15 downto 0);
signal qnice_fdd_eng_ses      : std_logic_vector(7 downto 0);
signal qnice_fdd_eng_done     : std_logic;
signal qnice_fdd_eng_c64      : std_logic_vector(15 downto 0);
signal qnice_fdd_eng_c256     : std_logic_vector(15 downto 0);
signal qnice_fdd_pau_sig      : std_logic_vector(15 downto 0);
signal qnice_fdd_pau_att      : std_logic_vector(7 downto 0);
signal qnice_fdd_pau_c64      : std_logic_vector(15 downto 0);
signal qnice_fdd_pau_c256     : std_logic_vector(15 downto 0);
signal qnice_fdd_pau_tap      : std_logic_vector(127 downto 0);
signal qnice_fdd_pau_ws       : std_logic;

---------------------------------------------------------------------------------------------
-- hr_clk (HyperRAM clock domain)
---------------------------------------------------------------------------------------------

-- HDMI flicker-free (issue #12): the core-speed select for clk.vhd, driven by the ascal
-- over/underflow feedback (hr_high_i/hr_low_i, already in the hr_clk domain -> no CDC), and
-- the flicker-free ON/OFF menu bit synchronized from the core clock domain. Power-up = native.
signal hr_core_speed              : unsigned(1 downto 0) := "00";
signal hr_hdmi_ff                 : std_logic;

-- ADF track engine read chain (core clock, straight into the arbiter)
signal mem_flp_avm_write           : std_logic;
signal mem_flp_avm_read            : std_logic;
signal mem_flp_avm_address         : std_logic_vector(31 downto 0);
signal mem_flp_avm_writedata       : std_logic_vector(15 downto 0);
signal mem_flp_avm_byteenable      : std_logic_vector( 1 downto 0);
signal mem_flp_avm_burstcount      : std_logic_vector( 7 downto 0);
signal mem_flp_avm_readdata        : std_logic_vector(15 downto 0);
signal mem_flp_avm_readdatavalid   : std_logic;
signal mem_flp_avm_waitrequest     : std_logic;

-- The three ADF mount wrappers' Avalon masters (each wrapper contains its own
-- QNICE->core clock CDC), one entry per drive
signal mem_adf_avm_write           : std_logic_vector(2 downto 0);
signal mem_adf_avm_read            : std_logic_vector(2 downto 0);
signal mem_adf_avm_address         : t_adf_addr;
signal mem_adf_avm_writedata       : t_adf_word;
signal mem_adf_avm_byteenable      : t_adf_be;
signal mem_adf_avm_burstcount      : t_adf_byte;
signal mem_adf_avm_readdata        : t_adf_word;
signal mem_adf_avm_readdatavalid   : std_logic_vector(2 downto 0);
signal mem_adf_avm_waitrequest     : std_logic_vector(2 downto 0);

-- IDE board: the boot ROM loader's Avalon master (QNICE->core clock CDC inside the wrapper)
-- and the board's ROM reads (core clock)
signal mem_ldr_avm_write           : std_logic;
signal mem_ldr_avm_read            : std_logic;
signal mem_ldr_avm_address         : std_logic_vector(31 downto 0);
signal mem_ldr_avm_writedata       : std_logic_vector(15 downto 0);
signal mem_ldr_avm_byteenable      : std_logic_vector( 1 downto 0);
signal mem_ldr_avm_burstcount      : std_logic_vector( 7 downto 0);
signal mem_ldr_avm_readdata        : std_logic_vector(15 downto 0);
signal mem_ldr_avm_readdatavalid   : std_logic;
signal mem_ldr_avm_waitrequest     : std_logic;
signal mem_rom_avm_write           : std_logic;
signal mem_rom_avm_read            : std_logic;
signal mem_rom_avm_address         : std_logic_vector(31 downto 0);
signal mem_rom_avm_writedata       : std_logic_vector(15 downto 0);
signal mem_rom_avm_byteenable      : std_logic_vector( 1 downto 0);
signal mem_rom_avm_burstcount      : std_logic_vector( 7 downto 0);
signal mem_rom_avm_readdata        : std_logic_vector(15 downto 0);
signal mem_rom_avm_readdatavalid   : std_logic;
signal mem_rom_avm_waitrequest     : std_logic;

-- 2-input arbiter outputs feeding slave 3 of the general arbiter: avm_arbit_general
-- only implements 2..4 slaves (any slave beyond the fourth is silently left
-- unconnected), so the IDE masters are merged with df2 in a small tree:
-- ide = ROM loader + ROM reads, s3 = df2 + ide
signal mem_ide_avm_write           : std_logic;
signal mem_ide_avm_read            : std_logic;
signal mem_ide_avm_address         : std_logic_vector(31 downto 0);
signal mem_ide_avm_writedata       : std_logic_vector(15 downto 0);
signal mem_ide_avm_byteenable      : std_logic_vector( 1 downto 0);
signal mem_ide_avm_burstcount      : std_logic_vector( 7 downto 0);
signal mem_ide_avm_readdata        : std_logic_vector(15 downto 0);
signal mem_ide_avm_readdatavalid   : std_logic;
signal mem_ide_avm_waitrequest     : std_logic;
signal mem_s3_avm_write            : std_logic;
signal mem_s3_avm_read             : std_logic;
signal mem_s3_avm_address          : std_logic_vector(31 downto 0);
signal mem_s3_avm_writedata        : std_logic_vector(15 downto 0);
signal mem_s3_avm_byteenable       : std_logic_vector( 1 downto 0);
signal mem_s3_avm_burstcount       : std_logic_vector( 7 downto 0);
signal mem_s3_avm_readdata         : std_logic_vector(15 downto 0);
signal mem_s3_avm_readdatavalid    : std_logic;
signal mem_s3_avm_waitrequest      : std_logic;

-- the general arbiter's master: the floppy port of amiga_sdram.vhd
signal mem_avm_write              : std_logic;
signal mem_avm_read               : std_logic;
signal mem_avm_address            : std_logic_vector(31 downto 0);
signal mem_avm_writedata          : std_logic_vector(15 downto 0);
signal mem_avm_byteenable         : std_logic_vector( 1 downto 0);
signal mem_avm_burstcount         : std_logic_vector( 7 downto 0);
signal mem_avm_readdata           : std_logic_vector(15 downto 0);
signal mem_avm_readdatavalid      : std_logic;
signal mem_avm_waitrequest        : std_logic;

-- flattened arbiter interface (avm_arbit_general uses packed vectors)
constant C_ARB_SLAVES             : natural := 4;
signal mem_arb_write               : std_logic_vector(C_ARB_SLAVES - 1 downto 0);
signal mem_arb_read                : std_logic_vector(C_ARB_SLAVES - 1 downto 0);
signal mem_arb_address             : std_logic_vector(C_ARB_SLAVES * 32 - 1 downto 0);
signal mem_arb_writedata           : std_logic_vector(C_ARB_SLAVES * 16 - 1 downto 0);
signal mem_arb_byteenable          : std_logic_vector(C_ARB_SLAVES *  2 - 1 downto 0);
signal mem_arb_burstcount          : std_logic_vector(C_ARB_SLAVES *  8 - 1 downto 0);
signal mem_arb_readdata            : std_logic_vector(C_ARB_SLAVES * 16 - 1 downto 0);
signal mem_arb_readdatavalid       : std_logic_vector(C_ARB_SLAVES - 1 downto 0);
signal mem_arb_waitrequest         : std_logic_vector(C_ARB_SLAVES - 1 downto 0);

---------------------------------------------------------------------------------------------
-- On-Screen-Menu bit positions: zero-based line numbers in config.vhd's OPTM_ITEMS
---------------------------------------------------------------------------------------------

-- (the three " dfN:%s" mount items at lines 2/4/6 and the " Drive Settings"
-- submenu head at line 8 are handled by the Shell / firmware and need no
-- C_MENU constant here; their hardware-drive twin lines 3/5/7 are TEXT)
-- ALL C_MENU_* constants below are additionally scraped by
-- CORE/m2m-rom/make_rom.sh into the autogenerated osm_const.asm (as
-- AEXP_OSM_*), so the firmware never hardcodes menu line numbers.
-- Keep them single-line for the awk scraper.
-- The drive block at lines 2..34 shifted every entry below it by 22 lines vs
-- the single-simulated-drive layout.
-- HDMI follows the Amiga's field rate (Megamiga 0.7, branch ntsc): the three modes of the radio
-- below are 720p 50 Hz, 576p 4:3 and 576p 5:4 while the Amiga runs at 50 Hz (PAL), 720p 60 Hz and
-- 480p 59.94 Hz (twice) while it runs at 60 Hz (NTSC, the menu's NTSC toggle or BEAMCON0).

-- Drive Settings submenu. Two radios decide the floppy configuration:
--
--   * "Drives" (lines 13..15, line 13 = OPTM_G_STDSEL = one drive) is how
--     many Amiga units exist. Paula latches the drive count at reset and
--     AmigaOS enumerates units at boot, so a change cold-boots the emulated
--     Amiga through amiga_cold_boot.
--   * one mode radio per unit: "Disk Image" (a simulated ADF drive) or
--     "Hardware Floppy" (the MEGA65 internal mechanism, at most one unit) or
--     "Off". df0 always exists and therefore has no Off item; for df1 and df2
--     the Off item is what the Drives radio swaps in (menu dependency), which
--     is also what hides that drive's twin lines in the main menu.
--
-- The standard configuration is ONE drive, df0 as a Disk Image (issue #29):
-- a number of games and demos misbehave when the Amiga sees more than one
-- unit. Everything beyond that - a second and third unit, and the Hardware
-- Floppy - is opt-in through this submenu. That is why the fall-through
-- branches of the decoders below resolve to "one drive, df1/df2 Off, no
-- physical mechanism": that IS the standard configuration, and it is what
-- the core runs on while QNICE is still booting and every OSM bit is 0.
--
-- Decoded below into main_drv_mode (two bits per unit, see C_DRV_*) plus the
-- derived drive count. The firmware keeps these two radios consistent in
-- OSM_SEL_POST; the HDL never has to repair an inconsistent combination, it
-- just decodes what it is given.
constant C_MENU_DRIVES_1      : natural := 48;
constant C_MENU_DRIVES_2      : natural := 49;
constant C_MENU_DRIVES_3      : natural := 50;
constant C_MENU_DF0_IMG       : natural := 56;
constant C_MENU_DF0_HW        : natural := 57;
constant C_MENU_DF1_IMG       : natural := 58;
constant C_MENU_DF1_HW        : natural := 59;
constant C_MENU_DF1_OFF       : natural := 60;
constant C_MENU_DF2_IMG       : natural := 61;
constant C_MENU_DF2_HW        : natural := 62;
constant C_MENU_DF2_OFF       : natural := 63;
-- Drive Settings, 2026-11-19: the Hardware Floppy row (the firmware's DRV_SYNC sets the hidden mode
-- radios above from it and from the Drives row; the HDL reads only the mode radios)
constant C_MENU_HWF_OFF       : natural := 52;
constant C_MENU_HWF_DF0       : natural := 53;
constant C_MENU_HWF_DF1       : natural := 54;
constant C_MENU_HWF_DF2       : natural := 55;

-- Flat main-menu indexes of the six twin lines, one pair per drive: the mount
-- line and its "Hardware Floppy" TEXT twin. These carry NO osm_control meaning
-- - the HDL never reads them - they exist so that make_rom.sh can hand the
-- firmware the line numbers it needs (the C64MEGA65 C_MENU_DRV8_1581_LN
-- pattern): HANDLE_UNMOUNT_KEY tests them against OPTM_CUR_SEL to find out
-- which drive the cursor is on, and HANDLE_CORE_IO patches the live hardware
-- status into the TEXT lines. Declaring them here rather than hardcoding them
-- in the firmware is what puts them under the cross-check of
-- .research/check_osm_menu.py, which verifies every C_MENU_* against the TEXT
-- of the line it addresses.
constant C_MENU_DF0_MOUNT_LN  : natural := 1;
constant C_MENU_DF0_HW_LN     : natural := 2;
constant C_MENU_DF1_MOUNT_LN  : natural := 3;
constant C_MENU_DF1_HW_LN     : natural := 4;
constant C_MENU_DF2_MOUNT_LN  : natural := 5;
constant C_MENU_DF2_HW_LN     : natural := 6;
constant C_MENU_QHDF_MOUNT_LN : natural := 7;    -- quick HDF line (main menu), firmware-only
constant C_MENU_HDF_MOUNT_LN  : natural := 15;   -- HDF master mount line (Profile Settings), firmware-only
constant C_MENU_HDF1_MOUNT_LN : natural := 16;   -- HDF slave mount line (Profile Settings), firmware-only
constant C_MENU_SHARE          : natural := 8;    -- Shared folder "Mount SDCard" toggle (main menu), firmware-only

-- per-unit drive mode, two bits each in main_drv_mode (unit u at 2u+1 downto 2u)
constant C_DRV_IMAGE          : std_logic_vector(1 downto 0) := "00";  -- simulated ADF drive
constant C_DRV_HW             : std_logic_vector(1 downto 0) := "01";  -- the MEGA65 mechanism
constant C_DRV_OFF            : std_logic_vector(1 downto 0) := "10";  -- unit does not exist

constant C_MENU_HDMI_16_9_50  : natural := 78;
constant C_MENU_HDMI_4_3_50   : natural := 79;
constant C_MENU_HDMI_5_4_50   : natural := 80;

-- DVI (no sound): single-select, default OFF. Drives the framework's qnice_dvi
-- input, which makes M2M's vga_to_hdmi.vhd force plain DVI encoding on every
-- non-video period - no audio sample packets and no HDMI data islands at all.
-- Pixel timing is untouched, so the picture geometry stays identical. The bit is
-- consumed in the qnice_clk domain; vga_to_hdmi.vhd does its own CDC.
constant C_MENU_HDMI_DVI      : natural := 82;

-- RTG native resolution: single-select, default ON. While the RTG card shows a screenmode
-- that one of the HDMI modes below shows 1:1 (or 2:1), HDMI switches to that mode instead
-- of scaling the framebuffer into the HDMI mode of the radio above. Off = always scaled.
constant C_MENU_RTG_NATIVE    : natural := 83;

-- NTSC (60 Hz): single-select, default OFF (Megamiga 0.7). The machine's video standard: the
-- core clock (clk.vhd: PAL 28.375 / NTSC 28.636364 MHz) and the standard Agnus starts in
-- (userio 0xF3 N). amiga_cold_boot switches it with a cold boot of the Amiga.
-- (Lines 121.. moved one down: Volume, Stereo, the filters, Keyboard, OSM key, Serial, SD status.)
constant C_MENU_NTSC          : natural := 122;

-- The HDMI Filter radio is read by the firmware only (dispatcher
-- LOAD_HDMI_FILTER with ASCAL_USAGE=1), never by any VHDL: these eight
-- lines exist solely as the scrape source for osm_const.asm.
constant C_MENU_FLT_NO_FILTER     : natural := 87;
constant C_MENU_FLT_SHARP         : natural := 88;
constant C_MENU_FLT_BICUBIC       : natural := 89;
constant C_MENU_FLT_SMOOTH        : natural := 90;
constant C_MENU_FLT_LANCZOS       : natural := 91;
constant C_MENU_FLT_SCANLINES     : natural := 92;
constant C_MENU_FLT_CRT_SVIDEO    : natural := 93;
constant C_MENU_FLT_CRT_COMPOSITE : natural := 94;

-- HDMI flicker-free toggle (issue #12): single-select, default ON, read here in HDL
-- (like the VGA radio) and CDC'd into the hr_clk domain to drive the core-speed FSM.
constant C_MENU_HDMI_FF       : natural := 97;

constant C_MENU_VGA_STD       : natural := 100;   -- VGA: Standard (scandoubled 31.25 kHz); default
constant C_MENU_VGA_15KHZHSVS : natural := 104;   -- VGA: raw 15.625 kHz RGB with separate HS/VS
constant C_MENU_VGA_15KHZCS   : natural := 105;   -- VGA: raw 15.625 kHz RGB with composite sync (SCART)

-- OSM Scaling follows the C64 layout: line 180 (100%, default) maps to bit 0,
-- while line 188 (50%) maps to bit 8 for the framework's first_nonzero_bit decode.
-- (Megamiga 0.6.4: these three ranges were 2 lines too low since the "Mount
-- SDCard" lines of 0.6.1: the headline and the line were in them, the last two
-- items were not. Volume 100% played at 90%, 5% and 0% did nothing. The menu
-- rows of 0.7 moved them again: removing the separators under the headlines
-- left all three 8..10 lines too low until 2026-10-19.)
subtype C_MENU_OSM_SCALING is natural range 119 downto 111;

-- Volume radio (master volume, 5% steps): line 195 (100%, default) down to line 215
-- (0% = mute). Decoded below into main_volume (0..20 step index) and applied in
-- main.vhd as a perceptual Q15 attenuation (C_VOL_LUT) on the final Paula mix,
-- ahead of the framework's split into the HDMI and analog audio paths.
subtype C_MENU_VOLUME is natural range 147 downto 127;

-- Stereo crossfeed radio ("Stereo: %s" submenu): line 220 (Full Stereo, default)
-- down to line 223 (Mono). Decoded below into main_stereo_mix using MiSTer's
-- aud_mix encoding (00 = full separation, 01 = 87.5%/12.5%, 10 = 75%/25%,
-- 11 = mono) and applied in main.vhd's audio_filters ahead of the master volume.
subtype C_MENU_STEREO is natural range 155 downto 152;

-- Paula output filters (MiSTer Minimig.sv parity), both single-select toggles
-- with OPTM_G_STDSEL = default ON. A500 Filter inserts the fixed 4400 Hz
-- low-pass behind Paula's DAC ('0' = brighter A1200-style output stage); LED
-- Filter arms the switchable 3 kHz low-pass on CIA-A PA1, which then follows
-- the emulated power LED live (MiSTer's "Auto(LED)"). Both are static OSM bits
-- wired straight into main.vhd like the keyboard/VGA bits.
constant C_MENU_A500FILT      : natural := 158;
constant C_MENU_LEDFILT       : natural := 159;

-- Keyboard mapping mode radio (issue #6): '1' = Amiga (pure positional), '0' = MEGA65
-- (semantic "cap is law"; default). Read here in HDL and wired straight into
-- keyboard.vhd via main.vhd, exactly like the VGA/flicker-free bits. Line 132 (MEGA65)
-- carries OPTM_G_STDSEL, so this Amiga bit is 0 at power-up.
constant C_MENU_KBD_AMIGA     : natural := 162;

-- OSM-open key radio (issue #8): selects which key(s) drive the framework's
-- menu-open bit (qnice_keys bit 7). Decoded below into m2m_keyb's osm_key_a/b +
-- combo inputs and threaded core->framework->m2m_keyb, so the firmware stays
-- byte-identical (bit 7 keeps its "the menu key" meaning). Line 136 (Help) carries
-- OPTM_G_STDSEL = the classic default. MEGA+Run/Stop is a two-key combo.
constant C_MENU_OSMKEY_HELP   : natural := 166;
constant C_MENU_OSMKEY_F11    : natural := 167;
constant C_MENU_OSMKEY_F13    : natural := 168;
constant C_MENU_OSMKEY_COMBO  : natural := 169;

constant C_MENU_DRV_SPINUP    : natural := 67;   -- Drive Settings: spin-up delay of the simulated drives
constant C_MENU_DRV_SOUND     : natural := 68;   -- Drive Settings: Virtual Drive Sound radio (a row), Megamiga 0.7: On (default)
constant C_MENU_DRV_NOCLICK   : natural := 69;   -- ... Noclick: only while a motor runs (no click of an empty drive)
constant C_MENU_DRV_SNDOFF    : natural := 70;   -- ... Off
constant C_MENU_SERIAL        : natural := 174;  -- Settings: Amiga serial port on PMOD1 (default OFF)
constant C_MENU_SD_STATUS     : natural := 183;  -- main menu: empty TEXT line at the end (the SD status is painted on the bottom row; unused by the firmware)

-- Megamiga 0.7: machine profiles are FILES (/amiga/profiles/<name>.prof, the firmware: see
-- doc/developers/profiles.md). Profile Settings holds ONE block of radios and toggles: the
-- settings of the active profile, which the firmware loads into it when a profile is chosen
-- (and writes back to the file when they change). A line is C_MENU_PROF_BASE + offset.
-- Changing anything that ends up in the active configuration is a topology change:
-- amiga_cold_boot cold-boots the Amiga; choosing a profile also loads its Kickstart.
-- (Megamiga 0.3..0.6.4: a profile radio A500 / A600 / A1200 / A4000 on the main page and one
-- block per profile, C_MENU_PROF_BASE + profile * C_MENU_PROF_STRIDE + offset.)
constant C_MENU_PROFILE       : natural := 10;    -- main menu: " Profile: <name>" (momentary: the profile selector)
constant C_MENU_PROF_RENAME   : natural := 11;   -- main menu: " Rename Profile" (momentary, firmware)
constant C_MENU_PROF_BASE     : natural := 20;   -- first line of the block
constant C_PROF_CPU_020       : natural := 1;    -- CPU radio: 0 = 68000, 1 = 68020, 2 = 68040
constant C_PROF_CPU_040       : natural := 2;
constant C_PROF_CS_OCS        : natural := 3;    -- chipset radio: 3 OCS, 4 ECS, 5 AGA
constant C_PROF_CS_AGA        : natural := 5;
constant C_PROF_HDC_NONE      : natural := 6;    -- hard disk controller radio: 6 None, 7 Gayle, 8 RIPPLE board
constant C_PROF_GAYLE         : natural := 7;
constant C_PROF_CHIP_1M       : natural := 10;   -- chip RAM radio: 9 512 KB, 10 1 MB, 11 2 MB
constant C_PROF_CHIP_2M       : natural := 11;
constant C_PROF_SLOW          : natural := 13;   -- Slow RAM radio: 12 None, 13 512 KB
constant C_PROF_CART_HRT      : natural := 15;   -- cartridge radio: 14 none, 15 HRTmon, 16 Action Replay III
constant C_PROF_CART_AR3      : natural := 16;
                                                 -- 17: headline "Zorro Boards"
constant C_PROF_FAST          : natural := 18;   -- Zorro II RAM (8 MB) toggle, R4+ only
constant C_PROF_Z3            : natural := 19;   -- Zorro III RAM (16 MB) toggle, 68020/68040 only
constant C_PROF_Z3B           : natural := 20;   -- Zorro III RAM (32 MB) toggle, 68020/68040 only
constant C_PROF_GFX           : natural := 21;   -- graphics card (RTG) toggle, 68020/68040 only
constant C_PROF_NET           : natural := 22;   -- network card toggle

-- Network card (eth_card.vhd): CPU side on main_clk, MAC side on eth_clk50
signal main_eth_sel           : std_logic;
-- Megamiga 0.6.1: the shared folder memory (share_buf.vhd)
signal main_shr_sel           : std_logic;
signal main_shr_rddata        : std_logic_vector(15 downto 0);
signal main_shr_ready         : std_logic;
signal main_eth_rddata        : std_logic_vector(15 downto 0);
signal main_eth_ready         : std_logic;
signal main_eth_irq           : std_logic;
signal main_eth_mac           : std_logic_vector(47 downto 0);
signal main_eth_mac_vld       : std_logic;
signal eth_clk50              : std_logic;
signal eth_clk200             : std_logic;
signal eth_rst50              : std_logic;
signal eth_mdio_out           : std_logic;
signal eth_mdio_oe            : std_logic;

-- Amiga serial port on PMOD1 (main_clk domain)
signal main_serial_en         : std_logic := '0';
signal main_serial_meta       : std_logic_vector(2 downto 0) := (others => '1');  -- {RXD, MIDI IN, CTS}
signal main_serial_sync       : std_logic_vector(2 downto 0) := (others => '1');
signal main_uart_rxd          : std_logic;
signal main_uart_txd          : std_logic;
signal main_uart_cts_n        : std_logic;
signal main_uart_rts_n        : std_logic;

attribute async_reg of main_serial_meta : signal is "true";   -- attribute declared above
attribute async_reg of main_serial_sync : signal is "true";

-- RTG native resolution (C_MENU_RTG_NATIVE): the HDMI mode that shows the RTG screenmode
-- 1:1, as a code (C_RTGV_*), found in the core clock domain from the RTG registers and
-- carried into the QNICE clock domain, where it must stay the same for C_RTGV_SETTLE
-- cycles before HDMI follows it (the driver writes width, height and enable one after
-- the other, and every HDMI mode change makes the display resync).
constant C_RTGV_NONE          : std_logic_vector(2 downto 0) := "000";  -- scaled (the menu's HDMI mode)
constant C_RTGV_640           : std_logic_vector(2 downto 0) := "001";  --  640x480 @ 60 Hz
constant C_RTGV_800           : std_logic_vector(2 downto 0) := "010";  --  800x600 @ 60 Hz
constant C_RTGV_1024          : std_logic_vector(2 downto 0) := "011";  -- 1024x768 @ 60 Hz
constant C_RTGV_720P          : std_logic_vector(2 downto 0) := "100";  -- 1280x720 @ 60 Hz
constant C_RTGV_1080P         : std_logic_vector(2 downto 0) := "101";  -- 1920x1080 @ 30 Hz
constant C_RTGV_SETTLE        : natural := 5_000_000;                   -- 100 ms at 50 MHz
signal main_rtgv              : std_logic_vector(2 downto 0) := C_RTGV_NONE;
signal qnice_rtgv_cdc         : std_logic_vector(2 downto 0);
signal qnice_rtgv_last        : std_logic_vector(2 downto 0) := C_RTGV_NONE;
signal qnice_rtgv_cnt         : natural range 0 to C_RTGV_SETTLE := 0;
signal qnice_rtgv             : std_logic_vector(2 downto 0) := C_RTGV_NONE;
signal qnice_rtg_native       : std_logic;

begin

   -- hr_core_* (the framework's HyperRAM port) is tied off at the bottom of this file: the
   -- floppy buffers live in the SDRAM floppy port of amiga_sdram.vhd since Megamiga 0.3.1

   -- Tristate all expansion port drivers that we can directly control
   cart_ctrl_oe_o       <= '0';
   cart_addr_oe_o       <= '0';
   cart_data_oe_o       <= '0';

   -- Due to a bug in the R5/R6 boards, the cartridge port needs to be enabled for joystick port 2 to work
   cart_en_o            <= '1';

   cart_reset_oe_o      <= '0';
   cart_game_oe_o       <= '0';
   cart_exrom_oe_o      <= '0';
   cart_nmi_oe_o        <= '0';
   cart_irq_oe_o        <= '0';
   cart_roml_oe_o       <= '0';
   cart_romh_oe_o       <= '0';

   -- Default values for all signals
   cart_phi2_o          <= '0';
   cart_reset_o         <= '1';
   cart_dotclock_o      <= '0';
   cart_game_o          <= '1';
   cart_exrom_o         <= '1';
   cart_nmi_o           <= '1';
   cart_irq_o           <= '1';
   cart_roml_o          <= '0';
   cart_romh_o          <= '0';
   cart_ba_o            <= '0';
   cart_rw_o            <= '0';
   cart_io1_o           <= '0';
   cart_io2_o           <= '0';
   cart_a_o             <= (others => '0');
   cart_d_o             <= (others => '0');

   -- IEC port: unused by the Amiga core
   iec_reset_n_o        <= '1';
   iec_atn_n_o          <= '1';
   iec_clk_en_o         <= '0';
   iec_clk_n_o          <= '1';
   iec_data_en_o        <= '0';
   iec_data_n_o         <= '1';
   iec_srq_en_o         <= '0';
   iec_srq_n_o          <= '1';

   main_joy_1_up_n_o    <= '1';
   main_joy_1_down_n_o  <= '1';
   main_joy_1_left_n_o  <= '1';
   main_joy_1_right_n_o <= '1';
   main_joy_1_fire_n_o  <= '1';
   main_joy_2_up_n_o    <= '1';
   main_joy_2_down_n_o  <= '1';
   main_joy_2_left_n_o  <= '1';
   main_joy_2_right_n_o <= '1';
   main_joy_2_fire_n_o  <= '1';


   -- MMCME2_ADV clock generator: 28.375 MHz Amiga PAL master clock, or (Megamiga 0.7) the
   -- 28.636364 MHz NTSC master clock of the second MMCM (AExp: the 28.4375 MHz HDMI
   -- flicker-free "fast" twin selected by hr_core_speed, issue #12; never used by Megamiga)
   clk_gen : entity work.clk
      generic map (
         G_RB              => C_RB             -- Megamiga, November 2026: rubber banding
      )
      port map (
         sys_clk_i         => clk_i,           -- expects 100 MHz
         -- Megamiga: the core clock and its 4x SDRAM twin, PAL or NTSC; switched by
         -- amiga_cold_boot while the Amiga is in reset and the SDRAM has nothing in flight
         --core_speed_i      => "00",
         ntsc_i            => main_ntsc,
         main_clk_o        => main_clk,        -- CORE's 28.375 / 28.636364 MHz clock
         main_clk4x_o      => main_clk4x,      -- 113.5 MHz for the SDRAM controller
         main_rst_o        => main_rst,        -- CORE's reset, synchronized
         cpu_clk_o         => main_clkcpu,     -- Megamiga (cpu040): the AP68040's clock
         gate_i            => rb_gate,         -- Megamiga (rubber banding): the Amiga's clock
         rb_clk_o          => rb_clk,
         rb_rst_o          => rb_rst,
         amiga_clk_o       => amiga_clk
      ); -- clk_gen

   main_clk_o  <= main_clk;
   main_rst_o  <= main_rst;
   video_clk_o <= main_clk;
   video_rst_o <= main_rst;

   ---------------------------------------------------------------------------------------------
   -- main_clk (MiSTer core's clock)
   ---------------------------------------------------------------------------------------------

   -- MEGA65's power led: By default, it is on and glows green when the MEGA65 is powered on.
   -- We switch it to blue when a long reset is detected and as long as the user keeps pressing the preset button
   main_power_led_o     <= '1';
   main_power_led_col_o <= x"0000FF" when main_reset_m2m_i else x"00FF00";

   -- The MEGA65 drive LED (Megamiga 0.2):
   --   GREEN  = SD card write-back pending: unflushed ADF writes exist ("do not
   --            power off yet"); wins over everything else
   --   RED    = hard disk activity (IDE board BSY or DRQ, stretched by
   --            C_HD_LED_HOLD so that single short accesses still flash)
   --   YELLOW = floppy activity (Paula disk DMA)
   --   ORANGE = hard disk and floppy at the same time
   -- Megamiga, November 2026: rt_* = the Amiga's LEDs replayed in real time (rb_bridge)
   --main_drive_led_o     <= main_fdd_led or main_adf_any_dirty or main_hd_led;
   --main_drive_led_col_o <= x"00FF00" when main_adf_any_dirty = '1' else
   --                        x"FF8000" when main_hd_led = '1' and main_fdd_led = '1' else
   --                        x"FF0000" when main_hd_led = '1' else
   --                        x"FFFF00";
   main_drive_led_o     <= rt_fdd_led or rt_adf_any_dirty or rt_hd_led;
   main_drive_led_col_o <= x"00FF00" when rt_adf_any_dirty = '1' else
                           x"FF8000" when rt_hd_led = '1' and rt_fdd_led = '1' else
                           x"FF0000" when rt_hd_led = '1' else
                           x"FFFF00";

   p_hd_led : process (amiga_clk)
   begin
      if rising_edge(amiga_clk) then
         if main_ide_activity = '1' then
            main_hd_led_cnt <= to_unsigned(C_HD_LED_HOLD, main_hd_led_cnt'length);
            main_hd_led     <= '1';
         elsif main_hd_led_cnt /= 0 then
            main_hd_led_cnt <= main_hd_led_cnt - 1;
         else
            main_hd_led     <= '0';
         end if;
      end if;
   end process p_hd_led;

   -- "unflushed writes exist" is the OR across all simulated drives: the LED
   -- must stay yellow until the last drive is clean
   -- Megamiga: the images live on the SD card; "unsaved" = the track buffer holds sectors that
   -- are not on the card yet (adf_sd.vhd; the write-back bitmaps of the wrappers are unused)
   --main_adf_any_dirty   <= '1' when main_adf_dirty /= "000" else '0';
   main_adf_any_dirty   <= main_adfsd_dirty;

   -- OSM-open key selection (issue #8): decode the "OSM: %s" radio into m2m_keyb's
   -- selected-key inputs. main_osm_control_i is static in the core clock domain
   -- (like the keyboard-mode and VGA bits), so this is pure combinational routing -
   -- no CDC. Key numbers share the m2m_keyb / keyboard.vhd m65_* numbering:
   -- Help=67, F11=69, F13=70, MEGA(left)=61, Run/Stop=63. The radio is one-hot with
   -- a guaranteed STDSEL default (Help), so the fall-through = Help = classic behaviour.
   -- The MEGA+Run/Stop combo closes symmetrically (hold both again): m2m_keyb hides
   -- Run/Stop's menu-up bit 6 while MEGA is held, so no bit-6 close/bit-7 reopen bounce.
   osm_key_a_o <= 69 when main_osm_control_i(C_MENU_OSMKEY_F11)   = '1' else
                  70 when main_osm_control_i(C_MENU_OSMKEY_F13)   = '1' else
                  61 when main_osm_control_i(C_MENU_OSMKEY_COMBO) = '1' else
                  67;                                    -- Help (default)
   osm_key_b_o <= 63 when main_osm_control_i(C_MENU_OSMKEY_COMBO) = '1' else 67;
   osm_combo_o <= main_osm_control_i(C_MENU_OSMKEY_COMBO);

   -- Master volume: the OSM "Volume" radio (C_MENU_VOLUME) is a 21-way one-hot
   -- selection in 5% steps; its lowest bit (line 94) is 100% and its highest bit
   -- (line 114) is 0%. Translate it into a 0..20 step index (0 = mute, 20 = 100%),
   -- defaulting to 100% when no bit is set (e.g. while QNICE is still booting), so
   -- the core never powers up muted. Like the OSM-key decode above this is static,
   -- pure combinational routing in the core clock domain - no CDC. The perceptual
   -- attenuation itself lives in main.vhd (C_VOL_LUT), ahead of the framework's
   -- split into the HDMI and analog audio paths.
   volume_decode_proc : process (main_osm_control_i)
   begin
      main_volume <= 20;                                  -- default: 100%
      for b in C_MENU_VOLUME'low to C_MENU_VOLUME'high loop
         if main_osm_control_i(b) = '1' then
            main_volume <= C_MENU_VOLUME'high - b;        -- bit 94 -> 20 (100%) .. bit 114 -> 0 (mute)
         end if;
      end loop;
   end process volume_decode_proc;

   -- Stereo crossfeed: the OSM "Stereo" radio (C_MENU_STEREO) is a 4-way one-hot
   -- pick; translate it into MiSTer's aud_mix encoding (bit 120 -> 00 = Full
   -- Stereo .. bit 123 -> 11 = Mono), defaulting to full separation when no bit
   -- is set yet. Static combinational routing like the volume decode above.
   stereo_decode_proc : process (main_osm_control_i)
   begin
      main_stereo_mix <= "00";                            -- default: Full Stereo
      for b in C_MENU_STEREO'low to C_MENU_STEREO'high loop
         if main_osm_control_i(b) = '1' then
            main_stereo_mix <= std_logic_vector(to_unsigned(b - C_MENU_STEREO'low, 2));
         end if;
      end loop;
   end process stereo_decode_proc;

   -- Drive Settings decode. Each Amiga unit gets a two-bit mode; the drive
   -- count comes from the Drives radio and is clamped so that a unit which the
   -- count does not cover is Off no matter what its own radio says (the
   -- firmware enforces the same thing in the menu, this is the belt).
   -- Fall-through defaults reproduce the OPTM_G_STDSEL lines, so the core
   -- behaves per the standard configuration while QNICE is still booting.
   drv_decode : process (a_osm)
      variable v_count : natural range 1 to 3;
      variable v_mode  : std_logic_vector(1 downto 0);
      variable v_phys  : std_logic;
   begin
      if a_osm(C_MENU_DRIVES_3) = '1' then
         v_count := 3;
      elsif a_osm(C_MENU_DRIVES_2) = '1' then
         v_count := 2;
      else
         v_count := 1;                                      -- OPTM_G_STDSEL default
      end if;
      main_drv_count <= std_logic_vector(to_unsigned(v_count - 1, 2));

      main_hwf_en   <= '0';
      main_hwf_unit <= "00";
      v_phys        := '0';

      for u in 0 to 2 loop
         if u = 0 then
            if a_osm(C_MENU_DF0_HW) = '1' then
               v_mode := C_DRV_HW;
            else
               v_mode := C_DRV_IMAGE;                       -- OPTM_G_STDSEL default
            end if;
         elsif u = 1 then
            if a_osm(C_MENU_DF1_IMG) = '1' then
               v_mode := C_DRV_IMAGE;
            elsif a_osm(C_MENU_DF1_HW) = '1' then
               v_mode := C_DRV_HW;
            else
               v_mode := C_DRV_OFF;                         -- OPTM_G_STDSEL default
            end if;
         else
            if a_osm(C_MENU_DF2_IMG) = '1' then
               v_mode := C_DRV_IMAGE;
            elsif a_osm(C_MENU_DF2_HW) = '1' then
               v_mode := C_DRV_HW;
            else
               v_mode := C_DRV_OFF;                         -- OPTM_G_STDSEL default
            end if;
         end if;

         if u >= v_count then
            v_mode := C_DRV_OFF;                            -- beyond the drive count
         end if;

         -- only one physical mechanism exists: the lowest unit asking for it wins
         if v_mode = C_DRV_HW then
            if v_phys = '1' then
               v_mode := C_DRV_IMAGE;
            else
               v_phys        := '1';
               main_hwf_en   <= '1';
               main_hwf_unit <= std_logic_vector(to_unsigned(u, 2));
            end if;
         end if;

         main_drv_mode(2 * u + 1 downto 2 * u) <= v_mode;
         if v_mode = C_DRV_IMAGE then
            main_adf_en(u) <= '1';
         else
            main_adf_en(u) <= '0';
         end if;
      end loop;
   end process drv_decode;

   -- what the cold-boot controller watches: the complete floppy topology
   main_drv_map <= main_drv_count & main_drv_mode;

   -- Memory topology is guest state, so changing it must be a cold boot from
   -- Kickstart's perspective; the Hardware Floppy drive map is treated the
   -- same way (drive count is reset-latched in Paula, units are enumerated at
   -- boot). This local controller deliberately does not drive either M2M
   -- reset: the menu, QNICE and the framework remain alive.
   -- Megamiga 0.3: the active machine profile (main page radio) selects which block of
   -- Profile Settings drives the machine. The A500 profile is the fall-through default.
   prof_decode : process (all)
      constant v_base : natural := C_MENU_PROF_BASE;   -- Megamiga 0.7: one block
   begin

      -- the CPU (68000 fx68k / 68020 TG68K) and the 16 MB Zorro III board (68020 only)
      -- the 68040 takes the 68020's bus (cpucfg "11", Zorro III, RTG): main_cpu_020 is set for both
      --main_cpu_020 <= main_osm_control_i(v_base + C_PROF_CPU_020);
      --main_z3_ram  <= main_osm_control_i(v_base + C_PROF_Z3) and main_osm_control_i(v_base + C_PROF_CPU_020);
      main_cpu_020 <= a_osm(v_base + C_PROF_CPU_020) or a_osm(v_base + C_PROF_CPU_040);
      main_cpu_040 <= a_osm(v_base + C_PROF_CPU_040);
      -- Megamiga, November 2026: no 68040 on the R3 (main.vhd builds no island there); a
      -- 68040 profile runs the 68020 instead
      if not C_HAS_SDRAM then
         main_cpu_040 <= '0';
      end if;
      -- Megamiga 0.7: both Zorro III boards are in the board SDRAM: R4+ only, like the Fast RAM
      --main_z3_ram  <= main_osm_control_i(v_base + C_PROF_Z3) and
      --                (main_osm_control_i(v_base + C_PROF_CPU_020) or main_osm_control_i(v_base + C_PROF_CPU_040));
      if C_HAS_SDRAM then
         main_z3_ram  <= a_osm(v_base + C_PROF_Z3) and
                         (a_osm(v_base + C_PROF_CPU_020) or a_osm(v_base + C_PROF_CPU_040));
         main_z3b_ram <= a_osm(v_base + C_PROF_Z3B) and
                         (a_osm(v_base + C_PROF_CPU_020) or a_osm(v_base + C_PROF_CPU_040));
      else
         main_z3_ram  <= '0';
         main_z3b_ram <= '0';
      end if;
      main_slow_ram <= a_osm(v_base + C_PROF_SLOW);
      -- Megamiga 0.7: the HDFs on the A600/A1200 Gayle instead of the RIPPLE board
      main_gayle    <= a_osm(v_base + C_PROF_GAYLE);
      -- Megamiga 0.7 (menu rows): the controller radio None / Gayle / RIPPLE board, and the
      -- graphics and network card switches of the Zorro Boards section
      main_ide_none <= a_osm(v_base + C_PROF_HDC_NONE);
      main_rtg_card <= a_osm(v_base + C_PROF_GFX);
      if not C_HAS_SDRAM then                       -- Megamiga, November 2026: no RTG on R3
         main_rtg_card <= '0';
      end if;
      main_eth_card <= a_osm(v_base + C_PROF_NET);
      -- Megamiga, November 2026: on R3 the Zorro II Fast RAM is 4 MB in HyperRAM
      -- (amiga_mem_r3.vhd; main.vhd configures 4 MB there). Original:
      --if C_HAS_SDRAM then
      --   main_fastram_en <= main_osm_control_i(v_base + C_PROF_FAST);
      --else
      --   main_fastram_en <= '0';
      --end if;
      main_fastram_en <= a_osm(v_base + C_PROF_FAST);

      -- chipset radio: AGA / OCS explicitly, everything else is ECS
      if a_osm(v_base + C_PROF_CS_AGA) = '1' then
         main_chipset <= "10";
      elsif a_osm(v_base + C_PROF_CS_OCS) = '1' then
         main_chipset <= "00";
      else
         main_chipset <= "01";
      end if;

      -- chip RAM radio: userio 0xF5 CC = 00 512 KB, 01 1 MB, 11 2 MB
      if a_osm(v_base + C_PROF_CHIP_2M) = '1' then
         main_chip_size <= "11";
      elsif a_osm(v_base + C_PROF_CHIP_1M) = '1' then
         main_chip_size <= "01";
      else
         main_chip_size <= "00";
      end if;
      -- Megamiga, November 2026: on R3 chip and slow RAM share 1 MB of block RAM
      -- (amiga_mem_r3.vhd): at most 1 MB chip RAM, and slow RAM only with 512 KB chip RAM
      -- (rubber banding: chip RAM in HyperRAM, up to 2 MB; slow RAM shares the chip RAM's 2 MB of
      -- HyperRAM, so only with up to 1 MB chip RAM)
      if not C_HAS_SDRAM and not C_RB and (a_osm(v_base + C_PROF_CHIP_2M) = '1' or
                              a_osm(v_base + C_PROF_CHIP_1M) = '1') then
         main_chip_size <= "01";
         main_slow_ram  <= '0';
      end if;
      if C_RB and a_osm(v_base + C_PROF_CHIP_2M) = '1' then
         main_slow_ram  <= '0';
      end if;
      -- Megamiga: the cartridge radio (None is the STDSEL default and the fall-through)
      main_cart_hrt_sel <= a_osm(v_base + C_PROF_CART_HRT);
      main_cart_ar3_sel <= a_osm(v_base + C_PROF_CART_AR3);
      if not C_HAS_SDRAM then                       -- Megamiga, November 2026: no cartridges on R3
         main_cart_hrt_sel <= '0';
         main_cart_ar3_sel <= '0';
      end if;
   end process prof_decode;

   -- Megamiga: the cartridge that should be plugged in. The Action Replay III only counts
   -- with a complete ROM; loading one (or losing it) is a topology change like the others.
   -- It also needs the 68000: its ROM expects the 68000's 6-byte exception frame, and the
   -- 68040 core would not even reach it (AP68040 caches the Zorro II window $200000-$9FFFFF
   -- and its island sends that window straight to the Fast RAM port, past $400000). With a
   -- 68020/68040 profile the radio's "Action Replay 3" therefore plugs in nothing.
   -- HRTmon runs on the 68000 and the 68020. On the 68040 it froze only before the OS
   -- turned the caches on (the level 7 vector read then never reaches cart.v); the fix
   -- cost too much timing in the 68040 island, see doc/developers/freezer-68040.md.
   -- With a 68040 profile "HRTmon" therefore plugs in nothing either.
   --main_cart_req <= "01" when main_cart_hrt_sel = '1' else
   main_cart_req <= "01" when main_cart_hrt_sel = '1' and main_cpu_040 = '0' else
                    "10" when main_cart_ar3_sel = '1' and main_ar3_ok = '1' and
                              main_cpu_020 = '0' and main_cpu_040 = '0' else
                    "00";
   main_cart_hrtmon <= '1' when main_cart_type = "01" else '0';
   main_cart_ar3    <= '1' when main_cart_type = "10" else '0';

   -- Megamiga 0.7 NTSC: nothing in flight in the SDRAM controller - the maintenance writer
   -- (Kickstart, scrub, cartridge) is idle and the two toggle-handshake ports (the IDE board's
   -- DMA, the AP68040's Fast RAM port) have no request outstanding. The chipset and the CPU bus
   -- are quiet anyway: amiga_cold_boot only looks at this while it holds the Amiga in reset.
   p_sdram_quiet : process (amiga_clk)
   begin
      if rising_edge(amiga_clk) then
         if main_maint_idle = '1' and ide_dm_req = ide_dm_ack and main_fp_req = main_fp_ack then
            main_sdram_quiet <= '1';
         else
            main_sdram_quiet <= '0';
         end if;
      end if;
   end process p_sdram_quiet;

   i_amiga_cold_boot : entity work.amiga_cold_boot
      port map (
         clk_i             => amiga_clk,
         slow_ram_i        => main_slow_ram,
         fast_ram_i        => main_fastram_en,
         cpu_020_i         => main_cpu_020,
         cpu_040_i         => main_cpu_040,
         z3_ram_i          => main_z3_ram,
         z3b_ram_i         => main_z3b_ram,
         gayle_i           => main_gayle,
         boards_i          => main_eth_card & main_rtg_card & main_ide_none,
         chipset_i         => main_chipset,
         chip_size_i       => main_chip_size,
         drv_map_i         => main_drv_map,
         kick_hold_i       => main_kick_hold,
         cart_i            => main_cart_req,
         cart_busy_i       => main_cart_busy,
         ntsc_i            => a_osm(C_MENU_NTSC),
         sdram_quiet_i     => main_sdram_quiet,
         ntsc_o            => main_ntsc,
         pause_o           => main_sdram_pause,
         cart_init_o       => main_cart_init,
         cart_type_o       => main_cart_type,
         amiga_reset_o     => amiga_cold_reset,
         chip_scrub_o      => amiga_chip_scrub,
         chip_scrub_addr_o => amiga_chip_scrub_addr
      ); -- i_amiga_cold_boot

   -- main.vhd contains the actual MiSTer core
   i_main : entity work.main
      generic map (
         G_VDNUM              => C_VDNUM,
         G_ADF_BASE_DF0       => C_HMAP_ADF_DF0(9 downto 0) & x"000",
         G_ADF_BASE_DF1       => C_HMAP_ADF_DF1(9 downto 0) & x"000",
         G_ADF_BASE_DF2       => C_HMAP_ADF_DF2(9 downto 0) & x"000",
         G_R3                 => not C_HAS_SDRAM      -- Megamiga, November 2026
      )
      port map (
         clk_main_i           => amiga_clk,
         clk_cpu_i            => main_clkcpu,
         reset_soft_i         => a_reset_core or amiga_cold_reset,
         reset_hard_i         => a_reset_m2m,
         pause_i              => a_pause,

         clk_main_speed_i     => CORE_CLK_SPEED,

         -- VGA output mode from the OSM: in the two retro 15 kHz modes the
         -- framework's scandoubler is bypassed and main.vhd halves the OSM
         -- overlay sampling rate accordingly
         video_retro15khz_i   => a_osm(C_MENU_VGA_15KHZHSVS) or
                                 a_osm(C_MENU_VGA_15KHZCS),

         -- Video output: PAL 15.625 kHz raw Amiga signal on the 28.375 MHz clock;
         -- the framework's scandoubler (on in the Standard VGA mode) doubles it
         -- for VGA and ascal scales it for HDMI. video_fl_o carries the interlace
         -- field (toggles while LACE is set), which lets ascal weave-deinterlace
         -- laced modes like 640x512 on the HDMI output; the VGA scandoubler stays
         -- field-blind (bob), while the 15 kHz modes show interlace CRT-native.
         video_ce_o           => a_video_ce,
         video_ce_ovl_o       => a_video_ce_ovl,
         video_red_o          => a_video_red,
         video_green_o        => a_video_green,
         video_blue_o         => a_video_blue,
         video_vs_o           => a_video_vs,
         video_hs_o           => a_video_hs,
         video_hblank_o       => a_video_hblank,
         video_vblank_o       => a_video_vblank,
         video_fl_o           => a_video_fl,
         video_60hz_o         => main_vid60,

         -- Master volume (OSM "Volume" radio): 0..20 step index = mute..100%
         audio_volume_i       => main_volume,

         -- Paula output filters + stereo crossfeed (OSM "Audio" section):
         -- static bits, applied in main.vhd's audio_filters ahead of the volume
         audio_a500_filter_i  => a_osm(C_MENU_A500FILT),
         audio_led_filter_i   => a_osm(C_MENU_LEDFILT),
         audio_stereo_mix_i   => main_stereo_mix,

         -- audio output (pcm format, signed values)
         audio_left_o         => a_flt_audio_l,
         audio_right_o        => a_flt_audio_r,

         -- Amiga memory bus, served by the BRAMs below
         ram_addr_o           => main_ram_addr,
         ram_data_o           => main_ram_wrdata,
         ram_data_i           => main_ram_rddata,
         chip48_i             => main_chip48,
         ram_bhe_n_o          => main_ram_bhe_n,
         ram_ble_n_o          => main_ram_ble_n,
         ram_we_n_o           => main_ram_we_n,
         ram_oe_n_o           => main_ram_oe_n,

         -- LEDs of the emulated Amiga
         pwr_led_o            => main_pwr_led,
         fdd_led_o            => main_fdd_led,

         -- Simulated ADF drives: per-unit mount status, write-back arming,
         -- dirty-track events and the shared HyperRAM read/write port
         adf_mounted_i        => main_adf_mounted,
         adf_tracks_i         => main_adf_tracks,
         adf_writable_i       => main_adf_writable,
         adf_wr_track_o       => main_adf_wr_track,
         adf_wr_req_o         => main_adf_wr_req,
         adf_wr_ack_i         => main_adf_wr_ack,
         adf_avm_write_o      => main_adf_avm_write,
         adf_avm_read_o       => main_adf_avm_read,
         adf_avm_address_o    => main_adf_avm_address,
         adf_avm_writedata_o  => main_adf_avm_writedata,
         adf_avm_byteenable_o => main_adf_avm_byteenable,
         adf_avm_burstcount_o => main_adf_avm_burstcount,
         adf_avm_readdata_i   => main_adf_avm_readdata,
         adf_avm_readdatavalid_i => main_adf_avm_readdatavalid,
         adf_avm_waitrequest_i   => main_adf_avm_waitrequest,
         adf_avm_rderr_i         => main_adf_avm_rderr,

         -- M2M Keyboard interface
         kb_key_num_i         => a_kb_key_num,
         kb_key_pressed_n_i   => a_kb_key_pressed_n,

         -- Keyboard mapping mode (issue #6): '1' = Amiga positional, '0' = MEGA65 semantic.
         -- Static OSM bit in the core clock domain, wired straight through to keyboard.vhd
         -- (like video_retro15khz_i above).
         keyboard_mode_i      => a_osm(C_MENU_KBD_AMIGA),

         -- Slow RAM (A501) toggle (issue #20): '1' = 512 KB Slow RAM at $C00000 present.
         -- Sampled by amiga_config.vhd during the Amiga-local cold boot above, so the new
         -- topology is installed before Kickstart rebuilds its memory list.
         slow_ram_i           => main_slow_ram,

         -- 8 MB Zorro II Fast RAM: presence (latched by cpu_wrapper's autoconfig at every
         -- CPU reset, so it also takes effect through the cold boot above) and the CPU's
         -- Fast RAM bus, served by fastram_sdram below
         fast_ram_i           => main_fastram_en,
         cpu_020_i            => main_cpu_020,
         cpu_040_i            => main_cpu_040,
         z3_ram_i             => main_z3_ram,
         z3b_ram_i            => main_z3b_ram,
         chipset_i            => main_chipset,
         ntsc_i               => main_ntsc,
         chip_size_i          => main_chip_size,
         fram_sel_o           => main_fram_sel,
         fram_we_o            => main_fram_we,
         fram_addr_o          => main_fram_addr,
         fram_uds_n_o         => main_fram_uds_n,
         fram_lds_n_o         => main_fram_lds_n,
         fram_data_o          => main_fram_wrdata,
         fram_data_i          => main_fram_rddata,
         fram_ready_i         => main_fram_ready,
         fram_state_o         => main_fram_state,
         cpu_cacr_o           => main_cpu_cacr,
         dbg_cpu_addr_o       => main_dbg_cpu_addr,
         dbg_cpu_state_o      => main_dbg_cpu_state,
         dbg_cpu_stall_o      => main_dbg_cpu_stall,
         fp_req_o             => main_fp_req,
         fp_we_o              => main_fp_we,
         fp_line_o            => main_fp_line,
         fp_addr_o            => main_fp_addr,
         fp_be_o              => main_fp_be,
         fp_data_o            => main_fp_wdata,
         fp_data_i            => main_fp_rdata,
         fp_ack_i             => main_fp_ack,
         fram_rtg_o           => main_fram_rtg,
         rtg_ena_o            => fb_ena_o,
         rtg_hsize_o          => fb_hsize_o,
         rtg_vsize_o          => fb_vsize_o,
         rtg_format_o         => main_rtg_format,
         rtg_base_o           => fb_base_o,
         rtg_stride_o         => fb_stride_o,
         rtg_pal_a_o          => fb_pal_a_o,
         rtg_pal_dw_o         => fb_pal_dw_o,
         rtg_pal_wr_o         => fb_pal_wr_o,
         rtg_pal_dr_i         => fb_pal_dr_i,
         blt_sel_o            => main_blt_sel,
         blt_wr_o             => main_blt_wr,
         blt_rs_o             => main_blt_rs,
         blt_din_o            => main_blt_din,
         blt_dout_i           => main_blt_dout,
         c7m_o                => main_c7m,
         --ide_ena_i            => main_ide_ena,
         ide_ena_i            => main_ide_ena and not main_ide_none,  -- 0.7: None = no controller
         gayle_ena_i          => main_gayle,
         ide_irq_i            => main_ide_irq,
         ide_sel_o            => main_ide_sel,
         ide_data_i           => main_ide_rddata,
         ide_ready_i          => main_ide_ready,
         ide_rst_o            => main_ide_rst,
         ids_rdy_o            => main_ids_rdy,
         ids_we_i             => main_ids_we,
         ids_data_i           => main_ids_data,
         ids_last_i           => main_ids_last,
         ids_cons_o           => main_ids_cons,
         fmap_z2_o            => main_fmap_z2,
         fmap_z3_o            => main_fmap_z3,
         fmap_z3base_o        => main_fmap_z3base,
         fmap_z3b_o           => main_fmap_z3b,
         fmap_z3bbase_o       => main_fmap_z3bbase,
         --eth_ena_i            => '1',              -- the network card is always there
         eth_ena_i            => main_eth_card,    -- Megamiga 0.7: the profile's Network Card
         rtg_card_i           => main_rtg_card,    -- Megamiga 0.7: the profile's Graphics Card
         eth_sel_o            => main_eth_sel,
         eth_data_i           => main_eth_rddata,
         eth_ready_i          => main_eth_ready,
         eth_irq_i            => main_eth_irq,
         shr_sel_o            => main_shr_sel,
         shr_data_i           => main_shr_rddata,
         shr_ready_i          => main_shr_ready,
         cart_hrtmon_i        => main_cart_hrtmon,
         cart_ar3_i           => main_cart_ar3,
         cart_freeze_i        => main_menu_freeze,
         osm_block_o          => a_osm_block,

         -- Floppy configuration, plus the Hardware Floppy CIA-B taps,
         -- conditioned real drive status and reconstructed word stream
         -- (front-end below)
         drv_count_i          => main_drv_count,
         hwf_adf_en_i         => main_adf_en,
         hwf_phys_unit_i      => main_hwf_unit,
         hwf_phys_en_i        => main_hwf_en,
         hwf_fdd_ctrl_o       => main_hwf_ctrl,
         hwf_motor_on_o       => main_hwf_motor_on,
         fdd_spinup_i         => a_osm(C_MENU_DRV_SPINUP),
         hwf_change_n_i       => main_hwf_change_n,
         hwf_wprot_n_i        => main_hwf_wprot_n,
         hwf_track0_n_i       => main_hwf_track0_n,
         hwf_ready_n_i        => main_hwf_ready_n,
         hwf_index_i          => main_hwf_index,
         hwf_present_i        => main_hwf_present,
         hwf_rd_data_i        => main_hwf_rd_data,
         hwf_rd_empty_i       => main_hwf_rd_empty,
         hwf_rd_en_o          => main_hwf_rd_en,
         hwf_dsksync_o        => main_hwf_dsksync,
         hwf_served_gray_o    => main_hwf_served_gray,
         hwf_eng_sig_o        => main_hwf_eng_sig,
         hwf_eng_ses_o        => main_hwf_eng_ses,
         hwf_eng_done_o       => main_hwf_eng_done,
         hwf_eng_c64_o        => main_hwf_eng_c64,
         hwf_eng_c256_o       => main_hwf_eng_c256,
         hwf_serving_o        => main_hwf_serving,
         hwf_serving_data_o   => main_hwf_serving_data,
         hwf_pau_sig_o        => main_hwf_pau_sig,
         hwf_pau_att_o        => main_hwf_pau_att,
         hwf_pau_c64_o        => main_hwf_pau_c64,
         hwf_pau_c256_o       => main_hwf_pau_c256,
         hwf_pau_tap_o        => main_hwf_pau_tap,
         hwf_pau_ws_o         => main_hwf_pau_ws,
         hwf_obs_legacy_i     => main_hwf_obs_legacy,
         hwf_wr_valid_o       => main_hwf_wr_valid,
         hwf_wr_data_o        => main_hwf_wr_data,
         hwf_wr_session_o     => main_hwf_wr_session,
         hwf_wr_abort_o       => main_hwf_wr_abort,
         hwf_wr_precomp_o     => main_hwf_wr_precomp,
         hwf_wr_track_o       => main_hwf_wr_track,
         hwf_wr_level_i       => main_hwf_wr_level,
         hwf_wr_busy_i        => main_hwf_wr_busy,
         hwf_wr_ok_i          => main_hwf_wr_ok,
         hwf_selected_i       => main_hwf_selected,
         hwf_wr_precmode_i    => main_hwf_precmode,

         -- MEGA65 joysticks and paddles/mouse/potentiometers
         joy_1_up_n_i         => a_joy_1(4),
         joy_1_down_n_i       => a_joy_1(3),
         joy_1_left_n_i       => a_joy_1(2),
         joy_1_right_n_i      => a_joy_1(1),
         joy_1_fire_n_i       => a_joy_1(0),

         joy_2_up_n_i         => a_joy_2(4),
         joy_2_down_n_i       => a_joy_2(3),
         joy_2_left_n_i       => a_joy_2(2),
         joy_2_right_n_i      => a_joy_2(1),
         joy_2_fire_n_i       => a_joy_2(0),

         pot1_x_i             => a_pots(7 downto 0),
         pot1_y_i             => a_pots(15 downto 8),
         pot2_x_i             => a_pots(23 downto 16),
         pot2_y_i             => a_pots(31 downto 24),
         rtc_i                => a_rtc,

         -- Amiga serial port (PMOD1, see the pin driver below)
         uart_rxd_i           => a_uart_rxd,
         uart_txd_o           => a_uart_txd,
         uart_cts_n_i         => a_uart_cts_n,
         uart_rts_n_o         => a_uart_rts_n,

         aud_raw_l_o          => a_aud_raw_l,     -- Megamiga, November 2026 (rubber banding)
         aud_raw_r_o          => a_aud_raw_r,
         aud_ce_o             => a_aud_ce
      ); -- i_main

   ---------------------------------------------------------------------------------------------
   -- Megamiga, November 2026: rubber banding (doc/developers/rubber-band.md). rb_bridge paces the
   -- Amiga (the gate of amiga_clk) and carries its real-time I/O; the framework's main_clk levels
   -- reach the Amiga's clock domain through synchronizers. All of it is a wire without C_RB.
   ---------------------------------------------------------------------------------------------

   rb_rt_in(6 downto 0)   <= std_logic_vector(to_unsigned(main_kb_key_num_i, 7));
   rb_rt_in(7)            <= main_kb_key_pressed_n_i;
   rb_rt_in(12 downto 8)  <= main_joy_1_up_n_i & main_joy_1_down_n_i & main_joy_1_left_n_i &
                             main_joy_1_right_n_i & main_joy_1_fire_n_i;
   rb_rt_in(17 downto 13) <= main_joy_2_up_n_i & main_joy_2_down_n_i & main_joy_2_left_n_i &
                             main_joy_2_right_n_i & main_joy_2_fire_n_i;
   rb_rt_in(49 downto 18) <= main_pot2_y_i & main_pot2_x_i & main_pot1_y_i & main_pot1_x_i;
   rb_rt_in(50)           <= main_uart_rxd;
   rb_rt_in(51)           <= main_uart_cts_n;

   a_kb_key_num           <= to_integer(unsigned(rb_a_in(6 downto 0))) when
                             unsigned(rb_a_in(6 downto 0)) <= 79 else 0;
   a_kb_key_pressed_n     <= rb_a_in(7);
   a_joy_1                <= rb_a_in(12 downto 8);
   a_joy_2                <= rb_a_in(17 downto 13);
   a_pots                 <= rb_a_in(49 downto 18);
   a_uart_rxd             <= rb_a_in(50);
   a_uart_cts_n           <= rb_a_in(51);

   rb_a_out(0)            <= a_video_ce;
   rb_a_out(1)            <= a_video_ce_ovl;
   rb_a_out(25 downto 2)  <= a_video_red & a_video_green & a_video_blue;
   rb_a_out(26)           <= a_video_vs;
   rb_a_out(27)           <= a_video_hs;
   rb_a_out(28)           <= a_video_hblank;
   rb_a_out(29)           <= a_video_vblank;
   rb_a_out(30)           <= a_video_fl;
   rb_a_out(31)           <= main_vid60;
   rb_a_out(46 downto 32) <= a_aud_raw_l;
   rb_a_out(61 downto 47) <= a_aud_raw_r;
   rb_a_out(62)           <= a_aud_ce;
   rb_a_out(63)           <= main_pwr_led;
   rb_a_out(64)           <= main_fdd_led;
   rb_a_out(65)           <= main_adf_any_dirty;
   rb_a_out(66)           <= main_hd_led;
   rb_a_out(67)           <= a_osm_block;
   rb_a_out(68)           <= a_uart_txd;
   rb_a_out(69)           <= a_uart_rts_n;

   i_rb_bridge : entity work.rb_bridge
      generic map (
         G_RB         => C_RB,
         G_IN_W       => C_RB_IN_W,
         G_OUT_W      => C_RB_OUT_W,
         -- 2026-11-04: 2048 / 12 (72 us) underflowed on the R6 test in Workbench (blitter work
         -- in the vertical blank: VGA blackouts, the CRT's top lines shaking); then 8192 / 14
         G_DELAY      => C_RB_DELAY,
         G_DEPTH_LOG2 => C_RB_DEPTH_LOG2
      )
      port map (
         main_clk_i   => main_clk,
         main_rst_i   => main_rst,
         rb_clk_i     => rb_clk,
         rb_rst_i     => rb_rst,
         gate_o       => rb_gate,
         a_edge_o     => rb_edge,
         a_rst_o      => amiga_rst,
         chip_go_i    => rb_chip_go,
         rt_in_i      => rb_rt_in,
         a_in_o       => rb_a_in,
         a_out_i      => rb_a_out,
         rt_out_o     => rb_rt_out,
         rt_valid_o   => rb_rt_valid,
         rt_under_o   => rb_under,
         rt_minlvl_o  => rb_minlvl,
         rb_lagmax_o  => rb_lagmax,
         rb_lagclr_i  => rb_lagclr
      ); -- i_rb_bridge

   -- the replayed outputs: video and audio stop (no clock enables) while the reader primes
   video_ce_o       <= rb_rt_out(0) and rb_rt_valid;
   video_ce_ovl_o   <= rb_rt_out(1) and rb_rt_valid;
   video_red_o      <= rb_rt_out(25 downto 18);
   video_green_o    <= rb_rt_out(17 downto 10);
   video_blue_o     <= rb_rt_out(9 downto 2);
   video_vs_o       <= rb_rt_out(26);
   video_hs_o       <= rb_rt_out(27);
   video_hblank_o   <= rb_rt_out(28);
   video_vblank_o   <= rb_rt_out(29);
   video_fl_o       <= rb_rt_out(30);
   rt_vid60         <= rb_rt_out(31);
   rt_aud_ce        <= rb_rt_out(62) and rb_rt_valid;
   rt_fdd_led       <= rb_rt_out(64);
   rt_adf_any_dirty <= rb_rt_out(65);
   rt_hd_led        <= rb_rt_out(66);
   osm_block_o      <= rb_rt_out(67);
   main_uart_txd    <= rb_rt_out(68);
   main_uart_rts_n  <= rb_rt_out(69);

   -- audio: main.vhd's filters and volume, or (C_RB) the same in real time on the replayed
   -- Paula output (rb_audio.vhd: the filters' IIR does not close timing at rb_clk)
   i_rb_audio : entity work.rb_audio
      port map (
         clk_i         => main_clk,
         rst_i         => main_rst,
         ce_i          => rt_aud_ce,
         ldata_i       => rb_rt_out(46 downto 32),
         rdata_i       => rb_rt_out(61 downto 47),
         pwr_led_i     => rb_rt_out(63),
         a500_filter_i => main_osm_control_i(C_MENU_A500FILT),
         led_filter_i  => main_osm_control_i(C_MENU_LEDFILT),
         stereo_mix_i  => main_stereo_mix,
         volume_i      => main_volume,
         audio_left_o  => rt_audio_l,
         audio_right_o => rt_audio_r
      ); -- i_rb_audio

   -- Diagnostics (2026-11-04): the clocks the Amiga waits for chip RAM (rb_clk, wraps)
   p_stall : process (rb_clk)
   begin
      if rising_edge(rb_clk) then
         if rb_chip_go = '0' then
            rb_stall <= rb_stall + 1;
         end if;
         -- the largest lag (in-FIFO level, main_clk clocks) of the last 2**26 rb_clk clocks
         rb_lagwin <= rb_lagwin + 1;
         rb_lagclr <= '0';
         if rb_lagwin = 0 then
            if rb_lagmax(23 downto 20) /= 0 then               -- in units of 16 clocks, saturated
               rb_lagsnap <= (others => '1');
            else
               rb_lagsnap <= rb_lagmax(19 downto 4);
            end if;
            rb_lagclr  <= '1';
         end if;
      end if;
   end process p_stall;

   i_cdc_rb_stat : entity work.cdc_stable
      generic map (
         G_DATA_SIZE    => 29,
         G_REGISTER_SRC => true
      )
      port map (
         src_clk_i                => main_clk,
         src_data_i(28 downto 13) => std_logic_vector(rb_under),
         src_data_i(12 downto 0)  => std_logic_vector(rb_minlvl(C_RB_DEPTH_LOG2 downto C_RB_DEPTH_LOG2 - 12)),
         dst_clk_i                => amiga_clk,
         dst_data_o               => a_rb_stat
      ); -- i_cdc_rb_stat

   -- The IDE board's diagnostics firmware (IDE_DIAG) shows this as the UART line's last two words
   -- (dcnt(12), dcnt(13)); ~/aexp-work/rbstat.py turns them into rates:
   --   word 12: clocks the Amiga waited for chip RAM / 256 (24 bits) | underflows (low 8 bits)
   --   word 13: chip_hr's misses / 4 (16 bits) | the largest lag of the last 1.36 s window, in
   --            main_clk clocks (16 bits; an underflow at C_RB_DELAY) (until r6rb-n: reads of
   --            prefetched lines / 4)
   -- rb_stall and chip_hr's counters are rb_clk counters and amiga_clk is a gated copy of rb_clk,
   -- so no CDC; the underflows come from main_clk through i_cdc_rb_stat.
   main_dbg_word <= std_logic_vector(rb_stall(31 downto 8)) & a_rb_stat(20 downto 13) &
                    std_logic_vector(ch_n_miss(17 downto 2)) & std_logic_vector(rb_lagsnap)
                    when C_RB else
                    main_dbg_cpu_addr & main_dbg_cpu_state & main_dbg_cpu_stall;

   main_audio_left_o  <= rt_audio_l when C_RB else a_flt_audio_l;
   main_audio_right_o <= rt_audio_r when C_RB else a_flt_audio_r;

   -- the framework's main_clk levels in the Amiga's clock domain: the settings and the RTC as
   -- whole words (cdc_stable: a word is taken only once it has been stable), the resets through
   -- two flip-flops (they last far longer than the Amiga's longest pause)
   g_rb_sync : if C_RB generate
      i_cdc_rb_osm : entity work.cdc_stable
         generic map (
            G_DATA_SIZE    => 256,
            G_REGISTER_SRC => false
         )
         port map (
            src_clk_i  => main_clk,
            src_data_i => main_osm_control_i,
            dst_clk_i  => rb_clk,
            dst_data_o => a_osm
         ); -- i_cdc_rb_osm

      i_cdc_rb_rtc : entity work.cdc_stable
         generic map (
            G_DATA_SIZE    => 65,
            G_REGISTER_SRC => false
         )
         port map (
            src_clk_i  => main_clk,
            src_data_i => main_rtc_i,
            dst_clk_i  => rb_clk,
            dst_data_o => a_rtc
         ); -- i_cdc_rb_rtc

      p_rb_rst_sync : process (rb_clk)
      begin
         if rising_edge(rb_clk) then
            rb_meta_rst <= main_reset_m2m_i & main_reset_core_i & main_pause_core_i;
            rb_sync_rst <= rb_meta_rst;
         end if;
      end process p_rb_rst_sync;
      a_reset_m2m  <= rb_sync_rst(2);
      a_reset_core <= rb_sync_rst(1);
      a_pause      <= rb_sync_rst(0);
   end generate g_rb_sync;

   g_no_rb_sync : if not C_RB generate
      a_osm        <= main_osm_control_i;
      a_rtc        <= main_rtc_i;
      a_reset_m2m  <= main_reset_m2m_i;
      a_reset_core <= main_reset_core_i;
      a_pause      <= main_pause_core_i;
   end generate g_no_rb_sync;

   ---------------------------------------------------------------------------------------------
   -- Network card (R4/R5/R6): a Zorro II board with the MEGA65's Ethernet port, see
   -- doc/developers/ethernet.md. The CPU side shares cpu_wrapper's ext_* port with the IDE board
   -- (main.vhd splits it); the MAC runs on the RMII clock from eth_clk, which also goes to the
   -- PHY. The station address comes from the FPGA's device DNA.
   ---------------------------------------------------------------------------------------------

   i_eth_clk : entity work.eth_clk
      port map (
         sys_clk_i => clk_i,
         clk50_o   => eth_clk50,
         clk200_o  => eth_clk200,
         rst50_o   => eth_rst50
      ); -- i_eth_clk

   i_eth_dna : entity work.eth_dna
      port map (
         clk_i   => amiga_clk,
         mac_o   => main_eth_mac,
         valid_o => main_eth_mac_vld
      ); -- i_eth_dna

   i_eth_card : entity work.eth_card
      port map (
         clk_i          => amiga_clk,
         rst_i          => main_ide_rst,               -- Amiga reset or RESET instruction
         sel_i          => main_eth_sel,
         rw_i           => not main_fram_we,
         uds_n_i        => main_fram_uds_n,
         lds_n_i        => main_fram_lds_n,
         addr_i         => main_fram_addr(15 downto 1),
         data_i         => main_fram_wrdata,
         data_o         => main_eth_rddata,
         ready_o        => main_eth_ready,
         irq_o          => main_eth_irq,
         mac_init_i     => main_eth_mac,
         mac_init_vld_i => main_eth_mac_vld,
         clk50_i        => eth_clk50,
         clk200_i       => eth_clk200,
         rst50_i        => eth_rst50,
         phy_rxd_i      => eth_rxd_i,
         phy_crsdv_i    => eth_rxdv_i,
         phy_txd_o      => eth_txd_o,
         phy_txen_o     => eth_txen_o,
         phy_mdc_o      => eth_mdc_o,
         phy_mdio_i     => eth_mdio_io,
         phy_mdio_o     => eth_mdio_out,
         phy_mdio_oe_o  => eth_mdio_oe,
         phy_reset_n_o  => eth_reset_o
      ); -- i_eth_card

   eth_clock_o <= eth_clk50;

   ---------------------------------------------------------------------------------------------
   -- Megamiga 0.6.1: the shared folder. $DD4000-$DD5FFF is the memory MiSTerFileSystem (and
   -- Megamiga's MegamigaFS) talks through; the firmware answers its requests from the /amiga
   -- folder of the SD card through device C_DEV_AMIGA_SHARE (see share_buf.vhd).
   ---------------------------------------------------------------------------------------------

   i_share_buf : entity work.share_buf
      port map (
         clk_i          => amiga_clk,
         rst_i          => main_ide_rst,               -- Amiga reset or RESET instruction
         sel_i          => main_shr_sel,
         rw_i           => not main_fram_we,
         uds_n_i        => main_fram_uds_n,
         lds_n_i        => main_fram_lds_n,
         addr_i         => main_fram_addr(12 downto 1),
         data_i         => main_fram_wrdata,
         data_o         => main_shr_rddata,
         ready_o        => main_shr_ready,
         qnice_clk_i    => qnice_clk_i,
         qnice_addr_i   => qnice_dev_addr_i,
         qnice_data_i   => qnice_dev_data_i,
         qnice_ce_i     => qnice_shr_ce,
         qnice_we_i     => qnice_dev_we_i,
         qnice_data_o   => qnice_shr_data
      ); -- i_share_buf
   eth_mdio_io <= eth_mdio_out when eth_mdio_oe = '1' else 'Z';
   eth_led2_o  <= '0';

   ---------------------------------------------------------------------------------------------
   -- Amiga serial port on PMOD1 (R4/R5/R6), main_clk domain
   --
   -- Pin layout = the MegaST (Atari ST core) layout, so the same adapters work: PMOD1 lo
   -- matches the Digilent PmodUSBUART / a MAX3232 module, PMOD1 hi carries MIDI OUT/IN.
   --   p1lo(0) CTS in    p1lo(1) TXD out    p1lo(2) RXD in    p1lo(3) RTS out
   --   p1hi(0) MIDI OUT  p1hi(1) MIDI IN    p1hi(2..3) unused (printer in MegaST)
   -- The Amiga does MIDI through its one serial port (31250 Bd via SERPER), so MIDI OUT
   -- repeats TXD and MIDI IN is ANDed with RXD (both idle high; CORE.xdc pulls the input
   -- pins up, so an empty pin is idle). All signals are 3.3 V TTL at the CIA/Paula pin
   -- level: an RS-232 level shifter (MAX3232) does the inversion a real Amiga's 1488/1489
   -- do. PMOD2 stays unused and unpowered. With the menu item off every pin is high-Z, both
   -- headers are unpowered and Minimig sees the idle levels it saw before (rxd = cts_n = 1).
   ---------------------------------------------------------------------------------------------

   pmod1_en_o <= main_serial_en;
   pmod2_en_o <= '0';

   p1lo_io(0) <= 'Z';
   p1lo_io(1) <= main_uart_txd   when main_serial_en = '1' else 'Z';
   p1lo_io(2) <= 'Z';
   p1lo_io(3) <= main_uart_rts_n when main_serial_en = '1' else 'Z';
   p1hi_io(0) <= main_uart_txd   when main_serial_en = '1' else 'Z';
   p1hi_io(1) <= 'Z';
   p1hi_io(2) <= 'Z';
   p1hi_io(3) <= 'Z';
   p2lo_io    <= (others => 'Z');
   p2hi_io    <= (others => 'Z');

   p_serial_sync : process (main_clk)
   begin
      if rising_edge(main_clk) then
         main_serial_meta <= p1lo_io(2) & p1hi_io(1) & p1lo_io(0);
         main_serial_sync <= main_serial_meta;
         main_serial_en   <= main_osm_control_i(C_MENU_SERIAL);
      end if;
   end process p_serial_sync;

   main_uart_rxd   <= (main_serial_sync(2) and main_serial_sync(1)) when main_serial_en = '1' else '1';
   main_uart_cts_n <= main_serial_sync(0)                           when main_serial_en = '1' else '1';

   ---------------------------------------------------------------------------------------------
   -- 8 MB Zorro II Fast RAM in the board SDRAM (R4/R5/R6), main_clk domain
   --
   -- Synchronous to the core clock: the controller follows the flicker-free clock switch
   -- like everything else in the core, so there is no clock-domain crossing. Reset only
   -- by the clock generator (never by an Amiga reset), so the SDRAM is initialized once
   -- after power-up and the Fast RAM contents survive resets like on real hardware.
   -- On R3 the pins do not exist and main_fram_sel can never assert (main_fastram_en
   -- is '0', so the board is never autoconfig'd); synthesis trims the controller.
   ---------------------------------------------------------------------------------------------

   -- Megamiga, November 2026: the R3/R3A has no SDRAM - amiga_mem_r3 below serves the Amiga
   -- there; amiga_sdram stays instantiated under its name on every board (CORE.xdc and the
   -- sign-off gates find it by that name) and its outputs are selected by C_HAS_SDRAM (on R3
   -- they are unused, synthesis trims the controller)
   i_amiga_sdram : entity work.amiga_sdram
      port map (
         clk_i          => amiga_clk,
         clk4x_i        => main_clk4x,
         rst_i          => amiga_rst,
         c7m_i          => main_c7m,
         ram_addr_i     => main_ram_addr,
         ram_data_i     => main_ram_wrdata,
         ram_data_o     => sd_ram_rddata,
         chip48_o       => sd_chip48,
         ram_bhe_n_i    => main_ram_bhe_n,
         ram_ble_n_i    => main_ram_ble_n,
         ram_we_n_i     => main_ram_we_n,
         ram_oe_n_i     => main_ram_oe_n,
         fram_sel_i     => main_sdram_fram_sel,           -- (not the RTG board memory)
         fram_state_i   => main_fram_state,
         fram_addr_i    => main_fram_addr,
         cpu_020_i      => main_cpu_020,
         fram_uds_n_i   => main_fram_uds_n,
         fram_lds_n_i   => main_fram_lds_n,
         fram_data_i    => main_fram_wrdata,
         fram_data_o    => sd_fram_rddata,
         fram_ready_o   => sd_fram_ready,
         cpu_reset_n_i  => not main_ide_rst,
         cpu_cacr_i     => main_cpu_cacr,
         fp_req_i       => main_fp_req,
         fp_we_i        => main_fp_we,
         fp_line_i      => main_fp_line,
         fp_addr_i      => main_fp_addr,
         fp_be_i        => main_fp_be,
         fp_data_i      => main_fp_wdata,
         fp_data_o      => sd_fp_rdata,
         fp_ack_o       => sd_fp_ack,
         dm_req_i       => ide_dm_req,
         dm_we_i        => ide_dm_we,
         dm_line_i      => ide_dm_line,
         dm_addr_i      => ide_dm_addr,
         dm_be_i        => ide_dm_be,
         dm_data_i      => ide_dm_wdata,
         dm_ack_o       => sd_dm_ack,
         scrub_i        => amiga_chip_scrub,
         scrub_addr_i   => amiga_chip_scrub_addr,
         qnice_clk_i    => qnice_clk_i,
         qnice_rst_i    => qnice_rst_i,
         qnice_addr_i   => qnice_dev_addr_i,
         qnice_data_i   => qnice_dev_data_i,
         qnice_ce_i     => qnice_kick_ce,
         qnice_we_i     => qnice_dev_we_i,
         qnice_wait_o   => sd_kick_wait,
         qnice_kick_1mb_i => qnice_kick_1mb,
         kick_busy_o    => sd_kick_busy,
         pause_i        => main_sdram_pause,
         maint_idle_o   => sd_maint_idle,
         qnice_ar3_ce_i => qnice_ar3_ce,
         cart_init_i    => main_cart_init,
         cart_type_i    => main_cart_type,
         cart_aga_i     => main_chipset(1),                -- "10" = AGA
         cart_chip_i    => main_chip_size,
         cart_busy_o    => sd_cart_busy,
         -- Megamiga: the floppy port is unused - the ADF images are read from the SD card
         -- (adf_sd.vhd) and the IDE boot ROM is in block RAM (flp_bram.vhd), so its half of
         -- SDRAM bank 0 (column bit 9 = 1) is free
         flp_rst_i               => amiga_rst,
         flp_avm_write_i         => '0',
         flp_avm_read_i          => '0',
         flp_avm_address_i       => (others => '0'),
         flp_avm_writedata_i     => (others => '0'),
         flp_avm_byteenable_i    => "11",
         flp_avm_burstcount_i    => x"01",
         flp_avm_readdata_o      => open,
         flp_avm_readdatavalid_o => open,
         flp_avm_waitrequest_o   => open,

         sdram_clk_o    => sdram_clk_o,
         sdram_cke_o    => sdram_cke_o,
         sdram_ras_n_o  => sdram_ras_n_o,
         sdram_cas_n_o  => sdram_cas_n_o,
         sdram_we_n_o   => sdram_we_n_o,
         sdram_cs_n_o   => sdram_cs_n_o,
         sdram_ba_o     => sdram_ba_o,
         sdram_a_o      => sdram_a_o,
         sdram_dqml_o   => sdram_dqml_o,
         sdram_dqmh_o   => sdram_dqmh_o,
         sdram_dq_io    => sdram_dq_io
      ); -- i_amiga_sdram

   g_mem_r3 : if not C_HAS_SDRAM generate

   ---------------------------------------------------------------------------------------------
   -- Megamiga, November 2026: the memory of the MEGA65 R3/R3A (amiga_mem_r3.vhd): chip and
   -- slow RAM in 1 MB of block RAM, the Kickstart and 4 MB of Zorro II Fast RAM in HyperRAM,
   -- reached through the RTG card's HyperRAM path below (main_vram_avm_*: the clock-crossing
   -- FIFO, the write combiner, the arbiter), which has no RTG card on R3.
   -- Not on R3: the 68040's port, IDE DMA (the IDE board's fmap_* are 0: PIO), cartridges.
   ---------------------------------------------------------------------------------------------
   p_r3_mem_rst : process (amiga_clk)
   begin
      if rising_edge(amiga_clk) then
         r3_mem_rst <= amiga_rst or a_reset_m2m or a_reset_core;   -- see the declaration
      end if;
   end process p_r3_mem_rst;

   i_amiga_mem_r3 : entity work.amiga_mem_r3
      generic map (
         G_KICK_BRAM    => C_RB                    -- rubber banding: chip RAM takes its HyperRAM words
      )
      port map (
         clk_i          => amiga_clk,
         --rst_i          => amiga_rst,
         rst_i          => r3_mem_rst,
         ram_addr_i     => main_ram_addr,
         ram_data_i     => main_ram_wrdata,
         ram_data_o     => r3_ram_rddata,
         chip48_o       => r3_chip48,
         ram_bhe_n_i    => main_ram_bhe_n,
         ram_ble_n_i    => main_ram_ble_n,
         ram_we_n_i     => main_ram_we_n,
         ram_oe_n_i     => main_ram_oe_n,
         fram_sel_i     => main_sdram_fram_sel,
         fram_state_i   => main_fram_state,
         fram_addr_i    => main_fram_addr,
         cpu_020_i      => main_cpu_020,
         fram_uds_n_i   => main_fram_uds_n,
         fram_lds_n_i   => main_fram_lds_n,
         fram_data_i    => main_fram_wrdata,
         fram_data_o    => r3_fram_rddata,
         fram_ready_o   => r3_fram_ready,
         cpu_reset_n_i  => not main_ide_rst,
         scrub_i        => amiga_chip_scrub,
         scrub_addr_i   => amiga_chip_scrub_addr,
         qnice_clk_i    => qnice_clk_i,
         qnice_rst_i    => qnice_rst_i,
         qnice_addr_i   => qnice_dev_addr_i,
         qnice_data_i   => qnice_dev_data_i,
         qnice_ce_i     => qnice_kick_ce,
         qnice_we_i     => qnice_dev_we_i,
         qnice_wait_o   => r3_kick_wait,
         kick_busy_o    => r3_kick_busy,
         maint_idle_o   => r3_maint_idle,
         dbg_o          => open,                   -- (diag builds: the diag word)
         avm_write_o         => r3_avm_write,
         avm_read_o          => r3_avm_read,
         avm_address_o       => r3_avm_address,
         avm_writedata_o     => r3_avm_writedata,
         avm_byteenable_o    => r3_avm_byteenable,
         avm_burstcount_o    => r3_avm_burstcount,
         avm_readdata_i      => main_vram_avm_readdata,
         avm_readdatavalid_i => main_vram_avm_readdatavalid,
         avm_waitrequest_i   => main_vram_avm_waitrequest
      ); -- i_amiga_mem_r3

   end generate g_mem_r3;

   ---------------------------------------------------------------------------------------------
   -- Megamiga, November 2026: rubber banding - chip and slow RAM in HyperRAM (chip_hr.vhd on the
   -- free-running rb_clk, behind a 16 KB 4-way cache, doc/developers/rubber-band.md). It stops the
   -- Amiga's clock (rb_chip_go) while a read waits for its word. amiga_mem_r3's block RAM above has
   -- no reader then and is trimmed; the Kickstart is in block RAM (amiga_mem_r3 G_KICK_BRAM).
   -- HyperRAM words (16 bits), all 8 MB:
   --   000000-0FFFFF  the scaler's framebuffer
   --   100000-2FFFFF  Zorro II Fast RAM, 4 MB (amiga_mem_r3)
   --   300000-3FFFFF  chip RAM, 2 MB    (banks 0000-0011 of the banked address)
   --   380000-3BFFFF  slow RAM, 512 KB  (bank 1000: the upper half of the chip RAM's words, so
   --                                     only with up to 1 MB chip RAM - prof_decode)
   -- Any other bank on the chipset port (the Kickstart's: its reads go through cpu_wrapper's
   -- ram* port, 1 MB Kickstart, cartridges: none on R3) reads 0 and writes nothing, as
   -- amiga_mem_r3's block RAM did.
   ---------------------------------------------------------------------------------------------
   g_chip_hr : if C_RB generate
      -- the cold-boot scrub owns the port while amiga_chip_scrub (the Amiga is in reset then)
      ch_ram_addr   <= "0000" & amiga_chip_scrub_addr when amiga_chip_scrub = '1' else main_ram_addr;
      ch_ram_wrdata <= (others => '0')              when amiga_chip_scrub = '1' else main_ram_wrdata;
      ch_ram_bhe_n  <= '0'                          when amiga_chip_scrub = '1' else main_ram_bhe_n;
      ch_ram_ble_n  <= '0'                          when amiga_chip_scrub = '1' else main_ram_ble_n;
      ch_ram_we_n   <= '0'                          when amiga_chip_scrub = '1' else main_ram_we_n;
      ch_ram_oe_n   <= '1'                          when amiga_chip_scrub = '1' else main_ram_oe_n;

      ch_valid   <= '1' when ch_ram_addr(22 downto 21) = "00" or ch_ram_addr(22 downto 19) = "1000" else '0';
      ch_hr_addr <= "11"   & ch_ram_addr(20 downto 1)        when ch_ram_addr(22 downto 21) = "00" else
                    "1110" & ch_ram_addr(18 downto 1);
      ch_hr_we_n <= ch_ram_we_n or not ch_valid;
      ch_hr_oe_n <= ch_ram_oe_n or not ch_valid;
      ch_ram_rddata <= ch_hr_rddata when ch_valid = '1' else (others => '0');
      -- chip48 NOT masked: chip_hr holds it from a read until the next one (as sdram_ctrl.v does),
      -- and Denise takes it half a 7 MHz cycle after the read, when ch_ram_addr already shows the
      -- next slot (the CPU in Kickstart or Fast RAM: ch_valid '0'). A mask on the current address
      -- zeroed the three words behind the first of every 64-bit fetch (R6 test r6rb-b/-c,
      -- 2026-11-04: Workbench after SetPatch, FMODE 3). Only Denise reads it, after its own
      -- bitplane/sprite fetches, which are always chip RAM.
      ch_chip48     <= ch_hr_chip48;

      p_ch_rst : process (rb_clk)
      begin
         if rising_edge(rb_clk) then
            ch_rst <= rb_rst or a_reset_m2m or a_reset_core;
         end if;
      end process p_ch_rst;

      i_chip_hr : entity work.chip_hr
         generic map (
            G_SET_BITS  => 7,                       -- 16 KB, 4 ways (a bigger first level misses timing)
            G_L2_BITS   => 10,                      -- + 128 KB second level (16 KB lost Workbench's
                                                    -- line blits to the bitplane stream: rubber-band.md)
            G_BASE_WORD => 0                        -- ch_hr_addr is the HyperRAM word
         )
         port map (
            clk_i               => rb_clk,
            --rst_i               => rb_rst,
            rst_i               => ch_rst,          -- with the HyperRAM side (see ch_rst)
            a_edge_i            => rb_edge,
            go_o                => rb_chip_go,
            ram_addr_i          => ch_hr_addr,
            ram_data_i          => ch_ram_wrdata,
            ram_bhe_n_i         => ch_ram_bhe_n,
            ram_ble_n_i         => ch_ram_ble_n,
            ram_we_n_i          => ch_hr_we_n,
            ram_oe_n_i          => ch_hr_oe_n,
            ram_data_o          => ch_hr_rddata,
            chip48_o            => ch_hr_chip48,
            avm_write_o         => ch_avm_write,
            avm_read_o          => ch_avm_read,
            avm_address_o       => ch_avm_address,
            avm_writedata_o     => ch_avm_writedata,
            avm_byteenable_o    => ch_avm_byteenable,
            avm_burstcount_o    => ch_avm_burstcount,
            avm_readdata_i      => ch_avm_readdata,
            avm_readdatavalid_i => ch_avm_readdatavalid,
            avm_waitrequest_i   => ch_avm_waitrequest,
            n_read_o            => ch_n_read,
            n_miss_o            => ch_n_miss,
            n_pfhit_o           => ch_n_pfhit,
            n_flush_o           => ch_n_flush
         ); -- i_chip_hr

      -- into the HyperRAM clock; on the hr_clk side it takes the RTG blitter's arbiter port
      -- (no blitter on R3)
      i_avm_fifo_chip : entity work.avm_fifo
         generic map (
            G_WR_DEPTH     => 32,                   -- a 16-word write burst, with room
            G_RD_DEPTH     => 32,                   -- a 16-word line fill, with room
            G_FILL_SIZE    => 1,
            G_ADDRESS_SIZE => 32,
            G_DATA_SIZE    => 16
         )
         port map (
            s_clk_i               => rb_clk,
            --s_rst_i               => rb_rst,
            s_rst_i               => ch_rst,
            s_avm_waitrequest_o   => ch_avm_waitrequest,
            s_avm_write_i         => ch_avm_write,
            s_avm_read_i          => ch_avm_read,
            s_avm_address_i       => ch_avm_address,
            s_avm_writedata_i     => ch_avm_writedata,
            s_avm_byteenable_i    => ch_avm_byteenable,
            s_avm_burstcount_i    => ch_avm_burstcount,
            s_avm_readdata_o      => ch_avm_readdata,
            s_avm_readdatavalid_o => ch_avm_readdatavalid,
            m_clk_i               => hr_clk_i,
            m_rst_i               => hr_rst_i,
            m_avm_waitrequest_i   => hr_blt_avm_waitrequest,
            m_avm_write_o         => hr_ch_avm_write,
            m_avm_read_o          => hr_ch_avm_read,
            m_avm_address_o       => hr_ch_avm_address,
            m_avm_writedata_o     => hr_ch_avm_writedata,
            m_avm_byteenable_o    => hr_ch_avm_byteenable,
            m_avm_burstcount_o    => hr_ch_avm_burstcount,
            m_avm_readdata_i      => hr_blt_avm_readdata,
            m_avm_readdatavalid_i => hr_blt_avm_readdatavalid
         ); -- i_avm_fifo_chip
   end generate g_chip_hr;

   g_no_chip_hr : if not C_RB generate
      rb_chip_go           <= '1';
      ch_n_miss            <= (others => '0');
      ch_n_pfhit           <= (others => '0');
      ch_ram_rddata        <= (others => '0');
      ch_chip48            <= (others => '0');
      hr_ch_avm_write      <= '0';
      hr_ch_avm_read       <= '0';
      hr_ch_avm_address    <= (others => '0');
      hr_ch_avm_writedata  <= (others => '0');
      hr_ch_avm_byteenable <= (others => '0');
      hr_ch_avm_burstcount <= (others => '0');
   end generate g_no_chip_hr;

   -- Megamiga, November 2026: SDRAM (R4-R6) or the R3 memory
   --main_ram_rddata   <= sd_ram_rddata  when C_HAS_SDRAM else r3_ram_rddata;
   --main_chip48       <= sd_chip48      when C_HAS_SDRAM else r3_chip48;
   main_ram_rddata   <= sd_ram_rddata  when C_HAS_SDRAM else ch_ram_rddata when C_RB else r3_ram_rddata;
   main_chip48       <= sd_chip48      when C_HAS_SDRAM else ch_chip48     when C_RB else r3_chip48;
   main_sdram_rddata <= sd_fram_rddata when C_HAS_SDRAM else r3_fram_rddata;
   main_sdram_ready  <= sd_fram_ready  when C_HAS_SDRAM else r3_fram_ready;
   qnice_kick_wait   <= sd_kick_wait   when C_HAS_SDRAM else r3_kick_wait;
   main_kick_busy    <= sd_kick_busy   when C_HAS_SDRAM else r3_kick_busy;
   main_maint_idle   <= sd_maint_idle  when C_HAS_SDRAM else r3_maint_idle;
   main_fp_rdata     <= sd_fp_rdata    when C_HAS_SDRAM else (others => '0');
   main_fp_ack       <= sd_fp_ack      when C_HAS_SDRAM else main_fp_req;   -- (no 68040 on R3)
   ide_dm_ack        <= sd_dm_ack      when C_HAS_SDRAM else ide_dm_req;    -- (no IDE DMA on R3)
   main_cart_busy    <= sd_cart_busy   when C_HAS_SDRAM else '0';

   ---------------------------------------------------------------------------------------------
   -- IDE board: RIPPLE-compatible Zorro II IDE controller, main_clk domain for the Amiga side
   --
   -- An HDF on the SD card is the drive; the QNICE firmware serves the ATA commands through
   -- device C_DEV_AMIGA_IDE. Its boot ROM (lide.device) is read from HyperRAM
   -- (C_HMAP_IDE_ROM, loaded through C_DEV_AMIGA_IDEROM). The board joins the autoconfig
   -- chain only when the firmware enables it (board_ena_o, latched at the next CPU reset).
   ---------------------------------------------------------------------------------------------

   i_ide_board : entity work.ide_board
      generic map (
         G_ROM_BASE              => C_HMAP_IDE_ROM(9 downto 0) & x"000"
      )
      port map (
         clk_i                   => amiga_clk,
         rst_i                   => main_ide_rst,
         sel_i                   => main_ide_sel,
         rw_i                    => not main_fram_we,
         uds_n_i                 => main_fram_uds_n,
         lds_n_i                 => main_fram_lds_n,
         gayle_i                 => main_gayle,
         --dbg_cpu_i               => main_dbg_cpu_addr & main_dbg_cpu_state & main_dbg_cpu_stall,
         dbg_cpu_i               => main_dbg_word,      -- Megamiga, November 2026 (rubber banding)
         addr_i                  => main_fram_addr(18 downto 1),
         data_i                  => main_fram_wrdata,
         data_o                  => main_ide_rddata,
         ready_o                 => main_ide_ready,
         board_ena_o             => main_ide_ena,
         activity_o              => main_ide_activity,
         irq_o                   => main_ide_irq,
         ids_rdy_i               => main_ids_rdy,
         ids_we_o                => main_ids_we,
         ids_data_o              => main_ids_data,
         ids_last_o              => main_ids_last,
         ids_cons_i              => main_ids_cons,
         -- Megamiga, November 2026: no IDE DMA on R3 (its memory port is the SDRAM's): the
         -- board refuses every range there and lide.device copies with the CPU. Original:
         --fmap_z2_i               => main_fmap_z2,
         fmap_z2_i               => main_fmap_z2 and C_SDRAM_SL,
         fmap_ar3_i              => main_cart_ar3,
         fmap_z3_i               => main_fmap_z3,
         fmap_z3base_i           => main_fmap_z3base,
         fmap_z3b_i              => main_fmap_z3b,
         fmap_z3bbase_i          => main_fmap_z3bbase,
         dm_req_o                => ide_dm_req,
         dm_we_o                 => ide_dm_we,
         dm_line_o               => ide_dm_line,
         dm_addr_o               => ide_dm_addr,
         dm_be_o                 => ide_dm_be,
         dm_data_o               => ide_dm_wdata,
         dm_rdata_i              => main_fp_rdata,
         dm_ack_i                => ide_dm_ack,

         rom_avm_read_o          => main_iderom_avm_read,
         rom_avm_address_o       => main_iderom_avm_address,
         rom_avm_waitrequest_i   => main_iderom_avm_waitrequest,
         rom_avm_readdata_i      => main_iderom_avm_readdata,
         rom_avm_readdatavalid_i => main_iderom_avm_readdatavalid,

         qnice_clk_i             => qnice_clk_i,
         qnice_rst_i             => qnice_rst_i,
         qnice_addr_i            => qnice_dev_addr_i,
         qnice_data_i            => qnice_dev_data_i,
         qnice_ce_i              => qnice_ide_ce,
         qnice_we_i              => qnice_dev_we_i,
         qnice_data_o            => qnice_ide_data,
         qnice_wait_o            => qnice_ide_wait,

         -- the sector engine on the SD host controller's engine port (Megamiga: shared with
         -- the ADF track buffer through sd_eng_arb below)
         sd_slot_o               => qnice_ide_c2q(C2Q_SLOT),
         sd_ready_i              => qnice_ide_q2c(Q2C_READY),
         sd_gnt_i                => qnice_ide_gnt,
         sd_start_o              => qnice_ide_c2q(C2Q_START),
         sd_write_o              => qnice_ide_c2q(C2Q_WRITE),
         sd_addr_o               => qnice_ide_c2q(C2Q_ADDR),
         sd_count_o              => qnice_ide_c2q(C2Q_COUNT),
         sd_limit_o              => qnice_ide_c2q(C2Q_LIMIT),
         sd_abort_o              => qnice_ide_c2q(C2Q_ABORT),
         sd_busy_i               => qnice_ide_q2c(Q2C_BUSY),
         sd_done_i               => qnice_ide_q2c(Q2C_DONE),
         sd_error_i              => qnice_ide_q2c(Q2C_ERROR),
         sd_blk_i                => qnice_ide_q2c(Q2C_BLK),
         sd_rd_we_i              => qnice_ide_q2c(Q2C_RDWE),
         sd_rd_blk_i             => qnice_ide_q2c(Q2C_RDBLK),
         sd_rd_idx_i             => qnice_ide_q2c(Q2C_RDIDX),
         sd_rd_data_i            => qnice_ide_q2c(Q2C_RDDATA),
         sd_wr_blk_i             => qnice_ide_q2c(Q2C_WRBLK),
         sd_wr_idx_i             => qnice_ide_q2c(Q2C_WRIDX),
         sd_wr_data_o            => qnice_ide_c2q(C2Q_WRDATA)
      ); -- i_ide_board

   ---------------------------------------------------------------------------------------------
   -- Megamiga: the ADF disk images straight from the SD card. adf_sd serves the track
   -- engine's memory port from a one-track buffer that it fills from and writes back to the
   -- file on the card (extent map from the firmware, windows 0xFFFC/0xFFFD of the ADF
   -- devices); it shares the SD host controller's engine port with the IDE sector engine.
   ---------------------------------------------------------------------------------------------

   i_adf_sd : entity work.adf_sd
      generic map (
         G_BASE_DF0          => C_HMAP_ADF_DF0(9 downto 0) & x"000",
         G_BASE_DF1          => C_HMAP_ADF_DF1(9 downto 0) & x"000",
         G_BASE_DF2          => C_HMAP_ADF_DF2(9 downto 0) & x"000"
      )
      port map (
         clk_main_i          => amiga_clk,
         rst_main_i          => amiga_rst,
         avm_write_i         => main_adf_avm_write,
         avm_read_i          => main_adf_avm_read,
         avm_address_i       => main_adf_avm_address,
         avm_writedata_i     => main_adf_avm_writedata,
         avm_readdata_o      => main_adf_avm_readdata,
         avm_readdatavalid_o => main_adf_avm_readdatavalid,
         avm_rderr_o         => main_adf_avm_rderr,
         avm_waitrequest_o   => main_adf_avm_waitrequest,
         dirty_main_o        => main_adfsd_dirty,
         clk_i               => qnice_clk_i,
         rst_i               => qnice_rst_i,
         qnice_ce_i          => qnice_adfsd_ce,
         qnice_we_i          => qnice_dev_we_i,
         qnice_unit_i        => qnice_adfsd_unit,
         qnice_map_i         => qnice_adfsd_map,
         qnice_addr_i        => qnice_dev_addr_i(11 downto 0),
         qnice_data_i        => qnice_dev_data_i,
         qnice_data_o        => qnice_adfsd_data,
         sd_req_o            => qnice_adfsd_req,
         sd_gnt_i            => qnice_adfsd_gnt,
         sd_slot_o           => qnice_adfsd_c2q(C2Q_SLOT),
         sd_ready_i          => qnice_adfsd_q2c(Q2C_READY),
         sd_start_o          => qnice_adfsd_c2q(C2Q_START),
         sd_write_o          => qnice_adfsd_c2q(C2Q_WRITE),
         sd_addr_o           => qnice_adfsd_c2q(C2Q_ADDR),
         sd_count_o          => qnice_adfsd_c2q(C2Q_COUNT),
         sd_limit_o          => qnice_adfsd_c2q(C2Q_LIMIT),
         sd_abort_o          => qnice_adfsd_c2q(C2Q_ABORT),
         sd_busy_i           => qnice_adfsd_q2c(Q2C_BUSY),
         sd_done_i           => qnice_adfsd_q2c(Q2C_DONE),
         sd_error_i          => qnice_adfsd_q2c(Q2C_ERROR),
         sd_blk_i            => qnice_adfsd_q2c(Q2C_BLK),
         sd_rd_we_i          => qnice_adfsd_q2c(Q2C_RDWE),
         sd_rd_blk_i         => qnice_adfsd_q2c(Q2C_RDBLK),
         sd_rd_idx_i         => qnice_adfsd_q2c(Q2C_RDIDX),
         sd_rd_data_i        => qnice_adfsd_q2c(Q2C_RDDATA),
         sd_wr_blk_i         => qnice_adfsd_q2c(Q2C_WRBLK),
         sd_wr_idx_i         => qnice_adfsd_q2c(Q2C_WRIDX),
         sd_wr_data_o        => qnice_adfsd_c2q(C2Q_WRDATA)
      ); -- i_adf_sd

   i_sd_eng_arb : entity work.sd_eng_arb
      port map (
         clk_i     => qnice_clk_i,
         rst_i     => qnice_rst_i,
         a_c2q_i   => qnice_ide_c2q,
         a_q2c_o   => qnice_ide_q2c,
         gnt_a_o   => qnice_ide_gnt,
         b_c2q_i   => qnice_adfsd_c2q,
         b_q2c_o   => qnice_adfsd_q2c,
         req_b_i   => qnice_adfsd_req,
         gnt_b_o   => qnice_adfsd_gnt,
         c2q_o     => sd_eng_o,
         q2c_i     => sd_eng_i
      ); -- i_sd_eng_arb

   ---------------------------------------------------------------------------------------------
   -- Amiga memory decode (main_clk domain)
   ---------------------------------------------------------------------------------------------

   -- bank decode of the banked word address (see header comment)
   main_chip_sel <= '1' when main_ram_addr(22 downto 19) = "0000" else '0';
   main_slow_sel <= '1' when main_ram_addr(22 downto 19) = "1000" else '0';
   main_kick_sel <= '1' when main_ram_addr(22 downto 19) = "1111" else '0';

   -- (the read data comes straight from amiga_sdram.vhd)

   ---------------------------------------------------------------------------------------------
   -- Audio and video settings (QNICE clock domain)
   ---------------------------------------------------------------------------------------------

   -- RTG native resolution: which HDMI mode shows the RTG screenmode 1:1 (or exactly 2:1,
   -- the doubled low-resolution modes). Everything else stays scaled. fb_* are the RTG
   -- registers (main.vhd, core clock), read back from the output ports.
   p_rtgv : process (amiga_clk)
      variable w, h : natural range 0 to 4095;
   begin
      if rising_edge(amiga_clk) then
         w := to_integer(unsigned(fb_hsize_o));
         h := to_integer(unsigned(fb_vsize_o));
         main_rtgv <= C_RTGV_NONE;
         if fb_ena_o = '1' then
            if    (w =  640 and h = 480) or (w = 320 and h = 240) then main_rtgv <= C_RTGV_640;
            elsif (w =  800 and h = 600) or (w = 400 and h = 300) then main_rtgv <= C_RTGV_800;
            elsif (w = 1024 and h = 768) or (w = 512 and h = 384) then main_rtgv <= C_RTGV_1024;
            elsif (w = 1280 and h = 720) or (w = 640 and h = 360) then main_rtgv <= C_RTGV_720P;
            elsif (w = 1920 and h = 1080) or (w = 960 and h = 540) then main_rtgv <= C_RTGV_1080P;
            end if;
         end if;
      end if;
   end process p_rtgv;

   i_cdc_rtgv : entity work.cdc_stable
      generic map (
         G_DATA_SIZE    => 3,
         G_REGISTER_SRC => false              -- main_rtgv is a register
      )
      port map (
         src_clk_i     => amiga_clk,
         src_data_i    => main_rtgv,
         dst_clk_i     => qnice_clk_i,
         dst_data_o    => qnice_rtgv_cdc
      ); -- i_cdc_rtgv

   -- HDMI follows a new code only after it stayed the same for C_RTGV_SETTLE cycles: no
   -- resync for the intermediate states while the driver changes the mode (and the
   -- multi-bit code is coherent by then).
   p_rtgv_settle : process (qnice_clk_i)
   begin
      if rising_edge(qnice_clk_i) then
         if qnice_rtgv_cdc /= qnice_rtgv_last then
            qnice_rtgv_last <= qnice_rtgv_cdc;
            qnice_rtgv_cnt  <= 0;
         elsif qnice_rtgv_cnt /= C_RTGV_SETTLE then
            qnice_rtgv_cnt  <= qnice_rtgv_cnt + 1;
         else
            qnice_rtgv      <= qnice_rtgv_last;
         end if;
         if qnice_rst_i = '1' then
            qnice_rtgv_last <= C_RTGV_NONE;
            qnice_rtgv_cnt  <= 0;
            qnice_rtgv      <= C_RTGV_NONE;
         end if;
      end if;
   end process p_rtgv_settle;

   qnice_rtg_native <= '1' when qnice_osm_control_i(C_MENU_RTG_NATIVE) = '1' and qnice_rtgv /= C_RTGV_NONE else '0';

   -- Megamiga 0.7 NTSC: HDMI follows the Amiga's field rate (main.vhd video_60hz_o): 50 Hz
   -- (PAL) or 60 Hz (NTSC - the menu's NTSC toggle, Kickstart's boot menu or a program that
   -- writes BEAMCON0). Like the RTG mode it must stay the same for C_RTGV_SETTLE (100 ms)
   -- before HDMI follows: every HDMI mode change makes the display resync.
   i_cdc_vid60 : entity work.cdc_stable
      generic map (
         G_DATA_SIZE    => 1,
         G_REGISTER_SRC => false              -- main_vid60 is a register
      )
      port map (
         src_clk_i     => amiga_clk,
         src_data_i(0) => main_vid60,
         dst_clk_i     => qnice_clk_i,
         dst_data_o(0) => qnice_vid60_cdc
      ); -- i_cdc_vid60

   p_vid60_settle : process (qnice_clk_i)
   begin
      if rising_edge(qnice_clk_i) then
         if qnice_vid60_cdc /= qnice_vid60_last then
            qnice_vid60_last <= qnice_vid60_cdc;
            qnice_vid60_cnt  <= 0;
         elsif qnice_vid60_cnt /= C_RTGV_SETTLE then
            qnice_vid60_cnt  <= qnice_vid60_cnt + 1;
         else
            qnice_vid60      <= qnice_vid60_last;
         end if;
         if qnice_rst_i = '1' then
            qnice_vid60_last <= '0';
            qnice_vid60_cnt  <= 0;
            qnice_vid60      <= '0';
         end if;
      end if;
   end process p_vid60_settle;

   -- Default (fall-through) is 720p 50 Hz 16:9. The RTG modes (M2M-UPSTREAM rtg-native-modes
   -- adds 1024x768 and 1080p30) only while the RTG card shows one of their resolutions.
   -- Megamiga 0.7 NTSC: at 60 Hz the radio's 720p is 720p 60 Hz and both 576p are 480p 59.94 Hz
   -- (the framework has no 5:4 window for 480p: 4:3 there too).
   qnice_video_mode_o <= C_VIDEO_HDMI_640_60   when qnice_rtg_native = '1' and qnice_rtgv = C_RTGV_640   else
                         C_VIDEO_SVGA_800_60   when qnice_rtg_native = '1' and qnice_rtgv = C_RTGV_800   else
                         C_VIDEO_SVGA_1024_60  when qnice_rtg_native = '1' and qnice_rtgv = C_RTGV_1024  else
                         C_VIDEO_HDMI_16_9_60  when qnice_rtg_native = '1' and qnice_rtgv = C_RTGV_720P  else
                         C_VIDEO_HDMI_1080_30  when qnice_rtg_native = '1' and qnice_rtgv = C_RTGV_1080P else
                         C_VIDEO_HDMI_720_5994 when qnice_vid60 = '1' and (qnice_osm_control_i(C_MENU_HDMI_5_4_50) = '1' or
                                                                          qnice_osm_control_i(C_MENU_HDMI_4_3_50) = '1') else
                         C_VIDEO_HDMI_16_9_60  when qnice_vid60 = '1' else
                         C_VIDEO_HDMI_5_4_50   when qnice_osm_control_i(C_MENU_HDMI_5_4_50)    = '1' else
                         C_VIDEO_HDMI_4_3_50   when qnice_osm_control_i(C_MENU_HDMI_4_3_50)    = '1' else
                         C_VIDEO_HDMI_16_9_50;

   -- Use On-Screen-Menu selections to configure several audio and video settings
   -- Video and audio mode control
   qnice_dvi_o                <= qnice_osm_control_i(C_MENU_HDMI_DVI);        -- 0=HDMI (with sound), 1=DVI (no sound)

   -- VGA (analog) output mode, three-way radio in the OSM (decode as in
   -- C64MEGA65). The Amiga outputs a 15.625 kHz signal:
   --   Standard          = scandoubler on -> 31.25 kHz RGBHV, VGA monitors lock
   --                       (see .research/INTEGRATION-SPEC-video-audio.md section 4)
   --   15 kHz with HS/VS = raw 15.625 kHz RGB, separate syncs (retro CRTs)
   --   15 kHz with CSYNC = raw 15.625 kHz RGB, composite sync (SCART/RGB CRTs)
   -- In the 15 kHz modes a CRT displays interlace natively (the half-line
   -- vsync offset passes through) - the most authentic Amiga picture.
   qnice_scandoubler_o        <= (not qnice_osm_control_i(C_MENU_VGA_15KHZHSVS)) and
                                 (not qnice_osm_control_i(C_MENU_VGA_15KHZCS));
   qnice_retro15kHz_o         <= qnice_osm_control_i(C_MENU_VGA_15KHZHSVS) or
                                 qnice_osm_control_i(C_MENU_VGA_15KHZCS);
   qnice_csync_o              <= qnice_osm_control_i(C_MENU_VGA_15KHZCS);

   qnice_audio_mute_o         <= '0';                                         -- audio is not muted
   qnice_audio_filter_o       <= '0';                                         -- raw Paula output; "Audio improvements"
                                                                              -- menu item removed for now
   -- No zoom/crop menu item; '1' = ascal's output window is the whole HDMI picture (not the
   -- 4:3 window of the 16:9 modes), so a native RTG screenmode is shown 1:1. The input crop
   -- this also selects is not used while ascal shows the framebuffer.
   qnice_zoom_crop_o          <= qnice_rtg_native;
   qnice_osm_cfg_scaling_o    <= qnice_osm_control_i(C_MENU_OSM_SCALING);

   -- ascal mode: with ASCAL_USAGE=1 (AUSE_CUSTOM) in config.vhd these inputs to
   -- the QNICE co-processor are ignored (the CSR ascal-autosync bit is cleared);
   -- the HDMI Filter dispatcher in CORE/m2m-rom/m2m-rom.asm owns the ascal mode
   -- and the polyphase coefficient RAM. Keep them tied off, like C64MEGA65 V6.
   qnice_ascal_mode_o         <= "00";
   qnice_ascal_polyphase_o    <= '0';

   -- ascal triple-buffering
   -- @TODO: Right now, the M2M framework only supports OFF, so do not touch until the framework is upgraded
   qnice_ascal_triplebuf_o    <= '0';

   -- Flip joystick ports (i.e. the joystick in port 2 is used as joystick 1 and vice versa)
   qnice_flip_joyports_o      <= '0';

   ---------------------------------------------------------------------------------------------
   -- Core specific device handling (QNICE clock domain)
   --
   -- Device map (QNICE dev_addr is a BYTE address into the Amiga memories;
   -- even byte = data bits 15:8 (lane U), odd byte = bits 7:0 (lane L)):
   --   0x0100  C_DEV_AMIGA_KICK    1 MB  Kickstart ROM (256 KB, 512 KB or 1 MB: AROS)
   --   0x0103  C_DEV_AMIGA_ADF0  df0 ADF mount buffer in HyperRAM + CSR window 0xFFFF
   --           (adf_mount_wrapper packs its own byte order - byte address bit 0
   --           selects the HyperRAM word's LOW byte lane for EVEN addresses)
   --   0x0104  C_DEV_AMIGA_FDD   Hardware Floppy diagnostics (read-only bank)
   --   0x0105  C_DEV_AMIGA_ADF1  df1 ADF mount buffer
   --   0x0106  C_DEV_AMIGA_ADF2  df2 ADF mount buffer
   --   0x0107  C_DEV_AMIGA_IDE     IDE board: firmware ATA interface (ide_board.vhd)
   --   0x0108  C_DEV_AMIGA_IDEROM  IDE board: boot ROM loader into HyperRAM
   --   0x0109  C_DEV_AMIGA_RODATA  read-only data of the firmware (m2m-rodata.asm)
   --   0x010A  C_DEV_AMIGA_IDE1    IDE board: CSR of the slave HDF line (i_ide1_csr)
   --   0x010E  C_DEV_AMIGA_IDEQ    the quick HDF line: CSR only (i_ideq_csr, Megamiga 0.7)
   --   0x010B  C_DEV_AMIGA_SHARE   the shared folder memory $DD4000-$DD5FFF (share_buf.vhd)
   --   0x010C  C_DEV_AMIGA_AR3     the Action Replay III ROM loader, freeze control, CSR
   --   0x010D  C_DEV_AMIGA_KEYS    the last key-down event (0.7, the profile name editor)
   -- Chip and Slow RAM have no QNICE access for timing reasons (see the
   -- signal declarations above); their device IDs stay reserved in globals.vhd.
   ---------------------------------------------------------------------------------------------

   ---------------------------------------------------------------------------------------------
   -- Kickstart selector (Profile Settings, manual CRT/ROM 5 into C_DEV_AMIGA_KICK). The Shell
   -- drives the M2M CSR protocol in window 0xFFFF of the kick device; the firmware has
   -- already checked the size in PREP_LOAD_IMAGE, so the "parser" answers READY at once.
   -- While the Shell reports LOADING, amiga_cold_boot holds the Amiga in reset; it releases
   -- it with a cold boot once the load is done and the last word is in the SDRAM.
   -- The automatic boot-time load of /amiga/kick.rom does not use the CSR.
   ---------------------------------------------------------------------------------------------

   qnice_kick_dev_ce <= qnice_dev_ce_i when qnice_dev_id_i = C_DEV_AMIGA_KICK else '0';

   i_kick_csr : entity work.qnice_csr
      generic map (
         G_ERROR_STRINGS => (others => "OK                 \n")
      )
      port map (
         qnice_clk_i          => qnice_clk_i,
         qnice_rst_i          => qnice_rst_i,
         qnice_addr_i         => qnice_dev_addr_i,
         qnice_data_i         => qnice_dev_data_i,
         qnice_ce_i           => qnice_kick_dev_ce,
         qnice_we_i           => qnice_dev_we_i,
         qnice_data_o         => qnice_kick_csr_data,
         qnice_wait_o         => qnice_kick_csr_wait,
         qnice_csr_o          => qnice_kick_csr,
         qnice_req_status_o   => qnice_kick_req,
         qnice_req_length_o   => qnice_kick_len,
         qnice_resp_status_i  => qnice_kick_resp,
         qnice_resp_error_i   => x"0",
         qnice_resp_address_i => (others => '0')
      ); -- i_kick_csr

   qnice_kick_resp <= C_CSR_RESP_READY when qnice_kick_req = C_CSR_REQ_OK else C_CSR_RESP_IDLE;
   qnice_kick_ldng <= '1' when qnice_kick_req = C_CSR_REQ_LDNG else '0';
   -- Megamiga 0.7: KICK_PREP writes the file size into the CSR before it loads; a 1 MB ROM
   -- (AROS) puts its first half at $E00000 (amiga_sdram.vhd)
   qnice_kick_1mb  <= '1' when unsigned(qnice_kick_len) = 16#100000# else '0';

   i_cdc_kick_ldng : entity work.cdc_stable
      generic map (
         G_DATA_SIZE    => 1,
         G_REGISTER_SRC => true
      )
      port map (
         src_clk_i     => qnice_clk_i,
         src_data_i(0) => qnice_kick_ldng,
         dst_clk_i     => amiga_clk,
         dst_data_o(0) => main_kick_ldng
      ); -- i_cdc_kick_ldng

   -- Megamiga: an AR3 ROM load from the menu holds the Amiga in reset like a Kickstart load
   --main_kick_hold <= main_kick_ldng or main_kick_busy;
   main_kick_hold <= main_kick_ldng or main_kick_busy or main_ar3_ldng;

   ---------------------------------------------------------------------------------------------
   -- Megamiga: the Action Replay III ROM (C_DEV_AMIGA_AR3). Bring your own: the optional
   -- boot-time /amiga/ar3.rom or the " AR3 ROM:%s" line of Profile Settings (manual CRT/ROM 6,
   -- the firmware accepts exactly 256 KB). Window 0..63: the ROM bytes, streamed into the AR3
   -- bank of the SDRAM through the Kickstart loader FIFO of amiga_sdram.vhd. Window 0xFFFF:
   -- the M2M CSR of the menu line (like the Kickstart selector: READY at once, the Amiga is
   -- held in reset while LOADING). Window 0xFFFE: a write presses the freeze button (the
   -- menu's "Freeze cartridge"; for both cartridges).
   -- The ROM counts as loaded (qnice_ar3_ok) only after a byte stream that starts at offset 0
   -- reached offset $3FFFF without a byte beyond it: the auto-load has no size check of its
   -- own, so a file of any other size never plugs in the cartridge.
   ---------------------------------------------------------------------------------------------

   qnice_ar3_dev_ce <= qnice_dev_ce_i when qnice_dev_id_i = C_DEV_AMIGA_AR3 else '0';

   i_ar3_csr : entity work.qnice_csr
      generic map (
         G_ERROR_STRINGS => (others => "OK                 \n")
      )
      port map (
         qnice_clk_i          => qnice_clk_i,
         qnice_rst_i          => qnice_rst_i,
         qnice_addr_i         => qnice_dev_addr_i,
         qnice_data_i         => qnice_dev_data_i,
         qnice_ce_i           => qnice_ar3_dev_ce,
         qnice_we_i           => qnice_dev_we_i,
         qnice_data_o         => qnice_ar3_csr_data,
         qnice_wait_o         => qnice_ar3_csr_wait,
         qnice_csr_o          => qnice_ar3_csr,
         qnice_req_status_o   => qnice_ar3_req,
         qnice_req_length_o   => open,
         qnice_resp_status_i  => qnice_ar3_resp,
         qnice_resp_error_i   => x"0",
         qnice_resp_address_i => (others => '0')
      ); -- i_ar3_csr

   qnice_ar3_resp <= C_CSR_RESP_READY when qnice_ar3_req = C_CSR_REQ_OK else C_CSR_RESP_IDLE;
   qnice_ar3_ldng <= '1' when qnice_ar3_req = C_CSR_REQ_LDNG else '0';

   -- device writes happen on the falling edge (M2M convention)
   p_ar3_rom : process (qnice_clk_i)
      variable v_win : natural range 0 to 65535;
   begin
      if falling_edge(qnice_clk_i) then
         v_win := to_integer(unsigned(qnice_dev_addr_i(27 downto 12)));
         if qnice_ar3_dev_ce = '1' and qnice_dev_we_i = '1' then
            if v_win = 16#FFFE# then
               qnice_frz_t <= not qnice_frz_t;                         -- freeze button
            elsif v_win < 64 then
               if unsigned(qnice_dev_addr_i(17 downto 0)) = 0 then      -- a new ROM begins
                  qnice_ar3_ok  <= '0';
                  qnice_ar3_bad <= '0';
               elsif unsigned(qnice_dev_addr_i(17 downto 0)) = 16#3FFFF# and qnice_ar3_bad = '0' then
                  qnice_ar3_ok  <= '1';
               end if;
            elsif v_win /= 16#FFFF# then                               -- beyond 256 KB
               qnice_ar3_ok  <= '0';
               qnice_ar3_bad <= '1';
            end if;
         end if;
         if qnice_rst_i = '1' then
            qnice_ar3_ok  <= '0';
            qnice_ar3_bad <= '0';
         end if;
      end if;
   end process p_ar3_rom;

   i_cdc_ar3 : entity work.cdc_stable
      generic map (
         G_DATA_SIZE    => 3,
         G_REGISTER_SRC => true
      )
      port map (
         src_clk_i     => qnice_clk_i,
         src_data_i(0) => qnice_ar3_ok,
         src_data_i(1) => qnice_ar3_ldng,
         src_data_i(2) => qnice_frz_t,
         dst_clk_i     => amiga_clk,
         dst_data_o(0) => main_ar3_ok,
         dst_data_o(1) => main_ar3_ldng,
         dst_data_o(2) => main_frz_t
      ); -- i_cdc_ar3

   -- the menu's freeze: each toggle is one press of ~4.6 ms (the cartridges detect the
   -- rising edge on their 7 MHz enable)
   p_menu_freeze : process (amiga_clk)
   begin
      if rising_edge(amiga_clk) then
         main_frz_d <= main_frz_t;
         if main_frz_t /= main_frz_d then
            main_frz_cnt <= (others => '1');
         elsif main_frz_cnt /= 0 then
            main_frz_cnt <= main_frz_cnt - 1;
         end if;
         main_menu_freeze <= '1' when main_frz_cnt /= 0 else '0';
      end if;
   end process p_menu_freeze;

   ---------------------------------------------------------------------------------------------
   -- Read-only data of the firmware: the QNICE ROM ends at 0x7000 (the RAMROM window), so
   -- long texts and filter tables are assembled separately (CORE/m2m-rom/m2m-rodata.asm)
   -- into m2m-rodata.rom, which preloads this 4K-word block RAM. QNICE reads it like any
   -- device in window 0: the address is stable at the falling edge, where the RAM reads,
   -- and the word is taken at the next rising edge (the old Kickstart BRAM pattern).
   ---------------------------------------------------------------------------------------------

   i_rodata : entity work.dualport_2clk_ram
      generic map (
         ADDR_WIDTH   => 12,
         DATA_WIDTH   => 16,
         ROM_PRELOAD  => true,
         ROM_FILE     => QNICE_RODATA_M2M,
         -- Megamiga: block RAM, not the LUT ROM Vivado picks by itself: patch_firmware.sh
         -- can then put new read-only data into a built bitstream without synthesis
         RAM_STYLE_SELECT => "block",
         FALLING_A    => true
      )
      port map (
         clock_a      => qnice_clk_i,
         address_a    => qnice_dev_addr_i(11 downto 0),
         q_a          => qnice_rodata_q
      ); -- i_rodata

   -- The CSR of the slave HDF line (C_DEV_AMIGA_IDE1). Like the one inside ide_board.vhd for
   -- the master line, it answers READY as soon as the Shell reports the file: the firmware
   -- serves the sectors itself (PREP_LOAD_IMAGE leaves nothing to stream). Its STATUS is the
   -- "loaded" state of the menu line - the firmware sets it to IDLE when it drops the slave.
   i_ide1_csr : entity work.qnice_csr
      generic map (
         G_ERROR_STRINGS => (others => "OK                 \n")
      )
      port map (
         qnice_clk_i          => qnice_clk_i,
         qnice_rst_i          => qnice_rst_i,
         qnice_addr_i         => qnice_dev_addr_i,
         qnice_data_i         => qnice_dev_data_i,
         qnice_ce_i           => qnice_ide1_ce,
         qnice_we_i           => qnice_dev_we_i,
         qnice_data_o         => qnice_ide1_data,
         qnice_wait_o         => qnice_ide1_wait,
         qnice_csr_o          => open,
         qnice_req_status_o   => qnice_ide1_req_status,
         qnice_req_length_o   => open,
         qnice_resp_status_i  => qnice_ide1_resp_status,
         qnice_resp_error_i   => x"0",
         qnice_resp_address_i => (others => '0')
      ); -- i_ide1_csr

   qnice_ide1_resp_status <= C_CSR_RESP_READY when qnice_ide1_req_status = C_CSR_REQ_OK else C_CSR_RESP_IDLE;

   -- Megamiga 0.7: the CSR of the quick HDF line (C_DEV_AMIGA_IDEQ), the same as i_ide1_csr:
   -- the firmware mounts the file as the master itself; STATUS = the "loaded" state of the line
   i_ideq_csr : entity work.qnice_csr
      generic map (
         G_ERROR_STRINGS => (others => "OK                 \n")
      )
      port map (
         qnice_clk_i          => qnice_clk_i,
         qnice_rst_i          => qnice_rst_i,
         qnice_addr_i         => qnice_dev_addr_i,
         qnice_data_i         => qnice_dev_data_i,
         qnice_ce_i           => qnice_ideq_ce,
         qnice_we_i           => qnice_dev_we_i,
         qnice_data_o         => qnice_ideq_data,
         qnice_wait_o         => qnice_ideq_wait,
         qnice_csr_o          => open,
         qnice_req_status_o   => qnice_ideq_req_status,
         qnice_req_length_o   => open,
         qnice_resp_status_i  => qnice_ideq_resp_status,
         qnice_resp_error_i   => x"0",
         qnice_resp_address_i => (others => '0')
      ); -- i_ideq_csr

   qnice_ideq_resp_status <= C_CSR_RESP_READY when qnice_ideq_req_status = C_CSR_REQ_OK else C_CSR_RESP_IDLE;


   core_specific_devices : process(all)
   begin
      -- make sure that this is x"EEEE" by default and avoid a register here by having this default value
      qnice_dev_data_o <= x"EEEE";
      qnice_dev_wait_o <= '0';

      qnice_kick_ce    <= '0';
      qnice_ar3_ce     <= '0';
      qnice_adf_ce     <= "000";
      qnice_adfsd_ce   <= '0';
      qnice_adfsd_unit <= "00";
      qnice_adfsd_map  <= '0';
      qnice_ide_ce     <= '0';
      qnice_ide1_ce    <= '0';
      qnice_ideq_ce    <= '0';
      qnice_iderom_ce  <= '0';
      qnice_shr_ce     <= '0';

      case qnice_dev_id_i is

         -- Kickstart: write-only loader into the SDRAM kick bank (amiga_sdram.vhd), plus
         -- the M2M CSR in window 0xFFFF for the Kickstart selector of the Memory menu
         when C_DEV_AMIGA_KICK =>
            if qnice_kick_csr = '1' then
               qnice_dev_data_o <= qnice_kick_csr_data;
               qnice_dev_wait_o <= qnice_kick_csr_wait;
            else
               qnice_kick_ce    <= qnice_dev_ce_i;
               qnice_dev_data_o <= x"0000";
               qnice_dev_wait_o <= qnice_kick_wait;
            end if;

         -- Megamiga: the Action Replay III ROM (write-only bytes in window 0..63, the same
         -- FIFO as the Kickstart), the freeze control in window 0xFFFE, the CSR in 0xFFFF
         when C_DEV_AMIGA_AR3 =>
            if qnice_ar3_csr = '1' then
               qnice_dev_data_o <= qnice_ar3_csr_data;
               qnice_dev_wait_o <= qnice_ar3_csr_wait;
            elsif unsigned(qnice_dev_addr_i(27 downto 18)) = 0 then
               qnice_ar3_ce     <= qnice_dev_ce_i;
               qnice_dev_data_o <= x"0000";
               qnice_dev_wait_o <= qnice_kick_wait;
            else
               qnice_dev_data_o <= x"0000";
            end if;

         -- Megamiga: windows 0xFFFC (extent map) and 0xFFFD (registers) of this drive go to
         -- the ADF track buffer (adf_sd), everything else to the mount wrapper (CSR, WBC)
         when C_DEV_AMIGA_ADF0 =>
            if qnice_dev_addr_i(27 downto 13) = "111111111111110" then
               qnice_adfsd_ce   <= qnice_dev_ce_i;
               qnice_adfsd_unit <= "00";
               qnice_adfsd_map  <= not qnice_dev_addr_i(12);
               qnice_dev_data_o <= qnice_adfsd_data;
            else
               qnice_adf_ce(0)  <= qnice_dev_ce_i;
               qnice_dev_data_o <= qnice_adf_data(0);
               qnice_dev_wait_o <= qnice_adf_wait(0);
            end if;

         -- Megamiga: windows 0xFFFC (extent map) and 0xFFFD (registers) of this drive go to
         -- the ADF track buffer (adf_sd), everything else to the mount wrapper (CSR, WBC)
         when C_DEV_AMIGA_ADF1 =>
            if qnice_dev_addr_i(27 downto 13) = "111111111111110" then
               qnice_adfsd_ce   <= qnice_dev_ce_i;
               qnice_adfsd_unit <= "01";
               qnice_adfsd_map  <= not qnice_dev_addr_i(12);
               qnice_dev_data_o <= qnice_adfsd_data;
            else
               qnice_adf_ce(1)  <= qnice_dev_ce_i;
               qnice_dev_data_o <= qnice_adf_data(1);
               qnice_dev_wait_o <= qnice_adf_wait(1);
            end if;

         -- Megamiga: windows 0xFFFC (extent map) and 0xFFFD (registers) of this drive go to
         -- the ADF track buffer (adf_sd), everything else to the mount wrapper (CSR, WBC)
         when C_DEV_AMIGA_ADF2 =>
            if qnice_dev_addr_i(27 downto 13) = "111111111111110" then
               qnice_adfsd_ce   <= qnice_dev_ce_i;
               qnice_adfsd_unit <= "10";
               qnice_adfsd_map  <= not qnice_dev_addr_i(12);
               qnice_dev_data_o <= qnice_adfsd_data;
            else
               qnice_adf_ce(2)  <= qnice_dev_ce_i;
               qnice_dev_data_o <= qnice_adf_data(2);
               qnice_dev_wait_o <= qnice_adf_wait(2);
            end if;

         -- IDE board: registered readout (falling edge), zero wait states
         when C_DEV_AMIGA_IDE =>
            qnice_ide_ce     <= qnice_dev_ce_i;
            qnice_dev_data_o <= qnice_ide_data;
            qnice_dev_wait_o <= qnice_ide_wait;

         -- the slave HDF line: only its CSR (window 0xFFFF)
         when C_DEV_AMIGA_IDE1 =>
            qnice_ide1_ce    <= qnice_dev_ce_i;
            qnice_dev_data_o <= qnice_ide1_data;
            qnice_dev_wait_o <= qnice_ide1_wait;

         -- Megamiga 0.7: the quick HDF line: only its CSR (window 0xFFFF)
         when C_DEV_AMIGA_IDEQ =>
            qnice_ideq_ce    <= qnice_dev_ce_i;
            qnice_dev_data_o <= qnice_ideq_data;
            qnice_dev_wait_o <= qnice_ideq_wait;

         when C_DEV_AMIGA_IDEROM =>
            qnice_iderom_ce  <= qnice_dev_ce_i;
            qnice_dev_data_o <= qnice_iderom_data;
            qnice_dev_wait_o <= qnice_iderom_wait;

         -- the shared folder memory: registered readout (falling edge), zero wait states
         when C_DEV_AMIGA_SHARE =>
            qnice_shr_ce     <= qnice_dev_ce_i;
            qnice_dev_data_o <= qnice_shr_data;

         -- read-only data of the firmware (window 0; the block RAM reads on the falling edge)
         when C_DEV_AMIGA_RODATA =>
            qnice_dev_data_o <= qnice_rodata_q;

         -- Hardware Floppy diagnostics: registered readout (the diag bank
         -- latches the addressed word on the falling edge and this arm sees
         -- a plain flip-flop - zero wait states, kick-ROM-identical bus
         -- timing; the writable registers 0x1F and 0x35 live in the
         -- process below)
         when C_DEV_AMIGA_FDD =>
            qnice_dev_data_o <= qnice_fdd_data;

         -- Megamiga 0.7: the last key-down event (key_events), any address
         when C_DEV_AMIGA_KEYS =>
            qnice_dev_data_o <= qnice_key_event;

         when others => null;
      end case;
   end process core_specific_devices;

   -- Hardware Floppy diag write registers + dump nonce (all on the falling
   -- edge, the M2M device-write convention; the front-end's rising-edge
   -- processes sample these half a 50 MHz cycle later - the same relation
   -- every QNICE MMIO register in this design already relies on):
   --   0x1F bit 0 = side-invert, XORed onto the f_side1 pin (hwf_pins_proc)
   --        for the empirical side-polarity verdict - flip it live from the
   --        QNICE debug console, no rebuild. Round 3 proved the straight
   --        wire correct on this mechanism: keep it 0.
   --   0x35 = margin-engine control {7: realign-ALWAYS word framing
   --        instead of the WORDSYNC-conditional framing hold (reset
   --        default 0 = hold in force - the sync-seam A/B switch), 6:
   --        LEGACY quantiser bit source instead of the DPLL data
   --        separator (reset default 0 = DPLL -
   --        the A/B switch), 5: all-gaps, 4: window mode, 3..0: armed
   --        sector}; writing bit 15 additionally pulses the
   --        experiment-clear strobe (strobe is not stored).
   --   The nonce counts QNICE READS of diag register 0x00 (one per dump;
   --        the firmware's live-status poll reads only 0x02/0x1B, so tester
   --        dumps are the only thing that advances it). Edge-filtered so a
   --        multi-cycle bus access counts once.
   fdd_diag_wr_proc : process (qnice_clk_i)
      variable v_rd0 : std_logic;
   begin
      if falling_edge(qnice_clk_i) then
         if qnice_rst_i = '1' then
            qnice_fdd_sideinv  <= '0';
            qnice_fdd_ctrl     <= (others => '0');
            qnice_fdd_precmode <= "00";
            qnice_fdd_clear   <= '0';
            qnice_fdd_nonce   <= (others => '0');
            qnice_fdd_rd0_q   <= '0';
         else
            qnice_fdd_clear <= '0';
            if qnice_dev_ce_i = '1' and qnice_dev_we_i = '1' and
               qnice_dev_id_i = C_DEV_AMIGA_FDD then
               if qnice_dev_addr_i(6 downto 0) = "0011111" then      -- 0x1F
                  qnice_fdd_sideinv <= qnice_dev_data_i(0);
               elsif qnice_dev_addr_i(6 downto 0) = "1111100" then   -- 0x7C
                  -- WIP-V2-A9 WRITE control: {1:0} precomp mode
                  -- (00/11 = AUTO per the KS1.3 track >= 81 policy,
                  -- 01 = ON, 10 = OFF). Reset default 00 = AUTO.
                  qnice_fdd_precmode <= qnice_dev_data_i(1 downto 0);
               elsif qnice_dev_addr_i(6 downto 0) = "0110101" then   -- 0x35
                  -- 9 control bits: [7:0] margin/separator/framing control
                  -- (see physical_fdd_diag.vhd 0x35), bit 8 = DSKBYTR obs
                  -- surface A/B (1 = disable = revert to the A7 stub)
                  qnice_fdd_ctrl  <= qnice_dev_data_i(8 downto 0);
                  qnice_fdd_clear <= qnice_dev_data_i(15);
               end if;
            end if;

            v_rd0 := '0';
            if qnice_dev_ce_i = '1' and qnice_dev_we_i = '0' and
               qnice_dev_id_i = C_DEV_AMIGA_FDD and
               qnice_dev_addr_i(6 downto 0) = "0000000" then
               v_rd0 := '1';
            end if;
            if v_rd0 = '1' and qnice_fdd_rd0_q = '0' then
               qnice_fdd_nonce <= qnice_fdd_nonce + 1;
            end if;
            qnice_fdd_rd0_q <= v_rd0;
         end if;
      end if;
   end process fdd_diag_wr_proc;

   -- store-signature pair into the QNICE domain: both sides are quasi-static
   -- (they change once per read attempt, >= 200 ms apart), so cdc_stable's
   -- stability guarantee holds and the diag reads consistent values while
   -- the drive is idle
   i_cdc_hwf_sig : entity work.cdc_stable
      generic map (
         G_DATA_SIZE    => 242,
         G_REGISTER_SRC => true
      )
      port map (
         src_clk_i                  => amiga_clk,
         src_data_i(15 downto 0)    => main_hwf_eng_sig,
         src_data_i(23 downto 16)   => main_hwf_eng_ses,
         src_data_i(24)             => main_hwf_eng_done,
         src_data_i(40 downto 25)   => main_hwf_pau_sig,
         src_data_i(48 downto 41)   => main_hwf_pau_att,
         src_data_i(64 downto 49)   => main_hwf_eng_c64,
         src_data_i(80 downto 65)   => main_hwf_eng_c256,
         src_data_i(96 downto 81)   => main_hwf_pau_c64,
         src_data_i(112 downto 97)  => main_hwf_pau_c256,
         src_data_i(240 downto 113) => main_hwf_pau_tap,
         src_data_i(241)            => main_hwf_pau_ws,
         dst_clk_i                  => qnice_clk_i,
         dst_data_o(15 downto 0)    => qnice_fdd_eng_sig,
         dst_data_o(23 downto 16)   => qnice_fdd_eng_ses,
         dst_data_o(24)             => qnice_fdd_eng_done,
         dst_data_o(40 downto 25)   => qnice_fdd_pau_sig,
         dst_data_o(48 downto 41)   => qnice_fdd_pau_att,
         dst_data_o(64 downto 49)   => qnice_fdd_eng_c64,
         dst_data_o(80 downto 65)   => qnice_fdd_eng_c256,
         dst_data_o(96 downto 81)   => qnice_fdd_pau_c64,
         dst_data_o(112 downto 97)  => qnice_fdd_pau_c256,
         dst_data_o(240 downto 113) => qnice_fdd_pau_tap,
         dst_data_o(241)            => qnice_fdd_pau_ws
      ); -- i_cdc_hwf_sig

   -- served-word diagnostic counter: the engine's Gray count crosses by
   -- plain 2-FF (single-step Gray; the qnice<->main max_delay pair in
   -- CORE/CORE.xdc bounds the path), then is decoded to binary and
   -- registered for the diag read mux
   fdd_served_proc : process (qnice_clk_i)
      function f_gray2bin(g : std_logic_vector) return unsigned is
         variable b : std_logic_vector(g'range);
      begin
         b(g'high) := g(g'high);
         for i in g'high - 1 downto g'low loop
            b(i) := b(i + 1) xor g(i);
         end loop;
         return unsigned(b);
      end function f_gray2bin;
   begin
      if rising_edge(qnice_clk_i) then
         qnice_fdd_served_m <= main_hwf_served_gray;
         qnice_fdd_served_s <= qnice_fdd_served_m;
         qnice_fdd_served   <= f_gray2bin(qnice_fdd_served_s);
      end if;
   end process fdd_served_proc;

   -- Megamiga: Chip RAM, Slow RAM and the Kickstart live in the SDRAM (amiga_sdram.vhd).

   ---------------------------------------------------------------------------------------------
   -- Hardware Floppy: connector driving, 50 MHz read front-end, CDC and diagnostics
   --
   -- The MEGA65's real internal 3.5" drive as an Amiga unit (read milestone).
   -- Control pins are driven straight from Minimig's CIA-B taps (registered
   -- in the core clock domain; the connector is asynchronous). The flux
   -- front-end runs on qnice_clk = exactly 50 MHz, where all magnetic
   -- constants are hardware-proven (C64MEGA65 physical-1581 bring-up); its
   -- conditioned status levels cross into the core domain via cdc_stable and
   -- the reconstructed MFM words via the front-end's dual-clock FIFO.
   ---------------------------------------------------------------------------------------------

   -- Connector outputs, registered in the core clock domain. Polarity facts
   -- (hardware-proven on this mechanism): select/motor/step active low;
   -- f_stepdir '1' = toward track 0 = Minimig's direc; f_density '1' is the
   -- DD-safe level. f_side1 <= side is the straight wire (Minimig side=0
   -- selects the upper head = PC "side 1") - CONFIRMED on real hardware
   -- 2026-07-26 by the diag sector-header capture: a cylinder-0/head-0 read
   -- returned an info long claiming track 0, so the mapping is correct as
   -- wired. The diag register 0x1F (main_hwf_sideinv) remains as a live
   -- inversion facility for future mechanisms; it must stay 0 on this one.
   -- STEP is additionally gated on "our unit selected" (drives gate on
   -- SELECT internally anyway; this keeps the pin quiet when the virtual
   -- unit steps). main_hwf_ctrl = {motor_n,sel3..0_n,side,direc,step_n}.
   --
   -- Megamiga 0.7: Virtual Drive Sound (Drive Settings, C_MENU_DRV_SOUND, default on).
   -- While no unit is the Hardware Floppy, the real drive plays the sounds of the disk
   -- image drives: its motor runs while the motor of the lowest disk image unit whose
   -- motor is on runs (df0 before df1 before df2), and it takes that unit's step pulses.
   -- With no motor on, the steps of the lowest selected disk image unit still reach it
   -- (the "click" of an empty Amiga drive; not with Noclick). The real head is followed in main_snd_cyl:
   -- a step that would take it past cylinder 79 or below track 0 (the drive's TRK0
   -- output) is not passed on, so the units' different positions cannot drive it
   -- against a stop. Write gate, side and density stay inactive: nothing on a disk in
   -- the real drive is touched.
   -- A real disk in the drive silences it (it would wear the disk): while the drive is
   -- selected, its /DSKCHG is valid after C_SND_SETTLE clocks, and high means a disk is in
   -- (the drive clears the latch on a step with a disk inserted - the first click or seek
   -- after an insertion finds it; until then the motor may run). Then no motor and no
   -- steps, only a probe: every 2^C_SND_TMR_BITS clocks (0.59 s) the drive is selected
   -- for 2^C_SND_PRB_BITS clocks (289 us), and a low /DSKCHG (the disk was taken out)
   -- brings the sound back.
   hwf_pins_proc : process (amiga_clk)
      variable v_sel_n : std_logic;
      variable v_unit  : natural range 0 to 2;
      variable v_on    : std_logic;
      variable v_sel   : std_logic;
      variable v_stp   : std_logic;
      variable v_pin   : std_logic;
      variable v_prb   : std_logic;
   begin
      if rising_edge(amiga_clk) then
         if main_hwf_en = '1' then
            -- main_hwf_ctrl bits 6..3 are _sel3.._sel0, so the select line of
            -- unit u sits at bit 3 + u. Getting this wrong leaves the real
            -- drive completely unselected.
            v_sel_n := main_hwf_ctrl(3 + to_integer(unsigned(main_hwf_unit)));
            f_motora_o  <= not main_hwf_motor_on(to_integer(unsigned(main_hwf_unit)));
            main_fdd_dir <= main_hwf_ctrl(1);
            if v_sel_n = '0' then
               main_fdd_step_n <= main_hwf_ctrl(0);
            else
               main_fdd_step_n <= '1';
            end if;
            main_hwf_selected <= not v_sel_n;

            f_stepdir_o <= main_hwf_ctrl(1);                 -- direc: '1' = toward track 0
            if v_sel_n = '0' then
               f_step_o <= main_hwf_ctrl(0);
            else
               f_step_o <= '1';
            end if;

            -- WIP-V2-A9 round 2: THE POST-DSKBLK PIN HOLD, SELECT AND SIDE
            -- ONLY. Paula reports the write complete when the ENGINE takes
            -- the last word out of its FIFO, so at that instant our CDC FIFO
            -- and the writer's shifter still owe ~3 word times of flux; a
            -- real Paula owes ONE, its own output shifter. X-Copy sizes its
            -- margin for a real Paula - a single trailing $AAAA word - and
            -- toggles SIDE about 30 us after DSKBLK. Letting that reach the
            -- pin lays the tail on the WRONG SURFACE; refusing to write it
            -- destroyed sector 10's last word on every upper-side track
            -- (measured: 85 bytes of 901,120, all sector 10, all head 1).
            --
            -- The two pins are held for DIFFERENT reasons and neither is
            -- redundant. SIDE: a mechanism switches heads the moment /SIDE1
            -- moves, so without this the tail lands on the other surface.
            -- SELECT: a mechanism gates its write circuitry on /SELn, so a
            -- deselected drive IGNORES WGATE and the tail is lost anyway -
            -- silently, with no abort and no tail-cut tick.
            --
            -- STEP AND DIR ARE DELIBERATELY *NOT* HELD. STEP is a PULSE, and
            -- nothing here latches or replays one, so a pulse that began and
            -- ended inside a hold would be DESTROYED rather than delayed -
            -- the host would advance its cylinder counter while the head
            -- stayed put, and every later access would silently go to the
            -- wrong cylinder. Holding it would also buy nothing: the
            -- writer's STEP abort term is left live and unqualified and
            -- closes WGATE in the same cycle, in tens of nanoseconds, while
            -- a head needs milliseconds to move.
            --
            -- SCOPE: the DRAIN only - the writer is still busy but the host
            -- has already been told the write finished. NOT the whole
            -- episode: during the DMA the host is blocked waiting for
            -- DSKBLK, and gating on busy alone would freeze the pins for the
            -- ~207 ms of a full track, for the remainder of a tab-blocked or
            -- aborted episode, and - because a held reset leaves the episode
            -- latched (adf_track_engine 'does NOT clear the episode itself')
            -- - across a reset, right where trackdisk recalibrates with a
            -- burst of steps. Keying on the drain makes all three impossible:
            -- a stuck episode keeps wr_session HIGH, so the hold never
            -- engages at all.
            --
            -- The window is the pipe depth, <= ~104 us, far inside X-Copy's
            -- own 253 us post-side settle and trackdisk's 2000 us
            -- post-DSKBLK wait. It is a strict SUPERSET of the writer's own
            -- v_hold: wr_session is native to this domain and falls first,
            -- while wr_busy returns through a cdc_stable and falls last.
            -- Note wr_session falls when the ENGINE OBSERVES the DMA end
            -- (dmaen clear and Paula's FIFO empty), which is one poll frame
            -- after DSKBLK itself, so the honest guard band against X-Copy's
            -- ~30 us side toggle is ~25 us, not the full 30.
            --
            -- HOLD ONLY AN *ASSERTED* SELECT. Freezing a DESELECTED value
            -- protects nothing - there is no flux in flight to protect, and
            -- every route that reaches the guard deselected has the gate
            -- already shut (a tab-blocked DISCARD, an episode aborted
            -- mid-stream, or a deselect inside the DSKBLK-to-observation
            -- gap). It can only do harm: a mechanism qualifies STEP by
            -- /SELn, so a drive pinned deselected IGNORES a step pulse that
            -- reaches its pin, and the head silently stays behind the host's
            -- cylinder counter - the same failure class that took STEP out
            -- of this freeze in the first place.
            --
            -- Only the PINS are held. main_hwf_selected, main_fdd_step_n and
            -- main_fdd_dir keep following the live Amiga values, because the
            -- engine's episode-bind qualifier (spec 9a) and the diagnostics
            -- must keep describing what the host is doing.
            --
            -- Holding SELECT asserted past a host deselect is safe on this
            -- board because there is exactly ONE physical drive on the
            -- cable: f_selectb/f_motorb stay tied inactive (M2M exception 7),
            -- so no second mechanism can contend for the shared open-
            -- collector status lines.
            if not (main_hwf_wr_busy = '1' and main_hwf_wr_session = '0'
                    and main_hwf_selpin_n = '0') then
               f_selecta_o       <= v_sel_n;
               main_hwf_selpin_n <= v_sel_n;
               f_side1_o         <= main_hwf_ctrl(2) xor main_hwf_sideinv;
            end if;
         else
            f_selecta_o       <= '1';
            main_hwf_selpin_n <= '1';
            f_motora_o        <= '1';
            f_side1_o         <= '1';
            f_stepdir_o       <= '1';
            f_step_o          <= '1';
            main_fdd_step_n   <= '1';
            main_fdd_dir      <= '1';
            main_hwf_selected <= '0';

            -- Megamiga 0.7: Virtual Drive Sound (see above)
            v_unit := 0;
            v_on   := '0';
            v_sel  := '0';
            for u in 2 downto 0 loop                         -- the lowest unit wins
               if main_adf_en(u) = '1' and main_hwf_motor_on(u) = '1' then
                  v_unit := u;
                  v_on   := '1';
               end if;
            end loop;
            if v_on = '0' then
               for u in 2 downto 0 loop
                  if main_adf_en(u) = '1' and main_hwf_ctrl(3 + u) = '0' then
                     v_unit := u;
                     v_sel  := '1';
                  end if;
               end loop;
            end if;
            v_stp := '1';
            if a_osm(C_MENU_DRV_NOCLICK) = '1' then
               v_sel := '0';                                 -- Noclick: motor sounds only
            end if;
            v_prb := '0';
            if main_snd_disk = '1' then                      -- a real disk: no motor, no steps
               v_on  := '0';
               v_sel := '0';
               if main_snd_tmr(C_SND_TMR_BITS - 1 downto C_SND_PRB_BITS) = 0 then
                  v_prb := '1';                              -- ... only the probe
               end if;
            end if;
            if a_osm(C_MENU_DRV_SNDOFF) = '1' then
               v_on  := '0';
               v_sel := '0';
               v_prb := '0';
            elsif main_hwf_ctrl(3 + v_unit) = '0' and (v_on = '1' or v_sel = '1') then
               v_stp := main_hwf_ctrl(0);
            end if;

            if v_on = '1' or v_sel = '1' or v_prb = '1' then
               f_selecta_o <= '0';
               if main_snd_settle /= C_SND_SETTLE then
                  main_snd_settle <= main_snd_settle + 1;
               else                                          -- /DSKCHG is valid: high = a disk
                  main_snd_disk <= main_hwf_change_n;
               end if;
            else
               main_snd_settle <= 0;
            end if;
            main_snd_tmr <= main_snd_tmr + 1;
            f_motora_o  <= not v_on;
            f_stepdir_o <= main_hwf_ctrl(1);                 -- direc: '1' = toward track 0
            v_pin := '1';
            if main_snd_step_q = '1' and v_stp = '0' then    -- a step starts
               if main_hwf_ctrl(1) = '1' then
                  if main_hwf_track0_n = '1' then
                     v_pin := '0';
                     if main_snd_cyl /= 0 then
                        main_snd_cyl <= main_snd_cyl - 1;
                     end if;
                  end if;
               elsif main_snd_cyl /= 79 then
                  v_pin        := '0';
                  main_snd_cyl <= main_snd_cyl + 1;
               end if;
            elsif v_stp = '0' then
               v_pin := main_snd_pin;                        -- the pulse (or its refusal) lasts
            end if;
            f_step_o        <= v_pin;
            main_snd_pin    <= v_pin;
            main_snd_step_q <= v_stp;
            if main_hwf_track0_n = '0' and (v_on = '1' or v_sel = '1') then
               main_snd_cyl <= 0;                            -- the drive reports track 0
            end if;
         end if;
         f_density_o <= '1';                                 -- DD-safe level, always
      end if;
   end process hwf_pins_proc;

   main_hwf_motor <= main_hwf_motor_on(to_integer(unsigned(main_hwf_unit)));

   -- The read front-end: pins -> conditioner -> gaps -> adaptive quantiser ->
   -- raw-bit rebuild/DSKSYNC aligner -> word FIFO. Control context and the
   -- live DSKSYNC enter as async signals (synchronized/settle-filtered
   -- inside); the FIFO read side runs on main_clk with the QNICE reset
   -- synced below (shared-reset discipline).
   i_physical_fdd_top : entity work.physical_fdd_top
      port map (
         clk_i               => qnice_clk_i,
         rst_i               => qnice_rst_i,
         f_index_i           => f_index_i,
         f_track0_i          => f_track0_i,
         f_writeprotect_i    => f_writeprotect_i,
         f_diskchanged_i     => f_diskchanged_i,
         f_rdata_i           => f_rdata_i,
         f_wdata_o           => f_wdata_o,
         f_wgate_o           => f_wgate_o,
         enable_i            => main_hwf_en,
         selected_i          => main_hwf_selected,
         motor_i             => main_hwf_motor,
         side_i              => main_hwf_ctrl(2),
         dsksync_i           => main_hwf_dsksync,
         step_n_i            => main_fdd_step_n,
         stepdir_i           => main_fdd_dir,
         serving_i           => main_hwf_serving,
         serving_data_i      => main_hwf_serving_data,
         wordsync_i          => main_hwf_pau_ws,
         ctrl_i              => qnice_fdd_ctrl(5 downto 0),
         clear_i             => qnice_fdd_clear,
         dpll_dis_i          => qnice_fdd_ctrl(6),
         framehold_dis_i     => qnice_fdd_ctrl(7),
         track0_n_o          => qnice_fdd_track0_n,
         wprot_n_o           => qnice_fdd_wprot_n,
         change_n_o          => qnice_fdd_change_n,
         ready_n_o           => qnice_fdd_ready_n,
         index_o             => qnice_fdd_index,
         present_o           => qnice_fdd_present,
         -- WIP-V2-A9: the write path. The tap and the level are plain
         -- core-domain wires (ready is computed engine-side, so nothing
         -- crosses); the episode levels cross inside the writer.
         wr_push_i           => main_hwf_wr_valid,
         wr_data_i           => main_hwf_wr_data,
         wr_level_o          => main_hwf_wr_level,
         wr_session_i        => main_hwf_wr_session,
         wr_abort_i          => main_hwf_wr_abort,
         wr_precomp_i        => main_hwf_wr_precomp,
         wr_track_i          => qnice_fdd_wr_track,
         wr_precmode_i       => qnice_fdd_precmode,
         wr_busy_o           => qnice_fdd_wr_busy,
         wr_ok_o             => qnice_fdd_wr_ok,
         rd_clk_i            => amiga_clk,
         rd_rst_i            => main_qnice_rst,
         rd_en_i             => main_hwf_rd_en,
         rd_data_o           => main_hwf_rd_data,
         rd_empty_o          => main_hwf_rd_empty,
         diag_status_o       => qnice_fdd_status,
         diag_sync_o         => qnice_fdd_sync,
         diag_est_o          => qnice_fdd_est,
         diag_fifo_level_o   => qnice_fdd_level,
         diag_index_period_o => qnice_fdd_idxper,
         diag_index_width_o  => qnice_fdd_idxwid,
         diag_cnt_index_o    => qnice_fdd_cnt_index,
         diag_cnt_sync_o     => qnice_fdd_cnt_sync,
         diag_cnt_word_o     => qnice_fdd_cnt_word,
         diag_cnt_runt_o     => qnice_fdd_cnt_runt,
         diag_cnt_lol_o      => qnice_fdd_cnt_lol,
         diag_cnt_drop_o     => qnice_fdd_cnt_drop,
         diag_cap_flags_o    => qnice_fdd_cap_flags,
         diag_cap_count_o    => qnice_fdd_cap_count,
         diag_cap_words_o    => qnice_fdd_cap_words,
         diag_rev_mask_o     => qnice_fdd_rev_mask,
         diag_rev_caps_o     => qnice_fdd_rev_caps,
         diag_rev_lol_o      => qnice_fdd_rev_lol,
         diag_fmt_bad_o      => qnice_fdd_fmt_bad,
         diag_uptime_o       => qnice_fdd_uptime,
         diag_cnt_step_o     => qnice_fdd_cnt_step,
         diag_cyl_o          => qnice_fdd_cyl,
         diag_min_margin_o   => qnice_fdd_min_margin,
         diag_min_est_o      => qnice_fdd_min_est,
         diag_min_gap_o      => qnice_fdd_min_gap,
         diag_margin_stat_o  => qnice_fdd_margin_stat,
         diag_win_opens_o    => qnice_fdd_win_opens,
         diag_gap_count_o    => qnice_fdd_gap_count,
         diag_lol_gate_o     => qnice_fdd_lol_gate,
         diag_sync_gate_o    => qnice_fdd_sync_gate,
         diag_est_min_o      => qnice_fdd_est_min,
         diag_est_max_o      => qnice_fdd_est_max,
         diag_hist_o         => qnice_fdd_hist,
         diag_miss_o         => qnice_fdd_miss,
         diag_qual_revs_o    => qnice_fdd_qual_revs,
         diag_dpll_cell_o    => qnice_fdd_dpll_cell,
         diag_realign_o      => qnice_fdd_realign,
         diag_realign_ctx_o  => qnice_fdd_realign_ctx,
         diag_presync_o      => qnice_fdd_presync,
         diag_srv_sec_o      => qnice_fdd_srv_sec,
         diag_lol_srv_o      => qnice_fdd_lol_srv,
         diag_lol_idle_o     => qnice_fdd_lol_idle,
         diag_chain_win_o    => qnice_fdd_chain_win,
         diag_frame_stat_o   => qnice_fdd_frame_stat,
         dwr_epi_cnt_o       => qnice_fdd_wr_epi,
         dwr_words_last_o    => qnice_fdd_wr_wlast,
         dwr_words_tot_o     => qnice_fdd_wr_wtot,
         dwr_wgate_lo_o      => qnice_fdd_wr_glo,
         dwr_wgate_hi_o      => qnice_fdd_wr_ghi,
         dwr_underrun_o      => qnice_fdd_wr_undr,
         dwr_discard_o       => qnice_fdd_wr_disc,
         dwr_tail_o          => qnice_fdd_wr_tail,
         dwr_precomp_cnt_o   => qnice_fdd_wr_prec,
         dwr_flags79_o       => qnice_fdd_wr_fl79,
         dwr_gateopen_o      => qnice_fdd_wr_gopen,
         dwr_abortreason_o   => qnice_fdd_wr_reason,
         dwr_ctrl7c_o        => qnice_fdd_wr_ctrl,
         dwr_overflow_o      => qnice_fdd_wr_ovf
      ); -- i_physical_fdd_top

   -- DSKBYTR observation-surface A/B bit (diag 0x35 bit 8) into the core
   -- domain (quasi-static level; covered by M2M/common.xdc's cdc_stable
   -- constraint) - reverts Paula's Copylock DSKBYTR to the A7 stub when set
   i_cdc_hwf_obs_leg : entity work.cdc_stable
      generic map (
         G_DATA_SIZE    => 1,
         G_REGISTER_SRC => false
      )
      port map (
         src_clk_i     => qnice_clk_i,
         src_data_i(0) => qnice_fdd_ctrl(8),
         dst_clk_i     => amiga_clk,
         dst_data_o(0) => main_hwf_obs_legacy
      ); -- i_cdc_hwf_obs_leg

   -- WIP-V2-A9 CDC. Three quasi-static crossings, all cdc_stable (the
   -- blanket qnice<->main max_delay pair in CORE/CORE.xdc bounds them):
   --   * the writer's status levels 50 MHz -> core (the engine's busy
   --     interlock and the announce's writable bit),
   --   * the 0x7C precomp mode 50 MHz -> core (the engine decides precomp
   --     at the episode bind, so no multi-bit track value has to cross),
   --   * the episode's track core -> 50 MHz for the 0x79 readout.
   i_cdc_hwf_wr_stat : entity work.cdc_stable
      generic map (
         G_DATA_SIZE    => 4,
         G_REGISTER_SRC => true
      )
      port map (
         src_clk_i              => qnice_clk_i,
         src_data_i(0)          => qnice_fdd_wr_busy,
         src_data_i(1)          => qnice_fdd_wr_ok,
         src_data_i(3 downto 2) => qnice_fdd_precmode,
         dst_clk_i              => amiga_clk,
         dst_data_o(0)          => main_hwf_wr_busy,
         dst_data_o(1)          => main_hwf_wr_ok,
         dst_data_o(3 downto 2) => main_hwf_precmode
      ); -- i_cdc_hwf_wr_stat

   i_cdc_hwf_wr_track : entity work.cdc_stable
      generic map (
         G_DATA_SIZE    => 8,
         G_REGISTER_SRC => true
      )
      port map (
         src_clk_i  => amiga_clk,
         src_data_i => main_hwf_wr_track,
         dst_clk_i  => qnice_clk_i,
         dst_data_o => qnice_fdd_wr_track
      ); -- i_cdc_hwf_wr_track

   -- diag side-invert into the core domain (quasi-static level; covered by
   -- M2M/common.xdc's cdc_stable constraint) - XORed onto f_side1 above
   i_cdc_hwf_sideinv : entity work.cdc_stable
      generic map (
         G_DATA_SIZE    => 1,
         G_REGISTER_SRC => false
      )
      port map (
         src_clk_i     => qnice_clk_i,
         src_data_i(0) => qnice_fdd_sideinv,
         dst_clk_i     => amiga_clk,
         dst_data_o(0) => main_hwf_sideinv
      ); -- i_cdc_hwf_sideinv

   -- QNICE reset into the core domain: the FIFO read-side reset (must derive
   -- from the same event as the write side - Gray-pointer discipline)
   i_cdc_hwf_rst : entity work.cdc_stable
      generic map (
         G_DATA_SIZE    => 1,
         G_REGISTER_SRC => true
      )
      port map (
         src_clk_i     => qnice_clk_i,
         src_data_i(0) => qnice_rst_i,
         dst_clk_i     => amiga_clk,
         dst_data_o(0) => main_qnice_rst
      ); -- i_cdc_hwf_rst

   -- conditioned real drive status into the core domain (slowly varying
   -- mechanical levels; covered by M2M/common.xdc's cdc_stable constraint)
   -- Megamiga 0.7 (profiles): key-down events of the whole keyboard for the firmware's name
   -- editor (C_DEV_AMIGA_KEYS). The framework hides the keyboard from the core while the menu is
   -- open (main_kb_key_pressed_n_i), so this reads the ungated status (main_kb_key_raw_n_i, M2M
   -- osm-hotkey). The scanner visits every key once a millisecond: a key that is down now and
   -- was not the last time is a new event - the sequence number counts it, so the firmware
   -- sees every press (it reads far more often than once per key). The two Shift keys (15 left,
   -- 52 right) make no events of their own; their state goes with the event.
   key_events : process (main_clk)
   begin
      if rising_edge(main_clk) then
         if main_kb_key_raw_n_i = '0' and main_key_down(main_kb_key_num_i) = '0' and
            main_kb_key_num_i /= 15 and main_kb_key_num_i /= 52 then
            main_key_seq   <= main_key_seq + 1;
            main_key_last  <= to_unsigned(main_kb_key_num_i, 7);
            main_key_shift <= main_key_down(15) or main_key_down(52);
         end if;
         main_key_down(main_kb_key_num_i) <= not main_kb_key_raw_n_i;
      end if;
   end process key_events;

   i_cdc_key_event : entity work.cdc_stable
      generic map (
         G_DATA_SIZE    => 16,
         G_REGISTER_SRC => true
      )
      port map (
         src_clk_i                => main_clk,
         src_data_i(15 downto 12) => std_logic_vector(main_key_seq),
         src_data_i(11 downto 9)  => "000",
         src_data_i(8)            => main_key_shift,
         src_data_i(7)            => '0',
         src_data_i(6 downto 0)   => std_logic_vector(main_key_last),
         dst_clk_i                => qnice_clk_i,
         dst_data_o               => qnice_key_event
      ); -- i_cdc_key_event

   i_cdc_hwf_status : entity work.cdc_stable
      generic map (
         G_DATA_SIZE    => 6,
         G_REGISTER_SRC => true
      )
      port map (
         src_clk_i     => qnice_clk_i,
         src_data_i(0) => qnice_fdd_change_n,
         src_data_i(1) => qnice_fdd_wprot_n,
         src_data_i(2) => qnice_fdd_track0_n,
         src_data_i(3) => qnice_fdd_ready_n,
         src_data_i(4) => qnice_fdd_index,
         src_data_i(5) => qnice_fdd_present,
         dst_clk_i     => amiga_clk,
         dst_data_o(0) => main_hwf_change_n,
         dst_data_o(1) => main_hwf_wprot_n,
         dst_data_o(2) => main_hwf_track0_n,
         dst_data_o(3) => main_hwf_ready_n,
         dst_data_o(4) => main_hwf_index,
         dst_data_o(5) => main_hwf_present
      ); -- i_cdc_hwf_status

   -- drive map for the diag device, decoded in the QNICE domain (same OSM bits
   -- and the same rules as drv_decode above; the diag reads it CDC-free).
   -- Encoding {unit[1:0], enable} of the PHYSICAL drive: the lowest unit whose
   -- mode radio says "Hardware Floppy" and that the drive count still covers.
   qnice_hwf_map3_decode : process (qnice_osm_control_i)
      variable v_count : natural range 1 to 3;
      variable v_hw    : boolean;
   begin
      if qnice_osm_control_i(C_MENU_DRIVES_3) = '1' then
         v_count := 3;
      elsif qnice_osm_control_i(C_MENU_DRIVES_2) = '1' then
         v_count := 2;
      else
         v_count := 1;
      end if;

      qnice_hwf_map3 <= "000";                               -- no physical unit
      for u in 2 downto 0 loop
         if u = 0 then
            v_hw := qnice_osm_control_i(C_MENU_DF0_HW) = '1';
         elsif u = 1 then
            v_hw := qnice_osm_control_i(C_MENU_DF1_HW) = '1';
         else
            v_hw := qnice_osm_control_i(C_MENU_DF2_HW) = '1';
         end if;
         if v_hw and u < v_count then
            qnice_hwf_map3 <= std_logic_vector(to_unsigned(u, 2)) & '1';
         end if;
      end loop;
   end process qnice_hwf_map3_decode;

   i_physical_fdd_diag : entity work.physical_fdd_diag
      port map (
         qnice_clk_i         => qnice_clk_i,
         qnice_addr_i        => qnice_dev_addr_i,
         qnice_data_o        => qnice_fdd_data,
         diag_status_i       => qnice_fdd_status,
         diag_sync_i         => qnice_fdd_sync,
         diag_est_i          => qnice_fdd_est,
         diag_fifo_level_i   => qnice_fdd_level,
         diag_index_period_i => qnice_fdd_idxper,
         diag_index_width_i  => qnice_fdd_idxwid,
         diag_cnt_index_i    => qnice_fdd_cnt_index,
         diag_cnt_sync_i     => qnice_fdd_cnt_sync,
         diag_cnt_word_i     => qnice_fdd_cnt_word,
         diag_cnt_runt_i     => qnice_fdd_cnt_runt,
         diag_cnt_lol_i      => qnice_fdd_cnt_lol,
         diag_cnt_drop_i     => qnice_fdd_cnt_drop,
         diag_map_i          => qnice_hwf_map3,
         diag_cap_flags_i    => qnice_fdd_cap_flags,
         diag_cap_count_i    => qnice_fdd_cap_count,
         diag_cap_words_i    => qnice_fdd_cap_words,
         diag_served_i       => qnice_fdd_served,
         diag_rev_mask_i     => qnice_fdd_rev_mask,
         diag_rev_caps_i     => qnice_fdd_rev_caps,
         diag_rev_lol_i      => qnice_fdd_rev_lol,
         diag_fmt_bad_i      => qnice_fdd_fmt_bad,
         diag_eng_sig_i      => qnice_fdd_eng_sig,
         diag_eng_ses_i      => qnice_fdd_eng_ses,
         diag_eng_done_i     => qnice_fdd_eng_done,
         diag_pau_sig_i      => qnice_fdd_pau_sig,
         diag_pau_att_i      => qnice_fdd_pau_att,
         diag_eng_c64_i      => qnice_fdd_eng_c64,
         diag_eng_c256_i     => qnice_fdd_eng_c256,
         diag_pau_c64_i      => qnice_fdd_pau_c64,
         diag_pau_c256_i     => qnice_fdd_pau_c256,
         diag_pau_tap_i      => qnice_fdd_pau_tap,
         diag_pau_ws_i       => qnice_fdd_pau_ws,
         sideinv_i           => qnice_fdd_sideinv,
         diag_uptime_i       => qnice_fdd_uptime,
         diag_nonce_i        => qnice_fdd_nonce,
         diag_cnt_step_i     => qnice_fdd_cnt_step,
         diag_cyl_i          => qnice_fdd_cyl,
         diag_ctrl_i         => qnice_fdd_ctrl(7 downto 0),
         diag_min_margin_i   => qnice_fdd_min_margin,
         diag_min_est_i      => qnice_fdd_min_est,
         diag_min_gap_i      => qnice_fdd_min_gap,
         diag_margin_stat_i  => qnice_fdd_margin_stat,
         diag_win_opens_i    => qnice_fdd_win_opens,
         diag_gap_count_i    => qnice_fdd_gap_count,
         diag_lol_gate_i     => qnice_fdd_lol_gate,
         diag_sync_gate_i    => qnice_fdd_sync_gate,
         diag_est_min_i      => qnice_fdd_est_min,
         diag_est_max_i      => qnice_fdd_est_max,
         diag_hist_i         => qnice_fdd_hist,
         diag_miss_i         => qnice_fdd_miss,
         diag_qual_revs_i    => qnice_fdd_qual_revs,
         diag_dpll_cell_i    => qnice_fdd_dpll_cell,
         diag_realign_i      => qnice_fdd_realign,
         diag_realign_ctx_i  => qnice_fdd_realign_ctx,
         diag_presync_i      => qnice_fdd_presync,
         diag_srv_sec_i      => qnice_fdd_srv_sec,
         diag_lol_srv_i      => qnice_fdd_lol_srv,
         diag_lol_idle_i     => qnice_fdd_lol_idle,
         diag_chain_win_i    => qnice_fdd_chain_win,
         diag_frame_stat_i   => qnice_fdd_frame_stat,
         dwr_epi_cnt_i       => qnice_fdd_wr_epi,
         dwr_words_last_i    => qnice_fdd_wr_wlast,
         dwr_words_tot_i     => qnice_fdd_wr_wtot,
         dwr_wgate_lo_i      => qnice_fdd_wr_glo,
         dwr_wgate_hi_i      => qnice_fdd_wr_ghi,
         dwr_underrun_i      => qnice_fdd_wr_undr,
         dwr_discard_i       => qnice_fdd_wr_disc,
         dwr_tail_i          => qnice_fdd_wr_tail,
         dwr_precomp_cnt_i   => qnice_fdd_wr_prec,
         dwr_flags79_i       => qnice_fdd_wr_fl79,
         dwr_gateopen_i      => qnice_fdd_wr_gopen,
         dwr_abortreason_i   => qnice_fdd_wr_reason,
         dwr_ctrl7c_i        => qnice_fdd_wr_ctrl,
         dwr_overflow_i      => qnice_fdd_wr_ovf
      ); -- i_physical_fdd_diag

   ---------------------------------------------------------------------------------------------
   -- ADF floppy + IDE boot ROM: memory plumbing
   --
   -- RESET: this whole path (wrapper "hr" sides, arbiters, SDRAM floppy port) is reset by
   -- main_rst, the clock generator's reset, and NEVER by main_reset_m2m_i: the board top
   -- ORs main_qnice_reset into that one, i.e. it is high for as long as the Shell holds the
   -- core in reset - which is exactly while it streams kick.rom / lide.rom / an ADF in.
   --
   -- The Avalon masters share the floppy port of amiga_sdram.vhd (SDRAM bank 0, columns
   -- 512..1023; until Megamiga 0.3.0 they shared the framework's HyperRAM port), all on
   -- the core clock:
   --   * one mount wrapper per simulated drive (QNICE devices 0x0103 / 0x0105 /
   --     0x0106): the Shell streams an ADF into that drive's pool at load time; each
   --     wrapper contains its own QNICE->core clock avm_fifo CDC (its "hr" ports)
   --   * the track engine's read/write chain from main.vhd (post avm_cache)
   --   * the IDE board's ROM loader (a fourth wrapper) and its ROM reads
   -- Pattern and generics follow C64MEGA65 (REU + mount buffer chains).
   --
   -- Elaboration-time guards for the memory map in globals.vhd: the drive
   -- pools must start above the framework/ascal region, each pool must hold a
   -- maximum-size ADF, and the pools must be ordered and guarded.
   ---------------------------------------------------------------------------------------------

   assert C_ADF_POOL_BYTES >= C_ADF_MAX_SIZE
      report "HyperRAM: an ADF pool is smaller than the largest accepted image"
      severity failure;

   assert unsigned(C_HMAP_ADF_DF0) >= 256
      report "HyperRAM: the df0 pool overlaps the 2 MB ascal framebuffer"
      severity failure;

   assert unsigned(C_HMAP_ADF_DF0_GUARD) < unsigned(C_HMAP_ADF_DF1) and
          unsigned(C_HMAP_ADF_DF1_GUARD) < unsigned(C_HMAP_ADF_DF2) and
          unsigned(C_HMAP_ADF_DF2_GUARD) < unsigned(C_HMAP_IDE_ROM) and
          unsigned(C_HMAP_IDE_ROM) + 4   = unsigned(C_HMAP_IDE_ROM_GUARD) and
          unsigned(C_HMAP_IDE_ROM_GUARD) < unsigned(C_HMAP_TOP_GUARD) and
          unsigned(C_HMAP_TOP_GUARD)     < unsigned(C_HMAP_SIZE)
      report "HyperRAM: the drive pools are not ordered and guarded"
      severity failure;

   -- Megamiga: the arbiter tree below ends in flp_bram instead of the SDRAM floppy port. Of
   -- its masters only the IDE ROM loader and the IDE ROM reads still move data; flp_bram keeps
   -- the ROM window in block RAM and answers every other address with 0.
   i_flp_bram : entity work.flp_bram
      generic map (
         G_BASE              => C_HMAP_IDE_ROM(9 downto 0) & x"000",
         G_ADDR_WIDTH        => 14                       -- the 4 windows of C_HMAP_IDE_ROM
      )
      port map (
         clk_i               => amiga_clk,
         rst_i               => amiga_rst,
         avm_write_i         => mem_avm_write,
         avm_read_i          => mem_avm_read,
         avm_address_i       => mem_avm_address,
         avm_writedata_i     => mem_avm_writedata,
         avm_byteenable_i    => mem_avm_byteenable,
         avm_burstcount_i    => mem_avm_burstcount,
         avm_readdata_o      => mem_avm_readdata,
         avm_readdatavalid_o => mem_avm_readdatavalid,
         avm_waitrequest_o   => mem_avm_waitrequest
      ); -- i_flp_bram

   gen_adf_wrapper : for u in 0 to 2 generate
      constant C_POOL : std_logic_vector(15 downto 0) := C_HMAP_ADF_POOLS(u);
   begin
      i_adf_mount_wrapper : entity work.adf_mount_wrapper
         generic map (
            G_BASE_ADDRESS => C_POOL(9 downto 0) & x"000"
         )
         port map (
            qnice_clk_i          => qnice_clk_i,
            qnice_rst_i          => qnice_rst_i,
            qnice_addr_i         => qnice_dev_addr_i,
            qnice_data_i         => qnice_dev_data_i,
            qnice_ce_i           => qnice_adf_ce(u),
            qnice_we_i           => qnice_dev_we_i,
            qnice_data_o         => qnice_adf_data(u),
            qnice_wait_o         => qnice_adf_wait(u),

            qnice_disk_mounted_o => qnice_adf_mounted(u),
            qnice_disk_tracks_o  => qnice_adf_tracks(u),

            qnice_write_en_o     => qnice_adf_write_en(u),
            qnice_any_dirty_o    => qnice_adf_any_dirty(u),
            qnice_wrt_track_i    => qnice_adf_wrt_track,
            qnice_wrt_req_i      => qnice_adf_wrt_req(u),
            qnice_wrt_ack_o      => qnice_adf_wrt_ack(u),

            hr_clk_i             => amiga_clk,             -- SDRAM floppy port side
            hr_rst_i             => amiga_rst,
            hr_write_o           => mem_adf_avm_write(u),
            hr_read_o            => mem_adf_avm_read(u),
            hr_address_o         => mem_adf_avm_address(u),
            hr_writedata_o       => mem_adf_avm_writedata(u),
            hr_byteenable_o      => mem_adf_avm_byteenable(u),
            hr_burstcount_o      => mem_adf_avm_burstcount(u),
            hr_readdata_i        => mem_adf_avm_readdata(u),
            hr_readdatavalid_i   => mem_adf_avm_readdatavalid(u),
            hr_waitrequest_i     => mem_adf_avm_waitrequest(u)
         ); -- i_adf_mount_wrapper
   end generate gen_adf_wrapper;

   -- IDE boot ROM loader: a fourth mount wrapper, used only as its byte-window bridge (the
   -- optional auto-load streams lide.rom in without the CSR handshake, so the ADF size
   -- validator and the write-back CSR stay idle). Even ROM bytes land in bits 7:0.
   i_iderom_wrapper : entity work.adf_mount_wrapper
      generic map (
         G_BASE_ADDRESS => C_HMAP_IDE_ROM(9 downto 0) & x"000"
      )
      port map (
         qnice_clk_i          => qnice_clk_i,
         qnice_rst_i          => qnice_rst_i,
         qnice_addr_i         => qnice_dev_addr_i,
         qnice_data_i         => qnice_dev_data_i,
         qnice_ce_i           => qnice_iderom_ce,
         qnice_we_i           => qnice_dev_we_i,
         qnice_data_o         => qnice_iderom_data,
         qnice_wait_o         => qnice_iderom_wait,

         qnice_disk_mounted_o => open,
         qnice_disk_tracks_o  => open,

         qnice_write_en_o     => open,
         qnice_any_dirty_o    => open,
         qnice_wrt_track_i    => x"00",
         qnice_wrt_req_i      => '0',
         qnice_wrt_ack_o      => open,

         hr_clk_i             => amiga_clk,                -- SDRAM floppy port side
         hr_rst_i             => amiga_rst,
         hr_write_o           => mem_ldr_avm_write,
         hr_read_o            => mem_ldr_avm_read,
         hr_address_o         => mem_ldr_avm_address,
         hr_writedata_o       => mem_ldr_avm_writedata,
         hr_byteenable_o      => mem_ldr_avm_byteenable,
         hr_burstcount_o      => mem_ldr_avm_burstcount,
         hr_readdata_i        => mem_ldr_avm_readdata,
         hr_readdatavalid_i   => mem_ldr_avm_readdatavalid,
         hr_waitrequest_i     => mem_ldr_avm_waitrequest
      ); -- i_iderom_wrapper

   ---------------------------------------------------------------------------------------------
   -- HDMI flicker-free core-speed FSM (issue #12), hr_clk domain
   ---------------------------------------------------------------------------------------------

   -- Bang-bang loop: nudge the core clock so its frame rate embraces the exact 50.000 Hz HDMI
   -- output. hr_low_i/hr_high_i are the ascal write-lead over/underflow flags, registered in
   -- the same hr_clk net (hdmi_flicker_free.vhd) -> sampled here without any CDC. Direction is
   -- inverted vs C64MEGA65: the Amiga's native rate is BELOW 50, so "too slow" picks the FAST
   -- twin and "too fast" falls back to native. The OFF override forces authentic native and is
   -- last so it always wins. The two flags are mutually exclusive, so their order is immaterial.
   p_flicker_fsm : process (hr_clk_i)
   begin
      if rising_edge(hr_clk_i) then
         if hr_low_i = '1' then      -- core too slow (write pointer lagging) ...
            hr_core_speed <= "01";   -- ... speed up: FAST twin (28.4375 MHz, above 50)
         end if;
         if hr_high_i = '1' then     -- core too fast (write pointer leading) ...
            hr_core_speed <= "00";   -- ... slow down: NATIVE (28.375 MHz, below 50)
         end if;
         if hr_hdmi_ff = '0' then    -- flicker-free OFF ...
            hr_core_speed <= "00";   -- ... hold authentic native, no dither
         end if;
      end if;
   end process; -- p_flicker_fsm

   -- Flicker-free ON/OFF menu bit into the hr_clk domain. Toggling it live only changes the
   -- glitch-free mux select, so there is no core reset (identical to C64MEGA65's mechanism).
   i_cdc_hdmi_ff : entity work.cdc_stable
      generic map (
         G_DATA_SIZE    => 1,
         G_REGISTER_SRC => true
      )
      port map (
         src_clk_i     => amiga_clk,
         src_data_i(0) => a_osm(C_MENU_HDMI_FF),
         dst_clk_i     => hr_clk_i,
         dst_data_o(0) => hr_hdmi_ff
      ); -- i_cdc_hdmi_ff

   -- mount + write-back status of all three drives into the core clock domain
   -- (slowly varying flags + track counts; covered by M2M/common.xdc's
   -- cdc_stable constraint). One instance for all drives: the drives are
   -- independent, so a per-bit settling skew between them is harmless.
   i_cdc_adf_mount : entity work.cdc_stable
      generic map (
         G_DATA_SIZE    => 33,
         G_REGISTER_SRC => true
      )
      port map (
         src_clk_i                 => qnice_clk_i,
         src_data_i( 7 downto  0)  => qnice_adf_tracks(0),
         src_data_i(15 downto  8)  => qnice_adf_tracks(1),
         src_data_i(23 downto 16)  => qnice_adf_tracks(2),
         src_data_i(26 downto 24)  => qnice_adf_mounted,
         src_data_i(29 downto 27)  => qnice_adf_write_en,
         src_data_i(32 downto 30)  => qnice_adf_any_dirty,
         dst_clk_i                 => amiga_clk,
         dst_data_o(23 downto  0)  => main_adf_tracks,
         dst_data_o(26 downto 24)  => main_adf_mounted,
         dst_data_o(29 downto 27)  => main_adf_writable,
         dst_data_o(32 downto 30)  => main_adf_dirty
      ); -- i_cdc_adf_mount

   -- dirty-track event channel main->qnice: two-phase toggle handshake, now
   -- with one request toggle per drive and a SHARED track payload. The engine
   -- holds the track number stable, waits ~1 us, THEN flips the toggle of the
   -- owning drive (and the payload stays put until that ack round trip
   -- completes), so cdc_stable's per-bit settling can never deliver a torn
   -- payload with a fresh toggle, and the two idle drives see no edge at all.
   -- Ack returns the same way. All three instances are covered by the
   -- common.xdc cdc_stable set_max_delay constraint.
   i_cdc_adf_wrt_evt : entity work.cdc_stable
      generic map (
         G_DATA_SIZE    => 11,
         G_REGISTER_SRC => true
      )
      port map (
         src_clk_i                => amiga_clk,
         src_data_i( 7 downto 0)  => main_adf_wr_track,
         src_data_i(10 downto 8)  => main_adf_wr_req,
         dst_clk_i                => qnice_clk_i,
         dst_data_o( 7 downto 0)  => qnice_adf_wrt_track,
         dst_data_o(10 downto 8)  => qnice_adf_wrt_req
      ); -- i_cdc_adf_wrt_evt

   i_cdc_adf_wrt_ack : entity work.cdc_stable
      generic map (
         G_DATA_SIZE    => 3,
         G_REGISTER_SRC => true
      )
      port map (
         src_clk_i               => qnice_clk_i,
         src_data_i(2 downto 0)  => qnice_adf_wrt_ack,
         dst_clk_i               => amiga_clk,
         dst_data_o(2 downto 0)  => main_adf_wr_ack
      ); -- i_cdc_adf_wrt_ack

   -- The track engine and the IDE board's ROM reads already run on the core clock, like the
   -- arbiters and the SDRAM floppy port, so they connect directly (no CDC FIFO any more).
   -- Megamiga: the track engine is served by adf_sd (the ADF images are on the SD card), so
   -- this arbiter slave is idle; the pools in the SDRAM floppy area are unused
   --mem_flp_avm_write          <= main_adf_avm_write;
   --mem_flp_avm_read           <= main_adf_avm_read;
   --mem_flp_avm_address        <= main_adf_avm_address;
   --mem_flp_avm_writedata      <= main_adf_avm_writedata;
   --mem_flp_avm_byteenable     <= main_adf_avm_byteenable;
   --mem_flp_avm_burstcount     <= main_adf_avm_burstcount;
   --main_adf_avm_readdata      <= mem_flp_avm_readdata;
   --main_adf_avm_readdatavalid <= mem_flp_avm_readdatavalid;
   --main_adf_avm_waitrequest   <= mem_flp_avm_waitrequest;
   mem_flp_avm_write          <= '0';
   mem_flp_avm_read           <= '0';
   mem_flp_avm_address        <= (others => '0');
   mem_flp_avm_writedata      <= (others => '0');
   mem_flp_avm_byteenable     <= "11";
   mem_flp_avm_burstcount     <= x"01";

   mem_rom_avm_write             <= '0';
   mem_rom_avm_read              <= main_iderom_avm_read;
   mem_rom_avm_address           <= main_iderom_avm_address;
   mem_rom_avm_writedata         <= x"0000";
   mem_rom_avm_byteenable        <= "11";
   mem_rom_avm_burstcount        <= x"01";
   main_iderom_avm_readdata      <= mem_rom_avm_readdata;
   main_iderom_avm_readdatavalid <= mem_rom_avm_readdatavalid;
   main_iderom_avm_waitrequest   <= mem_rom_avm_waitrequest;

   -- Flatten the masters into the packed arbiter interface. Slave 0 is the
   -- track engine (the only latency-sensitive one - Paula is waiting for its
   -- sector), slaves 1/2 are the df0/df1 mount wrappers, slave 3 merges the
   -- df2 wrapper with the IDE board's masters (boot ROM loader at startup, ROM
   -- reads while Kickstart and lide.device run from the ROM). The mount
   -- wrappers only run while the Shell streams an image from the SD card.
   mem_arb_write <= mem_s3_avm_write & mem_adf_avm_write(1 downto 0) & mem_flp_avm_write;
   mem_arb_read  <= mem_s3_avm_read  & mem_adf_avm_read(1 downto 0)  & mem_flp_avm_read;

   mem_arb_address(31 downto 0)      <= mem_flp_avm_address;
   mem_arb_writedata(15 downto 0)    <= mem_flp_avm_writedata;
   mem_arb_byteenable(1 downto 0)    <= mem_flp_avm_byteenable;
   mem_arb_burstcount(7 downto 0)    <= mem_flp_avm_burstcount;
   mem_flp_avm_readdata              <= mem_arb_readdata(15 downto 0);
   mem_flp_avm_readdatavalid         <= mem_arb_readdatavalid(0);
   mem_flp_avm_waitrequest           <= mem_arb_waitrequest(0);

   gen_arb_flatten : for u in 0 to 1 generate
      mem_arb_address(32 * (u + 2) - 1 downto 32 * (u + 1)) <= mem_adf_avm_address(u);
      mem_arb_writedata(16 * (u + 2) - 1 downto 16 * (u + 1)) <= mem_adf_avm_writedata(u);
      mem_arb_byteenable(2 * (u + 2) - 1 downto 2 * (u + 1)) <= mem_adf_avm_byteenable(u);
      mem_arb_burstcount(8 * (u + 2) - 1 downto 8 * (u + 1)) <= mem_adf_avm_burstcount(u);
      mem_adf_avm_readdata(u)      <= mem_arb_readdata(16 * (u + 2) - 1 downto 16 * (u + 1));
      mem_adf_avm_readdatavalid(u) <= mem_arb_readdatavalid(u + 1);
      mem_adf_avm_waitrequest(u)   <= mem_arb_waitrequest(u + 1);
   end generate gen_arb_flatten;

   mem_arb_address(4 * 32 - 1 downto 3 * 32)   <= mem_s3_avm_address;
   mem_arb_writedata(4 * 16 - 1 downto 3 * 16) <= mem_s3_avm_writedata;
   mem_arb_byteenable(4 * 2 - 1 downto 3 * 2)  <= mem_s3_avm_byteenable;
   mem_arb_burstcount(4 * 8 - 1 downto 3 * 8)  <= mem_s3_avm_burstcount;
   mem_s3_avm_readdata                         <= mem_arb_readdata(4 * 16 - 1 downto 3 * 16);
   mem_s3_avm_readdatavalid                    <= mem_arb_readdatavalid(3);
   mem_s3_avm_waitrequest                      <= mem_arb_waitrequest(3);

   assert C_ARB_SLAVES >= 2 and C_ARB_SLAVES <= 4
      report "avm_arbit_general implements 2..4 slaves only - further slaves are left unconnected"
      severity failure;

   -- IDE board: boot ROM loader (startup only) + the board's ROM reads
   i_avm_arbit_ide : entity work.avm_arbit
      generic map (
         G_PREFER_SWAP  => false,
         G_FREQ_HZ      => CORE_CLK_SPEED,
         G_ADDRESS_SIZE => 32,
         G_DATA_SIZE    => 16
      )
      port map (
         clk_i                  => amiga_clk,
         rst_i                  => amiga_rst,
         s0_avm_write_i         => mem_ldr_avm_write,
         s0_avm_read_i          => mem_ldr_avm_read,
         s0_avm_address_i       => mem_ldr_avm_address,
         s0_avm_writedata_i     => mem_ldr_avm_writedata,
         s0_avm_byteenable_i    => mem_ldr_avm_byteenable,
         s0_avm_burstcount_i    => mem_ldr_avm_burstcount,
         s0_avm_readdata_o      => mem_ldr_avm_readdata,
         s0_avm_readdatavalid_o => mem_ldr_avm_readdatavalid,
         s0_avm_waitrequest_o   => mem_ldr_avm_waitrequest,
         s1_avm_write_i         => mem_rom_avm_write,
         s1_avm_read_i          => mem_rom_avm_read,
         s1_avm_address_i       => mem_rom_avm_address,
         s1_avm_writedata_i     => mem_rom_avm_writedata,
         s1_avm_byteenable_i    => mem_rom_avm_byteenable,
         s1_avm_burstcount_i    => mem_rom_avm_burstcount,
         s1_avm_readdata_o      => mem_rom_avm_readdata,
         s1_avm_readdatavalid_o => mem_rom_avm_readdatavalid,
         s1_avm_waitrequest_o   => mem_rom_avm_waitrequest,
         m_avm_write_o          => mem_ide_avm_write,
         m_avm_read_o           => mem_ide_avm_read,
         m_avm_address_o        => mem_ide_avm_address,
         m_avm_writedata_o      => mem_ide_avm_writedata,
         m_avm_byteenable_o     => mem_ide_avm_byteenable,
         m_avm_burstcount_o     => mem_ide_avm_burstcount,
         m_avm_readdata_i       => mem_ide_avm_readdata,
         m_avm_readdatavalid_i  => mem_ide_avm_readdatavalid,
         m_avm_waitrequest_i    => mem_ide_avm_waitrequest
      ); -- i_avm_arbit_ide

   -- slave 3 of the general arbiter: the df2 mount wrapper + the IDE masters
   i_avm_arbit_s3 : entity work.avm_arbit
      generic map (
         G_PREFER_SWAP  => false,
         G_FREQ_HZ      => CORE_CLK_SPEED,
         G_ADDRESS_SIZE => 32,
         G_DATA_SIZE    => 16
      )
      port map (
         clk_i                  => amiga_clk,
         rst_i                  => amiga_rst,
         s0_avm_write_i         => mem_adf_avm_write(2),
         s0_avm_read_i          => mem_adf_avm_read(2),
         s0_avm_address_i       => mem_adf_avm_address(2),
         s0_avm_writedata_i     => mem_adf_avm_writedata(2),
         s0_avm_byteenable_i    => mem_adf_avm_byteenable(2),
         s0_avm_burstcount_i    => mem_adf_avm_burstcount(2),
         s0_avm_readdata_o      => mem_adf_avm_readdata(2),
         s0_avm_readdatavalid_o => mem_adf_avm_readdatavalid(2),
         s0_avm_waitrequest_o   => mem_adf_avm_waitrequest(2),
         s1_avm_write_i         => mem_ide_avm_write,
         s1_avm_read_i          => mem_ide_avm_read,
         s1_avm_address_i       => mem_ide_avm_address,
         s1_avm_writedata_i     => mem_ide_avm_writedata,
         s1_avm_byteenable_i    => mem_ide_avm_byteenable,
         s1_avm_burstcount_i    => mem_ide_avm_burstcount,
         s1_avm_readdata_o      => mem_ide_avm_readdata,
         s1_avm_readdatavalid_o => mem_ide_avm_readdatavalid,
         s1_avm_waitrequest_o   => mem_ide_avm_waitrequest,
         m_avm_write_o          => mem_s3_avm_write,
         m_avm_read_o           => mem_s3_avm_read,
         m_avm_address_o        => mem_s3_avm_address,
         m_avm_writedata_o      => mem_s3_avm_writedata,
         m_avm_byteenable_o     => mem_s3_avm_byteenable,
         m_avm_burstcount_o     => mem_s3_avm_burstcount,
         m_avm_readdata_i       => mem_s3_avm_readdata,
         m_avm_readdatavalid_i  => mem_s3_avm_readdatavalid,
         m_avm_waitrequest_i    => mem_s3_avm_waitrequest
      ); -- i_avm_arbit_s3

   ---------------------------------------------------------------------------------------------
   -- RTG graphics card (Megamiga): the board memory in HyperRAM
   --
   -- The 68020's fram_* cycles to $02xxxxxx (main_fram_rtg) go to rtg_vram instead of the SDRAM;
   -- rtg_vram turns them into Avalon accesses at HyperRAM byte $400000.. (4 MB; reads fetch whole
   -- 16-word blocks into a read-ahead buffer, cleared while the blitter is busy), which
   -- cross to the HyperRAM clock and use the framework's hr_core_* port (free since the floppy
   -- buffers moved to the SDRAM). ascal reads the same HyperRAM in framebuffer mode: the fb_*
   -- outputs below, from MiSTer's RTG registers in main.vhd. The rebuilt Picasso96 driver
   -- (CORE/rtg/MiSTer.card.asm) writes the HyperRAM byte address into the base register, so
   -- fb_base_o is the register as it is - exactly what MiSTer's driver does with its DDR3.
   -- On the HyperRAM side, rtg_wcomb gathers consecutive words into bursts of up to 16: one
   -- HyperRAM transaction per word would cost ~15-20 HyperRAM clocks of overhead each. The
   -- blitter (rtg_blitter, registers at $B80800) shares the hr_core port with it through an
   -- avm_arbit; it starts a command only once the CPU path (FIFO output + combiner) is quiet.
   ---------------------------------------------------------------------------------------------

   main_sdram_fram_sel <= main_fram_sel and not main_fram_rtg;
   main_fram_rddata    <= main_vram_rddata when main_fram_rtg = '1' else main_sdram_rddata;
   main_fram_ready     <= main_vram_ready  when main_fram_rtg = '1' else main_sdram_ready;

   -- the core reset (button, or the Shell holding the core) and the clock-generator reset; the
   -- framework resets the HyperRAM side together with the core (reset_core_n)
   -- Megamiga, November 2026: on R3 (amiga_mem_r3's Fast RAM) also the long reset, which resets the
   -- HyperRAM side too (see r3_mem_rst); R4/R5/R6 unchanged. Original:
   --main_vram_rst <= a_reset_core or amiga_rst;
   main_vram_rst <= a_reset_core or amiga_rst or (a_reset_m2m and not C_SDRAM_SL);

   -- Megamiga, November 2026: on R3 amiga_mem_r3 drives main_vram_avm_* (no RTG card there,
   -- rtg_vram is trimmed)
   i_rtg_vram : entity work.rtg_vram
      port map (
         clk_i                 => amiga_clk,
         rst_i                 => main_vram_rst,
         sel_i                 => main_fram_sel and main_fram_rtg,
         we_i                  => main_fram_we,
         addr_i                => main_fram_addr(21 downto 1),
         lds_n_i               => main_fram_lds_n,
         uds_n_i               => main_fram_uds_n,
         data_i                => main_fram_wrdata,
         data_o                => main_vram_rddata,
         ready_o               => main_vram_ready,
         inval_i               => main_blt_busy,
         avm_write_o           => rtg_avm_write,
         avm_read_o            => rtg_avm_read,
         avm_address_o         => rtg_avm_address,
         avm_writedata_o       => rtg_avm_writedata,
         avm_byteenable_o      => rtg_avm_byteenable,
         avm_burstcount_o      => rtg_avm_burstcount,
         avm_readdata_i        => main_vram_avm_readdata,
         avm_readdatavalid_i   => main_vram_avm_readdatavalid,
         avm_waitrequest_i     => main_vram_avm_waitrequest
      ); -- i_rtg_vram
   main_vram_avm_write      <= rtg_avm_write      when C_HAS_SDRAM else r3_avm_write;
   main_vram_avm_read       <= rtg_avm_read       when C_HAS_SDRAM else r3_avm_read;
   main_vram_avm_address    <= rtg_avm_address    when C_HAS_SDRAM else r3_avm_address;
   main_vram_avm_writedata  <= rtg_avm_writedata  when C_HAS_SDRAM else r3_avm_writedata;
   main_vram_avm_byteenable <= rtg_avm_byteenable when C_HAS_SDRAM else r3_avm_byteenable;
   main_vram_avm_burstcount <= rtg_avm_burstcount when C_HAS_SDRAM else r3_avm_burstcount;

   i_avm_fifo_vram : entity work.avm_fifo
      generic map (
         G_WR_DEPTH     => 16,
         G_RD_DEPTH     => 32,                          -- a 16-word read-ahead burst, with room
         G_FILL_SIZE    => 1,
         G_ADDRESS_SIZE => 32,
         G_DATA_SIZE    => 16
      )
      port map (
         s_clk_i               => amiga_clk,
         s_rst_i               => main_vram_rst,
         s_avm_waitrequest_o   => main_vram_avm_waitrequest,
         s_avm_write_i         => main_vram_avm_write,
         s_avm_read_i          => main_vram_avm_read,
         s_avm_address_i       => main_vram_avm_address,
         s_avm_writedata_i     => main_vram_avm_writedata,
         s_avm_byteenable_i    => main_vram_avm_byteenable,
         s_avm_burstcount_i    => main_vram_avm_burstcount,
         s_avm_readdata_o      => main_vram_avm_readdata,
         s_avm_readdatavalid_o => main_vram_avm_readdatavalid,
         m_clk_i               => hr_clk_i,
         m_rst_i               => hr_rst_i,
         m_avm_waitrequest_i   => hr_vram_avm_waitrequest,
         m_avm_write_o         => hr_vram_avm_write,
         m_avm_read_o          => hr_vram_avm_read,
         m_avm_address_o       => hr_vram_avm_address,
         m_avm_writedata_o     => hr_vram_avm_writedata,
         m_avm_byteenable_o    => hr_vram_avm_byteenable,
         m_avm_burstcount_o    => hr_vram_avm_burstcount,
         m_avm_readdata_i      => hr_vram_avm_readdata,
         m_avm_readdatavalid_i => hr_vram_avm_readdatavalid
      ); -- i_avm_fifo_vram

   i_rtg_wcomb : entity work.rtg_wcomb
      port map (
         clk_i                 => hr_clk_i,
         rst_i                 => hr_rst_i,
         s_avm_write_i         => hr_vram_avm_write,
         s_avm_read_i          => hr_vram_avm_read,
         s_avm_address_i       => hr_vram_avm_address,
         s_avm_burstcount_i    => hr_vram_avm_burstcount,
         s_avm_writedata_i     => hr_vram_avm_writedata,
         s_avm_byteenable_i    => hr_vram_avm_byteenable,
         s_avm_waitrequest_o   => hr_vram_avm_waitrequest,
         s_avm_readdata_o      => hr_vram_avm_readdata,
         s_avm_readdatavalid_o => hr_vram_avm_readdatavalid,
         m_avm_write_o         => hr_wc_avm_write,
         m_avm_read_o          => hr_wc_avm_read,
         m_avm_address_o       => hr_wc_avm_address,
         m_avm_writedata_o     => hr_wc_avm_writedata,
         m_avm_byteenable_o    => hr_wc_avm_byteenable,
         m_avm_burstcount_o    => hr_wc_avm_burstcount,
         m_avm_readdata_i      => hr_wc_avm_readdata,
         m_avm_readdatavalid_i => hr_wc_avm_readdatavalid,
         m_avm_waitrequest_i   => hr_wc_avm_waitrequest,
         flush_i               => hr_wcomb_flush,
         idle_o                => hr_wcomb_idle
      ); -- i_rtg_wcomb

   -- the CPU path holds nothing for the board memory: FIFO output empty, combiner empty
   hr_vram_quiet <= hr_wcomb_idle and not (hr_vram_avm_write or hr_vram_avm_read);

   -- Megamiga, November 2026: no RTG blitter on R3 (2 block RAM tiles; no RTG card there):
   -- its outputs are replaced by idle values there, so synthesis trims it
   i_rtg_blitter : entity work.rtg_blitter
      port map (
         m_clk_i               => amiga_clk,
         m_sel_i               => main_blt_sel,
         m_wr_i                => main_blt_wr,
         m_rs_i                => main_blt_rs,
         m_data_i              => main_blt_din,
         m_data_o              => blt_dout,
         m_busy_o              => blt_busy,
         h_clk_i               => hr_clk_i,
         h_rst_i               => hr_rst_i,
         h_quiet_i             => hr_vram_quiet,
         h_flush_o             => blt_flush,
         h_busy_o              => open,
         avm_write_o           => blt_avm_write,
         avm_read_o            => blt_avm_read,
         avm_address_o         => blt_avm_address,
         avm_writedata_o       => blt_avm_writedata,
         avm_byteenable_o      => blt_avm_byteenable,
         avm_burstcount_o      => blt_avm_burstcount,
         avm_readdata_i        => hr_blt_avm_readdata,
         avm_readdatavalid_i   => hr_blt_avm_readdatavalid,
         avm_waitrequest_i     => hr_blt_avm_waitrequest
      ); -- i_rtg_blitter
   main_blt_dout         <= blt_dout           when C_HAS_SDRAM else (others => '0');
   main_blt_busy         <= blt_busy           when C_HAS_SDRAM else '0';
   hr_wcomb_flush        <= blt_flush          when C_HAS_SDRAM else '0';
   hr_blt_avm_write      <= blt_avm_write      when C_HAS_SDRAM else hr_ch_avm_write;
   hr_blt_avm_read       <= blt_avm_read       when C_HAS_SDRAM else hr_ch_avm_read;
   hr_blt_avm_address    <= blt_avm_address    when C_HAS_SDRAM else hr_ch_avm_address;
   hr_blt_avm_writedata  <= blt_avm_writedata  when C_HAS_SDRAM else hr_ch_avm_writedata;
   hr_blt_avm_byteenable <= blt_avm_byteenable when C_HAS_SDRAM else hr_ch_avm_byteenable;
   hr_blt_avm_burstcount <= blt_avm_burstcount when C_HAS_SDRAM else hr_ch_avm_burstcount;

   i_avm_arbit_rtg : entity work.avm_arbit
      generic map (
         G_PREFER_SWAP  => false,
         G_FREQ_HZ      => 100_000_000,
         G_ADDRESS_SIZE => 32,
         G_DATA_SIZE    => 16
      )
      port map (
         clk_i                  => hr_clk_i,
         rst_i                  => hr_rst_i,
         s0_avm_write_i         => hr_wc_avm_write,
         s0_avm_read_i          => hr_wc_avm_read,
         s0_avm_address_i       => hr_wc_avm_address,
         s0_avm_writedata_i     => hr_wc_avm_writedata,
         s0_avm_byteenable_i    => hr_wc_avm_byteenable,
         s0_avm_burstcount_i    => hr_wc_avm_burstcount,
         s0_avm_readdata_o      => hr_wc_avm_readdata,
         s0_avm_readdatavalid_o => hr_wc_avm_readdatavalid,
         s0_avm_waitrequest_o   => hr_wc_avm_waitrequest,
         s1_avm_write_i         => hr_blt_avm_write,
         s1_avm_read_i          => hr_blt_avm_read,
         s1_avm_address_i       => hr_blt_avm_address,
         s1_avm_writedata_i     => hr_blt_avm_writedata,
         s1_avm_byteenable_i    => hr_blt_avm_byteenable,
         s1_avm_burstcount_i    => hr_blt_avm_burstcount,
         s1_avm_readdata_o      => hr_blt_avm_readdata,
         s1_avm_readdatavalid_o => hr_blt_avm_readdatavalid,
         s1_avm_waitrequest_o   => hr_blt_avm_waitrequest,
         m_avm_write_o          => hr_core_write_o,
         m_avm_read_o           => hr_core_read_o,
         m_avm_address_o        => hr_core_address_o,
         m_avm_writedata_o      => hr_core_writedata_o,
         m_avm_byteenable_o     => hr_core_byteenable_o,
         m_avm_burstcount_o     => hr_core_burstcount_o,
         m_avm_readdata_i       => hr_core_readdata_i,
         m_avm_readdatavalid_i  => hr_core_readdatavalid_i,
         m_avm_waitrequest_i    => hr_core_waitrequest_i
      ); -- i_avm_arbit_rtg

   fb_format_o  <= '0' & main_rtg_format;
   fb_pal_clk_o <= amiga_clk;

   -- round-robin per whole transaction; the masters never compete in practice
   -- (a mount streams while the engine is idle and vice versa). Keep this at
   -- 4 slaves: avm_arbit_general implements 2..4 only.
   i_avm_arbit_adf : entity work.avm_arbit_general
      generic map (
         G_NUM_SLAVES   => C_ARB_SLAVES,
         G_FREQ_HZ      => CORE_CLK_SPEED,
         G_ADDRESS_SIZE => 32,
         G_DATA_SIZE    => 16
      )
      port map (
         clk_i                 => amiga_clk,
         rst_i                 => amiga_rst,

         s_avm_write_i         => mem_arb_write,
         s_avm_read_i          => mem_arb_read,
         s_avm_address_i       => mem_arb_address,
         s_avm_writedata_i     => mem_arb_writedata,
         s_avm_byteenable_i    => mem_arb_byteenable,
         s_avm_burstcount_i    => mem_arb_burstcount,
         s_avm_readdata_o      => mem_arb_readdata,
         s_avm_readdatavalid_o => mem_arb_readdatavalid,
         s_avm_waitrequest_o   => mem_arb_waitrequest,

         m_avm_write_o         => mem_avm_write,
         m_avm_read_o          => mem_avm_read,
         m_avm_address_o       => mem_avm_address,
         m_avm_writedata_o     => mem_avm_writedata,
         m_avm_byteenable_o    => mem_avm_byteenable,
         m_avm_burstcount_o    => mem_avm_burstcount,
         m_avm_readdata_i      => mem_avm_readdata,
         m_avm_readdatavalid_i => mem_avm_readdatavalid,
         m_avm_waitrequest_i   => mem_avm_waitrequest
      ); -- i_avm_arbit_adf

end architecture synthesis;

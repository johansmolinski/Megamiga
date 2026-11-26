; Megamiga.card - P96 RTG driver for the Megamiga graphics card (MEGA65)
; Megamiga, October 2026: renamed from MiSTer's MiSTer.card - it finds the card as an
; autoconfig Zorro III board first and the card no longer answers with MiSTer's ID, so
; it is not MiSTer's driver any more (and a MiSTer package's MiSTer.card can no longer
; overwrite it). The board name is "Megamiga": Devs:Monitors/Megamiga, BOARDTYPE=Megamiga.

; Minimig.card - P96 RTG driver for the Minimig Amiga core
; MiSTer specific version

; Adapted by Alastair M. Robinson from a similar project
; for the Replay board - WWW.FPGAArcade.COM

; Replay.card - P96 RTG driver for the REPLAY Amiga core
; Copyright (C) FPGAArcade community
;
; Contributors : Jakub Bednarski, Mike Johnson, Jim Drew, Erik Hemming, Nicolas Hamel
;
; This software is licensed under LPGLv2.1 ; see LICENSE file


; 0.1 - Cut down to the bare bones...

        machine 68020

        include P96/P96BoardInfo.i
        include P96/P96ModeInfo.i
        include P96/P96CardStruct.i

        include hardware/custom.i
        include hardware/intbits.i
        include exec/exec.i
        include lvo/exec_lib.i

; If you define the Debug Symbol make sure the monitor file is in
; sys:storage/monitors - debug output seems to crash the system if
; it happens during startup.

;debug

; Megamiga: the board has a fill/copy/template engine (CORE/vhdl/rtg_blitter.vhd)
HasBlitter
;blitterhistory
;HasSprite

beacon:
        move.l  #8191,d0
.loop
        move.w  d0,$dff180
        dbf     d0,.loop
        rts

BUG MACRO
        IFD     debug

        ifnc    "","\9"
        move.l  \9,-(sp)
        endc
        ifnc    "","\8"
        move.l  \8,-(sp)
        endc
        ifnc    "","\7"
        move.l  \7,-(sp)
        endc
        ifnc    "","\6"
        move.l  \6,-(sp)
        endc
        ifnc    "","\5"
        move.l  \5,-(sp)
        endc
        ifnc    "","\4"
        move.l  \4,-(sp)
        endc
        ifnc    "","\3"
        move.l  \3,-(sp)
        endc
        ifnc    "","\2"
        move.l  \2,-(sp)
        endc

        jsr     bugprintf

        dc.b    \1,$d,$a,0
        even

        adda.w  #(NARG-1)*4,sp

        ENDC
        ENDM

****************************************************************************
;       section ReplayRTG,code
****************************************************************************
; Megamiga (MEGA65), October 2026: the board memory is 4 MB of the MEGA65's
; HyperRAM (byte addresses $400000-$7FFFFF, where the scaler reads it), not
; MiSTer's 8 MB of DDR3 at $27000000. The CPU still sees it at $02000000.
;MEMORY_SIZE   EQU $800000   ; 8MB framebuffer
MEMORY_SIZE   EQU $400000   ; 4MB framebuffer
MEMORY_BASE   EQU $02000000
REGISTER_BASE EQU $b80100

;FB_BASE EQU $27000000 ; MiSTer physical memory address
FB_BASE EQU $00400000 ; Megamiga: HyperRAM byte address of the board memory

; Megamiga: the blitter registers (rtg_blitter.vhd)
BLT_BASE    EQU $b80800
; Megamiga, October 2026: the card is also an autoconfig Zorro III board (manufacturer
; 2011, product 102, 8 MB): the board memory at its base, the register page ($B80000)
; at +$400000. An MMU setup maps a configured board (Commodore's 68040.library maps
; nothing else), so FindCard takes the addresses from the board when there is one and
; MiSTer's fixed addresses only without it. The routines below read them from MemBase,
; MemEnd and BltBase (always through an address register: a PC-relative operand is a
; program space access and could come from the 68040's instruction cache).
BOARD_MANUF EQU 2011
BOARD_PROD  EQU 102
BOARD_REGS  EQU $400000+(REGISTER_BASE&$fff)
_LVOFindConfigDev EQU -72
BLT_SRC     EQU $00     ; long: source byte address of the first line to do
BLT_DST     EQU $04     ; long: destination byte address of the first line
BLT_SSTRIDE EQU $08     ; word: signed source line distance
BLT_DSTRIDE EQU $0a     ; word: signed destination line distance
BLT_WIDTH   EQU $0c     ; word: bytes per line (1..BLT_MAXW)
BLT_HEIGHT  EQU $0e     ; word: lines
BLT_PAT     EQU $10     ; long: fill pattern in memory order
BLT_BPP     EQU $14     ; word: bytes per pixel of the pattern (1, 2, 4)
BLT_CMD     EQU $16     ; word: 1 = fill, 2 = copy, 3 = template; read: bit 0 = busy
BLT_TBYTES  EQU $18     ; word: template bytes per line
BLT_TCTRL   EQU $1a     ; word: template bit offset (2:0), JAM2 (3), INVERSVID (4)
BLT_BGPAT   EQU $20     ; long: template background pattern
BLT_MASK    EQU $24     ; word: plane mask in bits 7:0 ($FF = none)
BLT_MAXW    EQU 8190

; BlitTemplate copies the template into one of two scratch areas behind the
; memory Picasso96 manages (MemorySpaceSize) and below the mouse save buffer,
; so the copy of one template overlaps the engine drawing the previous one
TMPL_OFF    EQU MEMORY_SIZE-$40000
TMPL_HALF   EQU $10000

; Megamiga 0.7 (issue #18): Picasso96 allocates bitmaps from MemoryBase up to
; MemoryBase + MemorySize, so the top 256 KB (the template scratch areas and the
; mouse save buffer) must be left out of MemorySize - as WinUAE's uaegfx does with
; its reserved memory. MemorySpaceBase/MemorySpaceSize only tell Picasso96 the
; address range of the board (BIF_CACHEMODECHANGE) and stay the whole 4 MB. Before,
; MemorySize was the whole 4 MB: once the board memory filled up, a bitmap landed
; on the scratch areas and every BlitTemplate (text) wrote its 1-bit template
; into it, and the software pointer saved and restored the screen under it into
; the bitmap at the top - lasting garbage in windows, menus and pictures.
P96_SIZE    EQU TMPL_OFF

; struct Template (Picasso96)
T_Memory      EQU 0
T_BytesPerRow EQU 4
T_XOffset     EQU 6
T_DrawMode    EQU 7
T_FgPen       EQU 8
T_BgPen       EQU 12

; struct RenderInfo (Picasso96)
RI_Memory      EQU 0
RI_BytesPerRow EQU 4
RI_RGBFormat   EQU 8

; B80100:B80101 :  8:0 : ADDR[24:16]
; B80102:B80103 : 15:0 : ADDR[15:0]
; B80104:B80105 : 5:0  : FORMAT[5:0]
; B80106:B80107 :    0 : ENABLE
; B80108:B80109 : 11:0 : HSIZE
; B8010A:B8010B : 11:0 : VSIZE
; B8010C:B8010D : 13:0 : STRIDE
; B8010E:B8010F :  7:0 : ID = 50 / VERSION = 01

; B80400..B807FF CLUT : 256 * 32bits 00 / RR / GG / BB

REG_ADDRESS EQU 0
REG_FORMAT  EQU 4
REG_ENABLE  EQU 6
REG_HSIZE   EQU 8
REG_VSIZE   EQU 10
REG_STRIDE  EQU 12
REG_ID      EQU 14
REG_PALETTE EQU $300

;------------------------------------------------------------------------------
ProgStart:
;------------------------------------------------------------------------------

        moveq   #-1,d0
        rts

        IFD     debug
        bra.b   _bugprintf_end
bugprintf:
        movem.l d0-d1/a0-a3/a6,-(sp)
        move.l  $4.w,a6
        move.l  28(sp),a0
        lea     32(sp),a1
        lea     .putch(pc),a2
        move.l  a6,a3
        jsr     beacon
        jsr     -522(a6)                ; _LVORawDoFmt

.skip   move.l  28(sp),a0
.end:   move.b  (a0)+,d0
        bne.b   .end
        move.l  a0,d0
        addq.l  #1,d0
        and.l   #$fffffffe,d0
        move.l  d0,28(sp)
        movem.l (sp)+,d0-d1/a0-a3/a6
        rts

.putch: move.l	a6,-(sp)
        move.l  a3,a6
        jmp     -516(a6)                ; _LVORawPutChar (execPrivate9)
        move.l	(sp)+,a6
_bugprintf_end:
        rts
        ENDC

;------------------------------------------------------------------------------
RomTag:
;------------------------------------------------------------------------------

        dc.w    RTC_MATCHWORD
        dc.l    RomTag
        dc.l    ProgEnd
        dc.b    RTF_AUTOINIT    ;RT_FLAGS
        dc.b    1               ;RT_VERSION
        dc.b    NT_LIBRARY      ;RT_TYPE
        dc.b    0               ;RT_PRI
        dc.l    MinimigCard
        dc.l    IDString
        dc.l    InitTable
CardName:
        ;dc.b    'MiSTer',0
        dc.b    'Megamiga',0
MinimigCard:
        ;dc.b    'MiSTer.card',0,0
        dc.b    'Megamiga.card',0,0
        dc.b    '$VER: '
IDString:
        ;dc.b    'MiSTer.card 0.1 (19.Oct.2020)',0
        dc.b    'Megamiga.card 0.6 (11.10.2026)',0
        dc.b    0
expansionLibName:
        dc.b    'expansion.library',0
intuitionLibName:
        dc.b    'intuition.library',0
        cnop    0,4

InitTable:
        dc.l    CARD_SIZEOF     ;DataSize
        dc.l    FuncTable       ;FunctionTable
        dc.l    DataTable       ;DataTable
        dc.l    InitRoutine
FuncTable:
        dc.l    Open
        dc.l    Close
        dc.l    Expunge
        dc.l    ExtFunc
        dc.l    FindCard
        dc.l    InitCard
        dc.l    -1
DataTable:
        INITBYTE        LN_TYPE,NT_LIBRARY
        INITBYTE        LN_PRI,206
        INITLONG        LN_NAME,MinimigCard
        INITBYTE        LIB_FLAGS,LIBF_SUMUSED|LIBF_CHANGED
        INITWORD        LIB_VERSION,1
        INITWORD        LIB_REVISION,0
        INITLONG        LIB_IDSTRING,IDString
        INITLONG        CARD_NAME,CardName
        dc.w            0,0

;------------------------------------------------------------------------------
InitRoutine:
;------------------------------------------------------------------------------

;       BUG "Minimig.card InitRoutine()"

        movem.l a5,-(sp)
        movea.l d0,a5
        move.l  a6,CARD_EXECBASE(a5)
        move.l  a0,CARD_SEGMENTLIST(a5)
        lea     expansionLibName(pc),a1
        moveq   #0,d0
        jsr     _LVOOpenLibrary(a6)

        move.l  d0,CARD_EXPANSIONBASE(a5)
        beq.s   .fail

        lea     intuitionLibName(pc),a1
        moveq   #0,d0
        jsr     _LVOOpenLibrary(a6)
        move.l  d0,CARD_INTUITIONBASE(a5)
        bne.s   .exit

.fail
        movem.l d7/a5/a6,-(sp)
        move.l  #(AT_Recovery|AG_OpenLib|AO_ExpansionLib),d7
        movea.l $4.w,a6
        jsr     _LVOAlert(a6)

        movem.l (sp)+,d7/a5/a6
.exit:
        move.l  a5,d0
        movem.l (sp)+,a5
        rts

;------------------------------------------------------------------------------
Open:
;------------------------------------------------------------------------------

        addq.w  #1,LIB_OPENCNT(a6)
        bclr    #3,CARD_FLAGS(a6)

        IFD blitterhistory
        move.l  a0,-(sp)
        lea     $80000,a0
        moveq.l #16,d0
.fill:
        clr.l   (a0)+
        dbra    d0,.fill

        move.l  (sp)+,a0
        ENDC

        move.l  a6,d0
        rts

;------------------------------------------------------------------------------
Close:
;------------------------------------------------------------------------------

        moveq   #0,d0
        subq.w  #1,LIB_OPENCNT(a6)
        bne.b   .exit

        btst    #3,CARD_FLAGS(a6)
        beq.b   .exit

        bsr.b   Expunge

.exit:
        rts

;------------------------------------------------------------------------------
Expunge:
;------------------------------------------------------------------------------

        movem.l d2/a5/a6,-(sp)
        movea.l a6,a5
        movea.l CARD_EXECBASE(a5),a6
        tst.w   LIB_OPENCNT(a5)
        beq.b   .remove

        bset    #3,CARD_FLAGS(a5)
        moveq   #0,d0
        bra.b   .exit

.remove:
        move.l  CARD_SEGMENTLIST(a5),d2
        movea.l a5,a1
        jsr     _LVORemove(a6)

        movea.l CARD_EXPANSIONBASE(a5),a1
        jsr     _LVOCloseLibrary(a6)

        moveq   #0,d0
        movea.l a5,a1
        move.w  LIB_NEGSIZE(a5),d0
        suba.l  d0,a1
        add.w   LIB_POSSIZE(a5),d0
        jsr     _LVOFreeMem(a6)

        move.l  d2,d0
.exit:
        movem.l (sp)+,d2/a5/a6
        rts

;------------------------------------------------------------------------------
ExtFunc:
;------------------------------------------------------------------------------

        moveq   #0,d0
        rts

;------------------------------------------------------------------------------
FindCard:
;------------------------------------------------------------------------------
;  BOOL FindCard(struct BoardInfo *bi)
;

;  FindCard is called in the first stage of the board initialisation and
;  configuration and is used to look if there is a free and unconfigured
;  board of the type the driver is capable of managing. If it finds one,
;  it immediately reserves it for use by Picasso96, usually by clearing
;  the CDB_CONFIGME bit in the flags field of the ConfigDev struct of
;  this expansion card. But this is only a common example, a driver can
;  do whatever it wants to mark this card as used by the driver. This
;  mechanism is intended to ensure that a board is only configured and
;  used by one driver. FindBoard also usually fills some fields of the
;  BoardInfo struct supplied by the caller, the rtg.library, for example
;  the MemoryBase, MemorySize and RegisterBase fields.

;        move.l  #MEMORY_SIZE  ,PSSO_BoardInfo_MemorySize(a0)
;        move.l  #REGISTER_BASE,PSSO_BoardInfo_RegisterBase(a0)
;        move.l  #MEMORY_BASE  ,PSSO_BoardInfo_MemoryBase(a0)
;        
;        moveq   #-1,d0
;        rts
; Megamiga: the autoconfig board if there is one, else the fixed addresses
        movem.l d2-d3/a2/a6,-(sp)
        movea.l a0,a2
        move.l  #REGISTER_BASE,d2
        move.l  #MEMORY_BASE,d3
        movea.l $4.w,a6
        lea     expansionLibName(pc),a1
        moveq   #0,d0
        jsr     _LVOOpenLibrary(a6)
        tst.l   d0
        beq.s   .set
        movea.l d0,a6
        suba.l  a0,a0
        move.l  #BOARD_MANUF,d0
        moveq   #BOARD_PROD,d1
        jsr     _LVOFindConfigDev(a6)
        tst.l   d0
        beq.s   .fixed
        movea.l d0,a0
        bclr    #1,14(a0)               ; cd_Flags: CDB_CONFIGME - the board is ours
        move.l  32(a0),d3               ; cd_BoardAddr: the board memory
        move.l  d3,d2
        add.l   #BOARD_REGS,d2          ; the registers
        bra.s   .close
; Megamiga 0.7: no board - the fixed addresses only if the card answers there: with the
; profile's Graphics Card switched off (and on a 68000) its ID register reads 0, and
; FindCard says "no card", so Picasso96 offers no RTG screenmodes.
.fixed: movea.l d2,a0
        cmpi.w  #$4d01,$e(a0)           ; ID / VERSION ($B8010E)
        beq.s   .close
        moveq   #0,d3                   ; no card
.close: movea.l a6,a1
        movea.l $4.w,a6
        jsr     _LVOCloseLibrary(a6)
        tst.l   d3
        bne.s   .set
        movem.l (sp)+,d2-d3/a2/a6
        moveq   #0,d0                   ; FALSE: no card
        rts
;.set:  move.l  #MEMORY_SIZE,PSSO_BoardInfo_MemorySize(a2)
.set:   move.l  #P96_SIZE,PSSO_BoardInfo_MemorySize(a2)   ; (not the scratch areas)
        move.l  d2,PSSO_BoardInfo_RegisterBase(a2)
        move.l  d3,PSSO_BoardInfo_MemoryBase(a2)
        lea     MemBase(pc),a0
        move.l  d3,(a0)+                ; MemBase
        add.l   #MEMORY_SIZE,d3
        move.l  d3,(a0)+                ; MemEnd
        add.l   #BLT_BASE-REGISTER_BASE,d2
        move.l  d2,(a0)                 ; BltBase
        movem.l (sp)+,d2-d3/a2/a6
        moveq   #-1,d0
        rts

MemBase:
        dc.l    MEMORY_BASE             ; the board memory
MemEnd:
        dc.l    MEMORY_BASE+MEMORY_SIZE
BltBase:
        dc.l    BLT_BASE                ; the blitter registers

;------------------------------------------------------------------------------
InitCard:
;------------------------------------------------------------------------------
;  a0:  struct BoardInfo

        movem.l a2/a5/a6,-(sp)
        movea.l a0,a2

        lea     CardName(pc),a1
        move.l  a1,PSSO_BoardInfo_BoardName(a2)
        move.l  #10,PSSO_BoardInfo_BoardType(a2)
        move.l  #0,PSSO_BoardInfo_GraphicsControllerType(a2)
        move.l  #0,PSSO_BoardInfo_PaletteChipType(a2)

        ori.w   #2,PSSO_BoardInfo_RGBFormats(a2)   ; CLUT
        ori.w   #8,PSSO_BoardInfo_RGBFormats(a2)   ; RGBFB_B8G8R8
        ori.w   #16,PSSO_BoardInfo_RGBFormats(a2)  ; RGBFB_R5G6B5PC 
        ori.w   #256,PSSO_BoardInfo_RGBFormats(a2) ; RGBFB_R8G8B8A8
        
        move.w  #8,PSSO_BoardInfo_BitsPerCannon(a2)
        ;move.l  #MEMORY_SIZE-$40000,PSSO_BoardInfo_MemorySpaceSize(a2)
        move.l  #MEMORY_SIZE,PSSO_BoardInfo_MemorySpaceSize(a2)   ; the whole board
        move.l  PSSO_BoardInfo_MemoryBase(a2),d0
        move.l  d0,PSSO_BoardInfo_MemorySpaceBase(a2)
        addi.l  #MEMORY_SIZE-$4000,d0
        move.l  d0,PSSO_BoardInfo_MouseSaveBuffer(a2)
        
        ori.l   #(1<<20),PSSO_BoardInfo_Flags(a2)       ; BIF_INDISPLAYCHAIN
        ;ori.l   #(1<<1),PSSO_BoardInfo_Flags(a2)        ; BIF_NOMEMORYMODEMIX

        lea     SetSwitch(pc),a1
        move.l  a1,PSSO_BoardInfo_SetSwitch(a2)
        lea     SetDAC(pc),a1
        move.l  a1,PSSO_BoardInfo_SetDAC(a2)
        lea     SetGC(pc),a1
        move.l  a1,PSSO_BoardInfo_SetGC(a2)
        lea     SetPanning(pc),a1
        move.l  a1,PSSO_BoardInfo_SetPanning(a2)
        lea     CalculateBytesPerRow(pc),a1
        move.l  a1,PSSO_BoardInfo_CalculateBytesPerRow(a2)
        lea     CalculateMemory(pc),a1
        move.l  a1,PSSO_BoardInfo_CalculateMemory(a2)
        lea     GetCompatibleFormats(pc),a1
        move.l  a1,PSSO_BoardInfo_GetCompatibleFormats(a2)
        lea     SetColorArray(pc),a1
        move.l  a1,PSSO_BoardInfo_SetColorArray(a2)
        lea     SetDPMSLevel(pc),a1
        move.l  a1,PSSO_BoardInfo_SetDPMSLevel(a2)
        lea     SetDisplay(pc),a1
        move.l  a1,PSSO_BoardInfo_SetDisplay(a2)
        lea     SetMemoryMode(pc),a1
        move.l  a1,PSSO_BoardInfo_SetMemoryMode(a2)
        lea     SetWriteMask(pc),a1
        move.l  a1,PSSO_BoardInfo_SetWriteMask(a2)
        lea     SetReadPlane(pc),a1
        move.l  a1,PSSO_BoardInfo_SetReadPlane(a2)
        lea     SetClearMask(pc),a1
        move.l  a1,PSSO_BoardInfo_SetClearMask(a2)
        lea     WaitVerticalSync(pc),a1
        move.l  a1,PSSO_BoardInfo_WaitVerticalSync(a2)
;       lea     (Reserved5,pc),a1
;       move.l  a1,(PSSO_BoardInfo_Reserved5,a2)
        lea     SetClock(pc),a1
        move.l  a1,PSSO_BoardInfo_SetClock(a2)
        lea     ResolvePixelClock(pc),a1
        move.l  a1,PSSO_BoardInfo_ResolvePixelClock(a2)
        lea     GetPixelClock(pc),a1
        move.l  a1,PSSO_BoardInfo_GetPixelClock(a2)

;        lea     AllocCardMem(pc),a1
;        move.l  a1,PSSO_BoardInfo_AllocCardMem(a2)
;        lea     FreeCardMem(pc),a1
;        move.l  a1,PSSO_BoardInfo_FreeCardMem(a2)

        move.l  #113440000,PSSO_BoardInfo_MemoryClock(a2)

        move.l  #1,(PSSO_BoardInfo_PixelClockCount+0,a2)
        move.l  #1,(PSSO_BoardInfo_PixelClockCount+4,a2)
        move.l  #1,(PSSO_BoardInfo_PixelClockCount+8,a2)
        move.l  #1,(PSSO_BoardInfo_PixelClockCount+12,a2)
        move.l  #1,(PSSO_BoardInfo_PixelClockCount+16,a2)
;- Planar
;- Chunky
;- HiColor
;- Truecolor
;- Truecolor + Alpha

        move.w  #4095,(PSSO_BoardInfo_MaxHorValue+0,a2)
        move.w  #4095,(PSSO_BoardInfo_MaxVerValue+0,a2)
        move.w  #4095,(PSSO_BoardInfo_MaxHorValue+2,a2)
        move.w  #4095,(PSSO_BoardInfo_MaxVerValue+2,a2)
        move.w  #4095,(PSSO_BoardInfo_MaxHorValue+4,a2)
        move.w  #4095,(PSSO_BoardInfo_MaxVerValue+4,a2)
        move.w  #4095,(PSSO_BoardInfo_MaxHorValue+6,a2)
        move.w  #4095,(PSSO_BoardInfo_MaxVerValue+6,a2)
        move.w  #4095,(PSSO_BoardInfo_MaxHorValue+8,a2)
        move.w  #4095,(PSSO_BoardInfo_MaxVerValue+8,a2)

        move.w  #2048,(PSSO_BoardInfo_MaxHorResolution+0,a2)
        move.w  #2048,(PSSO_BoardInfo_MaxVerResolution+0,a2)
        move.w  #2048,(PSSO_BoardInfo_MaxHorResolution+2,a2)
        move.w  #2048,(PSSO_BoardInfo_MaxVerResolution+2,a2)
        move.w  #2048,(PSSO_BoardInfo_MaxHorResolution+4,a2)
        move.w  #2048,(PSSO_BoardInfo_MaxVerResolution+4,a2)
        move.w  #2048,(PSSO_BoardInfo_MaxHorResolution+6,a2)
        move.w  #2048,(PSSO_BoardInfo_MaxVerResolution+6,a2)
        move.w  #2048,(PSSO_BoardInfo_MaxHorResolution+8,a2)
        move.w  #2048,(PSSO_BoardInfo_MaxVerResolution+8,a2)

;        lea     PSSO_BoardInfo_HardInterrupt(a2),a1
;        lea     VBL_ISR(pc),a0
;        move.l  a0,IS_CODE(a1)
;        moveq   #INTB_VERTB,d0
;        move.l  $4,a6
;        jsr     _LVOAddIntServer(a6)

;       FIXME - disable vblank interrupt for now.
;       ori.l   #(1<<4),PSSO_BoardInfo_Flags(a2)        ; BIF_VBLANKINTERRUPT
;       lea     SetInterrupt(pc),a1
;       move.l  a1,PSSO_BoardInfo_SetInterrupt(a2)

        IFD     HasBlitter
        ori.l   #(1<<15),PSSO_BoardInfo_Flags(a2)       ; BIF_BLITTER
        lea     FillRect(pc),a1
        move.l  a1,PSSO_BoardInfo_FillRect(a2)
        lea     BlitRectNoMaskComplete(pc),a1
        move.l  a1,PSSO_BoardInfo_BlitRectNoMaskComplete(a2)
        lea     BlitRect(pc),a1
        move.l  a1,PSSO_BoardInfo_BlitRect(a2)
        lea     WaitBlitter(pc),a1
        move.l  a1,PSSO_BoardInfo_WaitBlitter(a2)
        lea     BlitTemplate(pc),a1
        move.l  a1,PSSO_BoardInfo_BlitTemplate(a2)
        ENDC

        IFD     HasSprite
        ori.l   #(1<<0),PSSO_BoardInfo_Flags(a2)        ; BIF_HARDWARESPRITE
        lea     SetSprite(pc),a1
        move.l  a1,PSSO_BoardInfo_SetSprite(a2)
        lea     SetSpritePosition(pc),a1
        move.l  a1,PSSO_BoardInfo_SetSpritePosition(a2)
        lea     SetSpriteImage(pc),a1
        move.l  a1,PSSO_BoardInfo_SetSpriteImage(a2)
        lea     SetSpriteColor(pc),a1
        move.l  a1,PSSO_BoardInfo_SetSpriteColor(a2)
        ENDC

        ori.l   #(1<<3),PSSO_BoardInfo_Flags(a2)        ; BIF_CACHEMODECHANGE
        move.l  PSSO_BoardInfo_MemoryBase(a2),(PSSO_BoardInfo_MemorySpaceBase,a2)
        ;move.l  PSSO_BoardInfo_MemorySize(a2),(PSSO_BoardInfo_MemorySpaceSize,a2)
        move.l  #MEMORY_SIZE,(PSSO_BoardInfo_MemorySpaceSize,a2)   ; (MemorySize is less now)

        movea.l PSSO_BoardInfo_RegisterBase(a2),a0

        moveq   #-1,d0
.exit:
        movem.l (sp)+,a2/a5/a6
        rts

;------------------------------------------------------------------------------
SetSwitch:
;------------------------------------------------------------------------------
;  a0:  struct BoardInfo
;  d0.w:                BOOL state
;  this function should set a board switch to let the Amiga signal pass
;  through when supplied with a 0 in d0 and to show the board signal if
;  a 1 is passed in d0. You should remember the current state of the
;  switch to avoid unneeded switching. If your board has no switch, then
;  simply supply a function that does nothing except a RTS.
;
;  NOTE: Return the opposite of the switch-state. BDK

        move.w  PSSO_BoardInfo_MoniSwitch(a0),d1
        andi.w  #$FFFE,d1
        tst.b   d0
        beq.b   .off

        ori.w   #$0001,d1
.off:
        move.w  PSSO_BoardInfo_MoniSwitch(a0),d0
        cmp.w   d0,d1
        beq.b   .done

        move.w  d1,PSSO_BoardInfo_MoniSwitch(a0)

        andi.l  #$1,d1
        movea.l PSSO_BoardInfo_RegisterBase(a0),a0
        move.w  d1,REG_ENABLE(a0)
        BUG     "RTG:DisplaySwitch = %lx",d1
.done:
    ;   bsr.w   SetInterrupt
        andi.w  #$0001,d0
        rts

;------------------------------------------------------------------------------
SetDAC:
;------------------------------------------------------------------------------
;  a0: struct BoardInfo
;  d7: RGBFTYPE RGBFormat
;  This function is called whenever the RGB format of the display changes,
;  e.g. from chunky to TrueColor. Usually, all you have to do is to set
;  the RAMDAC of your board accordingly.

        movea.l PSSO_BoardInfo_RegisterBase(a0),a0
        move.w  .setdac_Format(pc,d7.l*2),d0
        move.w  d0,REG_FORMAT(a0)
        BUG     "RTG:DisplayFormat = %lx",d0
        rts

;  [2:0] : 011=8bpp(palette) 100=16bpp 101=24bpp 110=32bpp
;  [3]   : 0=16bits 565 1=16bits 1555
;  [4]   : 0=RGB  1=BGR (for 16/24/32 modes)
;  [5]   : Swap Bytes

.setdac_Format:
        dc.w    3          ;  1    RGBFB_NONE      planar mode (the name is historical)
        dc.w    3      +32 ;+ 2    RGBFB_CLUT      palette mode, set colors when opening screen using tags or use SetRGB32/LoadRGB32(...)
        dc.w    5          ;  4    RGBFB_R8G8B8    TrueColor RGB (8 bit each)
        dc.w    5   +16+32 ;+ 8    RGBFB_B8G8R8    TrueColor BGR (8 bit each)
        dc.w    4   +16+32 ;+ 16   RGBFB_R5G6B5PC  HiColor16 (5 bit R, 6 bit G, 5 bit B), format: gggbbbbbrrrrrggg
        dc.w    4 +8       ;  32   RGBFB_R5G5B5PC  HiColor15 (5 bit each), format: gggbbbbb0rrrrrgg
        dc.w    6          ;  64   RGBFB_A8R8G8B8  4 Byte TrueColor ARGB (A unused alpha channel)
        dc.w    6   +16    ;  128  RGBFB_A8B8G8R8  4 Byte TrueColor ABGR (A unused alpha channel)
        dc.w    6      +32 ;+ 256  RGBFB_R8G8B8A8  4 Byte TrueColor RGBA (A unused alpha channel)
        dc.w    6   +16    ;  512  RGBFB_B8G8R8A8  4 Byte TrueColor BGRA (A unused alpha channel)
        dc.w    4          ;  1024 RGBFB_R5G6B5    HiColor16 (5 bit R, 6 bit G, 5 bit B), format: rrrrrggggggbbbbb
        dc.w    4 +8       ;  2048 RGBFB_R5G5B5    HiColor15 (5 bit each), format: 0rrrrrgggggbbbbb
        dc.w    4          ;  4096 RGBFB_B5G6R5PC  HiColor16 (5 bit R, 6 bit G, 5 bit B), format: gggrrrrrbbbbbggg
        dc.w    4 +8+16    ;  8192 RGBFB_B5G5R5PC  HiColor15 (5 bit each), format: gggrrrrr0bbbbbbgg
        
;------------------------------------------------------------------------------
SetGC:
;------------------------------------------------------------------------------
;  a0: struct BoardInfo
;  a1: struct ModeInfo
;  d0: BOOL Border
;  This function is called whenever another ModeInfo has to be set. This
;  function simply sets up the CRTC and TS registers to generate the
;  timing used for that screen mode. You should not set the DAC, clocks
;  or linear start adress. They will be set when appropriate by their
;  own functions.

; For MiSTer, just set image size

        move.l  a1,PSSO_BoardInfo_ModeInfo(a0)
        movea.l PSSO_BoardInfo_RegisterBase(a0),a0

        move.w  PSSO_ModeInfo_Width(a1),d0
        moveq   #0,d1
        move.b  PSSO_ModeInfo_Depth(a1),d1
        addq.w  #7,d1
        lsr.w   #3,d1
        mulu.w  d1,d0
        move.w  d0,REG_STRIDE(a0)
        BUG     "RTG:BytesPerLine = %lx",d0
        
        move.w  PSSO_ModeInfo_Width(a1),d0
        move.w  d0,REG_HSIZE(a0)
        BUG     "RTG:HSIZE = %lx",d0
        
        move.w  PSSO_ModeInfo_Height(a1),d0
        move.w  d0,REG_VSIZE(a0)
        BUG     "RTG:VSIZE = %lx",d0
                
        rts

;------------------------------------------------------------------------------
SetPanning:
;------------------------------------------------------------------------------
;  a0: struct BoardInfo
;  a1: UBYTE* Memory
;  d0: WORD Width
;  d1: WORD XOffset
;  d2: WORD YOffset
;  d7: RGBFTYPE RGBFormat
;  This function sets the view origin of a display which might also be
;  overscanned. In register a1 you get the start address of the screen
;  bitmap on the Amiga side. You will have to subtract the starting
;  address of the board memory from that value to get the memory start
;  offset within the board. Then you get the offset in pixels of the
;  left upper edge of the visible part of an overscanned display. From
;  these values you will have to calculate the LinearStartingAddress
;  fields of the CRTC registers.

        movea.l PSSO_BoardInfo_RegisterBase(a0),a0
        move.l  a1,d0
        ;sub.l   #MEMORY_BASE,d0
        lea     MemBase(pc),a1          ; Megamiga: the board's address
        sub.l   (a1),d0
        add.l   #FB_BASE,d0
        BUG     "RTG:ADDRESS = %lx",d0
        move.l  d0,REG_ADDRESS(a0)
        rts
        
;------------------------------------------------------------------------------
CalculateBytesPerRow:
;------------------------------------------------------------------------------
;  a0:  struct BoardInfo
;  d0:  uae_u16 Width
;  d7:  RGBFTYPE RGBFormat
;  This function calculates the amount of bytes needed for a line of
;  "Width" pixels in the given RGBFormat.

        cmpi.l  #16,d7
        bcc.b   .exit

        move.w  .base(pc,d7.l*2),d1
        jmp     .base(pc,d1.w)

.base:
        dc.w    .pp_1Bit-.base
        dc.w    .pp_1Byte-.base
        dc.w    .pp_3Bytes-.base
        dc.w    .pp_3Bytes-.base
        dc.w    .pp_2Bytes-.base
        dc.w    .pp_2Bytes-.base
        dc.w    .pp_4Bytes-.base
        dc.w    .pp_4Bytes-.base
        dc.w    .pp_4Bytes-.base
        dc.w    .pp_4Bytes-.base
        dc.w    .pp_2Bytes-.base
        dc.w    .pp_2Bytes-.base
        dc.w    .pp_2Bytes-.base
        dc.w    .pp_2Bytes-.base
        dc.w    .pp_2Bytes-.base
        dc.w    .pp_1Byte-.base

.pp_4Bytes:
        add.w   d0,d0
.pp_2Bytes:
        add.w   d0,d0
        bra.b   .exit

.pp_3Bytes:
        move.w  d0,d1
        add.w   d0,d1
        add.w   d1,d0
        bra.b   .exit

.pp_1Bit:
        lsr.w   #3,d0

.pp_1Byte:

.exit:
        rts

;------------------------------------------------------------------------------
CalculateMemory:
;------------------------------------------------------------------------------

        move.l  a1,d0
        rts

;------------------------------------------------------------------------------
SetColorArray:
;------------------------------------------------------------------------------
;  a0: struct BoardInfo
;  d0.w: startindex
;  d1.w: count
;  when this function is called, your driver has to fetch "count" color
;  values starting at "startindex" from the CLUT field of the BoardInfo
;  structure and write them to the hardware. The color values are always
;  between 0 and 255 for each component regardless of the number of bits
;  per cannon your board has. So you might have to shift the colors
;  before writing them to the hardware.

;       BUG     "SetColorArray ( %ld / %ld )",d0,d1

        lea     PSSO_BoardInfo_CLUT(a0),a1
        movea.l PSSO_BoardInfo_RegisterBase(a0),a0

        lea     (a1,d0.w),a1
        lea     (a1,d0.w*2),a1
        adda.l  #REG_PALETTE,a0
        lea     (a0,d0.w*4),a0

        bra.b   .sla_loop_end

.sla_loop:
        moveq   #0,d0
        move.b  (a1)+,d0
        lsl.w   #8,d0
        move.b  (a1)+,d0
        lsl.l   #8,d0
        move.b  (a1)+,d0

        move.l  d0,(a0)+
.sla_loop_end
        dbra    d1,.sla_loop

        rts

;------------------------------------------------------------------------------
SetDPMSLevel:
;------------------------------------------------------------------------------

        rts

;------------------------------------------------------------------------------
SetDisplay:
;------------------------------------------------------------------------------
;  a0:  struct BoardInfo
;  d0:  BOOL state
;  This function enables and disables the video display.
;
;  NOTE: return the opposite of the state

        BUG "SetDisplay %ld",d0
        not.b   d0
        andi.w  #1,d0
        rts

;------------------------------------------------------------------------------
SetMemoryMode:
;------------------------------------------------------------------------------

        rts

;------------------------------------------------------------------------------
SetWriteMask:
;------------------------------------------------------------------------------

        rts

;------------------------------------------------------------------------------
SetReadPlane:
;------------------------------------------------------------------------------

        rts

;------------------------------------------------------------------------------
SetClearMask:
;------------------------------------------------------------------------------

        move.b  d0,PSSO_BoardInfo_ClearMask(a0)
        rts

;------------------------------------------------------------------------------
WaitVerticalSync:
;------------------------------------------------------------------------------
;  a0:  struct BoardInfo
;  This function waits for the next horizontal retrace.
        BUG     "WaitVerticalSync"

; On minimig can simply use VPOSR for this

.wait_done:
        rts

;------------------------------------------------------------------------------
Reserved5:
;------------------------------------------------------------------------------
;       BUG     "Reserved5"

;       movea.l PSSO_BoardInfo_RegisterBase(a0),a0
;       btst.b  #7,VDE_DisplayStatus(a0)        ;Vertical retrace
;       sne     d0
;       extb.l  d0
        rts

;------------------------------------------------------------------------------
SetClock:
;------------------------------------------------------------------------------

;       MiSTer framebuffer : Not used
        rts

;------------------------------------------------------------------------------
ResolvePixelClock:
;------------------------------------------------------------------------------
; ARGS:
;       d0 - requested pixel clock frequency
; RESULT:
;       d0 - pixel clock index

;       MiSTer framebuffer : Not used

        move.l  #100000000,PSSO_ModeInfo_PixelClock(a1)
        moveq   #1,d0
        rts

;------------------------------------------------------------------------------
GetPixelClock:
;------------------------------------------------------------------------------
        move.l  #100000000,d0
        rts

;------------------------------------------------------------------------------
SetInterrupt:
;------------------------------------------------------------------------------

;       bchg.b  #1,$bfe001

;       movea.l PSSO_BoardInfo_RegisterBase(a0),a1
;       tst.b   d0
;       beq.b   .disable

;       move.w  VDE_InterruptEnable(a1),d0
;       bne.b   .done

;       move.w  #$0001,VDE_InterruptEnable(a1)
;       BUG     "VDE_InterruptEnable = $0001"

.done:  rts

;.disable:
;       move.w  VDE_InterruptEnable(a1),d0
;       beq.b   .done

;       move.w  #$0000,VDE_InterruptEnable(a1)
;       BUG     "VDE_InterruptEnable = $0000"
;       bra.b   .done

;------------------------------------------------------------------------------
VBL_ISR:
;------------------------------------------------------------------------------

        moveq   #0,d0
        rts

;------------------------------------------------------------------------------
GetCompatibleFormats:
;------------------------------------------------------------------------------

        moveq   #-1,d0
        rts

        IFD     HasBlitter
;------------------------------------------------------------------------------
; Megamiga: the blitter. Every routine first waits until the previous command
; is done (the registers are only free then), sets the registers and starts
; the command without waiting for its end: Picasso96 calls WaitBlitter before
; the CPU touches the board memory. Whatever the engine cannot do goes to the
; routine Picasso96 put into the matching ...Default field, with all
; registers as they came in.
;------------------------------------------------------------------------------

;------------------------------------------------------------------------------
WaitBlitter:
;------------------------------------------------------------------------------
;  void WaitBlitter(struct BoardInfo *bi)

        lea     BltBase(pc),a1
        movea.l (a1),a1
.wait:  btst    #0,BLT_CMD+1(a1)
        bne.s   .wait
        rts

; bytes per pixel by RGBFTYPE (0 = not handled here)
BppTable:
        dc.b    0,1,3,3,2,2,4,4,4,4,2,2,2,2,0,0
        even

;------------------------------------------------------------------------------
FillRect:
;------------------------------------------------------------------------------
;  void FillRect(struct BoardInfo *bi, struct RenderInfo *ri, WORD x, WORD y,
;                WORD w, WORD h, ULONG pen, UBYTE mask, RGBFTYPE format)
;  a0 bi, a1 ri, d0 x, d1 y, d2 w, d3 h, d4 pen, d5 mask, d7 format

        movem.l d0-d7/a2-a3,-(sp)
        cmp.l   #16,d7
        bhs     .default
        moveq   #0,d6
        move.b  BppTable(pc,d7.l),d6    ; d6: bytes per pixel
        beq     .default
        cmp.w   #3,d6                   ; 24 bit: no 3-byte pattern
        beq     .default
        move.w  #$ff,d7                 ; d7: the plane mask (CLUT only)
        cmp.w   #1,d6
        bne.s   .nomask
        move.b  d5,d7
        beq     .done                   ; no plane at all: nothing changes
.nomask:
        move.l  RI_Memory(a1),a2
        lea     MemBase(pc),a3          ; a3: MemBase, MemEnd, BltBase
        cmp.l   (a3),a2
        blo     .default
        cmp.l   4(a3),a2
        bhs     .default
        ext.l   d0
        ext.l   d1
        ext.l   d2
        ext.l   d3
        tst.l   d2
        ble     .done
        tst.l   d3
        ble     .done
        mulu.w  d6,d2                   ; d2: bytes per line
        cmp.l   #BLT_MAXW,d2
        bhi     .default
        mulu.w  d6,d0                   ; x in bytes
        add.l   d0,a2
        move.w  RI_BytesPerRow(a1),d5   ; (the mask is not needed any more)
        mulu.w  d5,d1
        add.l   d1,a2                   ; a2: first byte
        cmp.w   #1,d6                   ; the pen into the first pattern bytes
        bne.s   .p2
        lsl.l   #8,d4
        lsl.l   #8,d4
        lsl.l   #8,d4
        bra.s   .p4
.p2:    cmp.w   #2,d6
        bne.s   .p4
        swap    d4
        clr.w   d4
.p4:    movea.l 8(a3),a3                ; a3: the blitter
.wait:  btst    #0,BLT_CMD+1(a3)
        bne.s   .wait
        move.l  a2,BLT_DST(a3)
        move.w  d5,BLT_DSTRIDE(a3)
        move.w  d2,BLT_WIDTH(a3)
        move.w  d3,BLT_HEIGHT(a3)
        move.l  d4,BLT_PAT(a3)
        move.w  d6,BLT_BPP(a3)
        move.w  d7,BLT_MASK(a3)
        move.w  #1,BLT_CMD(a3)
.done:  movem.l (sp)+,d0-d7/a2-a3
        rts
.default:
        movem.l (sp)+,d0-d7/a2-a3
        move.l  PSSO_BoardInfo_FillRectDefault(a0),-(sp)
        rts

;------------------------------------------------------------------------------
BlitRect:
;------------------------------------------------------------------------------
;  void BlitRect(struct BoardInfo *bi, struct RenderInfo *ri, WORD sx, WORD sy,
;                WORD dx, WORD dy, WORD w, WORD h, UBYTE mask, RGBFTYPE format)
;  a0 bi, a1 ri, d0 sx, d1 sy, d2 dx, d3 dy, d4 w, d5 h, d6 mask, d7 format

        movem.l d0-d7/a1-a3,-(sp)
        cmp.l   #16,d7
        bhs     .default
        and.w   #$ff,d6
        cmp.l   #1,d7                   ; the plane mask counts in CLUT only
        beq.s   .clut
        move.w  #$ff,d6
.clut:  tst.w   d6
        beq.s   .none                   ; no plane at all: nothing changes
        move.l  a1,a2                   ; source and destination: one bitmap
        move.l  a1,a3
        bsr     CopyRect
        tst.l   d0
        bne     .default
.none:  movem.l (sp)+,d0-d7/a1-a3
        rts
.default:
        movem.l (sp)+,d0-d7/a1-a3
        move.l  PSSO_BoardInfo_BlitRectDefault(a0),-(sp)
        rts

;------------------------------------------------------------------------------
BlitRectNoMaskComplete:
;------------------------------------------------------------------------------
;  void BlitRectNoMaskComplete(struct BoardInfo *bi, struct RenderInfo *sri,
;                struct RenderInfo *dri, WORD sx, WORD sy, WORD dx, WORD dy,
;                WORD w, WORD h, UBYTE opcode, RGBFTYPE format)
;  a0 bi, a1 sri, a2 dri, d0 sx, d1 sy, d2 dx, d3 dy, d4 w, d5 h, d6 opcode,
;  d7 format

        movem.l d0-d7/a1-a3,-(sp)
        cmp.b   #$0c,d6                 ; only the plain copy (minterm SRC)
        bne     .default
        cmp.l   #16,d7
        bhs     .default
        move.l  a2,a3                   ; a3: destination
        move.l  a1,a2                   ; a2: source
        move.w  #$ff,d6                 ; no plane mask
        bsr     CopyRect
        tst.l   d0
        bne     .default
        movem.l (sp)+,d0-d7/a1-a3
        rts
.default:
        movem.l (sp)+,d0-d7/a1-a3
        move.l  PSSO_BoardInfo_BlitRectNoMaskCompleteDefault(a0),-(sp)
        rts

;------------------------------------------------------------------------------
; CopyRect: a2 source RenderInfo, a3 destination RenderInfo, d0 sx, d1 sy,
; d2 dx, d3 dy, d4 w, d5 h, d6.w plane mask ($FF = none), d7 format. Starts
; the copy and returns d0 = 0, or d0 = 1 if the engine cannot do it (nothing
; started). Changes d0-d7/a1-a3.
;------------------------------------------------------------------------------
CopyRect:
        move.w  d6,-(sp)                ; the mask, until the registers are free
        moveq   #0,d6
        move.b  BppTable(pc,d7.l),d6    ; d6: bytes per pixel
        beq     .no
        ext.l   d0
        ext.l   d1
        ext.l   d2
        ext.l   d3
        ext.l   d4
        ext.l   d5
        tst.l   d4
        ble     .none
        tst.l   d5
        ble     .none
        mulu.w  d6,d4                   ; d4: bytes per line
        cmp.l   #BLT_MAXW,d4
        bhi     .no
        mulu.w  d6,d0
        mulu.w  d6,d2
        move.l  RI_Memory(a2),d6        ; source: Memory + sy * bpr + sx
        lea     MemBase(pc),a1          ; a1: MemBase, MemEnd, BltBase
        cmp.l   (a1),d6
        blo     .no
        cmp.l   4(a1),d6
        bhs     .no
        add.l   d0,d6
        move.w  RI_BytesPerRow(a2),d0
        mulu.w  d0,d1
        add.l   d1,d6                   ; d6: source, d0.w: source stride
        move.l  RI_Memory(a3),d7        ; destination
        cmp.l   (a1),d7
        blo     .no
        cmp.l   4(a1),d7
        bhs     .no
        add.l   d2,d7
        move.w  RI_BytesPerRow(a3),d2
        mulu.w  d2,d3
        add.l   d3,d7                   ; d7: destination, d2.w: destination stride
        ext.l   d0
        ext.l   d2
        cmp.l   d6,d7                   ; destination behind the source:
        bls.s   .fwd                    ; bottom-up, so no line is overwritten
        move.l  d5,d1                   ; before it is read
        subq.l  #1,d1
        move.l  d1,d3
        mulu.w  d0,d1
        add.l   d1,d6
        mulu.w  d2,d3
        add.l   d3,d7
        neg.l   d0
        neg.l   d2
.fwd:   movea.l 8(a1),a1                ; a1: the blitter
.wait:  btst    #0,BLT_CMD+1(a1)
        bne.s   .wait
        move.l  d6,BLT_SRC(a1)
        move.l  d7,BLT_DST(a1)
        move.w  d0,BLT_SSTRIDE(a1)
        move.w  d2,BLT_DSTRIDE(a1)
        move.w  d4,BLT_WIDTH(a1)
        move.w  d5,BLT_HEIGHT(a1)
        move.w  (sp),BLT_MASK(a1)
        move.w  #2,BLT_CMD(a1)
.none:  addq.l  #2,sp
        moveq   #0,d0
        rts
.no:    addq.l  #2,sp
        moveq   #1,d0
        rts

;------------------------------------------------------------------------------
BlitTemplate:
;------------------------------------------------------------------------------
;  void BlitTemplate(struct BoardInfo *bi, struct RenderInfo *ri,
;                struct Template *template, WORD x, WORD y, WORD w, WORD h,
;                UBYTE mask, RGBFTYPE format)
;  a0 bi, a1 ri, a2 template, d0 x, d1 y, d2 w, d3 h, d4 mask, d7 format
;
;  The template (one bit per pixel, text) lives in Amiga memory: it is copied
;  by longwords into a scratch area of the board memory while the engine may
;  still be busy with the previous command, then the engine draws it.

        movem.l d0-d7/a0-a5,-(sp)
        cmp.l   #16,d7
        bhs     .default
        lea     BppTable(pc),a5
        moveq   #0,d6
        move.b  (a5,d7.l),d6            ; d6: bytes per pixel
        beq     .default
        cmp.w   #3,d6                   ; 24 bit: no 3-byte pattern
        beq     .default
        and.w   #$ff,d4                 ; the plane mask counts in CLUT only;
        cmp.w   #1,d6                   ; it goes into the high word of d6
        beq.s   .clut
        move.w  #$ff,d4
.clut:  tst.w   d4
        beq     .done                   ; no plane at all: nothing changes
        swap    d6
        move.w  d4,d6
        swap    d6
        btst    #1,T_DrawMode(a2)       ; COMPLEMENT reads the destination
        bne     .default
        move.l  RI_Memory(a1),a4
        lea     MemBase(pc),a5          ; a5: MemBase, MemEnd, BltBase (until .copy)
        cmp.l   (a5),a4
        blo     .default
        cmp.l   4(a5),a4
        bhs     .default
        ext.l   d0
        ext.l   d1
        ext.l   d2
        ext.l   d3
        tst.l   d2
        ble     .done
        tst.l   d3
        ble     .done
        move.l  d2,d5
        mulu.w  d6,d5                   ; d5: destination bytes per line
        cmp.l   #BLT_MAXW,d5
        bhi     .default
        mulu.w  d6,d0                   ; x in bytes
        add.l   d0,a4
        moveq   #0,d0
        move.w  RI_BytesPerRow(a1),d0   ; d0: destination stride
        mulu.w  d0,d1
        add.l   d1,a4                   ; a4: first destination byte
        moveq   #0,d1
        move.b  T_XOffset(a2),d1
        move.l  T_Memory(a2),a3
        move.l  d1,d4
        lsr.l   #3,d4
        add.l   d4,a3                   ; a3: first template byte
        and.w   #7,d1                   ; d1: bit of the first pixel in it
        move.l  d1,d4
        add.l   d2,d4
        addq.l  #7,d4
        lsr.l   #3,d4                   ; d4: template bytes per line
        move.l  a3,d7
        and.l   #3,d7                   ; d7: bytes before it in its longword
        sub.l   d7,a3                   ; a3: longword aligned
        move.l  d7,d2
        add.l   d4,d2
        addq.l  #3,d2
        lsr.l   #2,d2                   ; d2: longwords per line
        move.l  d3,-(sp)
        mulu.w  d2,d3
        cmp.l   #TMPL_HALF/4,d3         ; does it fit into a scratch area?
        movem.l (sp)+,d3                ; (movem keeps the flags)
        bhi     .default
        btst    #0,T_DrawMode(a2)       ; JAM2
        beq.s   .jam1
        or.w    #8,d1
.jam1:  btst    #2,T_DrawMode(a2)       ; INVERSVID
        beq.s   .tctrl
        or.w    #16,d1
.tctrl:
        ; the register values, last first; the start pops them
        move.l  a4,-(sp)                ; DST
        move.w  d0,-(sp)                ; DSTRIDE
        move.w  d1,-(sp)                ; TCTRL
        move.w  d4,-(sp)                ; TBYTES
        move.l  T_FgPen(a2),d4
        bsr     PenToPat
        move.l  d4,-(sp)                ; PAT
        move.l  T_BgPen(a2),d4
        bsr     PenToPat
        move.l  d4,-(sp)                ; BGPAT
        move.w  d5,-(sp)                ; WIDTH
        move.w  d3,-(sp)                ; HEIGHT
        move.w  d6,-(sp)                ; BPP
        swap    d6
        move.w  d6,-(sp)                ; MASK
        swap    d6
        move.l  d2,d4
        lsl.l   #2,d4
        move.w  d4,-(sp)                ; SSTRIDE
        lea     TmplHalf(pc),a0         ; alternate between the scratch areas
        move.l  (a0),a1
        eori.l  #TMPL_HALF,(a0)
        lea     MemBase(pc),a5
        add.l   (a5),a1
        add.l   #TMPL_OFF,a1
        lea     (a1,d7.l),a0
        move.l  a0,-(sp)                ; SRC
        cmp.l   (a5),a3                 ; a template in the board memory:
        blo.s   .copy                   ; the engine may still be writing it
        cmp.l   4(a5),a3
        bhs.s   .copy
        movea.l 8(a5),a0
.wait0: btst    #0,BLT_CMD+1(a0)
        bne.s   .wait0
.copy:  move.w  T_BytesPerRow(a2),d0
        ext.l   d0
        move.l  d0,a5                   ; a5: template stride
        subq.l  #1,d2
        subq.l  #1,d3
.row:   move.l  a3,a0
        move.w  d2,d0
.long:  move.l  (a0)+,(a1)+
        dbf     d0,.long
        add.l   a5,a3
        dbf     d3,.row
        lea     BltBase(pc),a5
        movea.l (a5),a5                 ; a5: the blitter
.wait:  btst    #0,BLT_CMD+1(a5)
        bne.s   .wait
        move.l  (sp)+,BLT_SRC(a5)
        move.w  (sp)+,BLT_SSTRIDE(a5)
        move.w  (sp)+,BLT_MASK(a5)
        move.w  (sp)+,BLT_BPP(a5)
        move.w  (sp)+,BLT_HEIGHT(a5)
        move.w  (sp)+,BLT_WIDTH(a5)
        move.l  (sp)+,BLT_BGPAT(a5)
        move.l  (sp)+,BLT_PAT(a5)
        move.w  (sp)+,BLT_TBYTES(a5)
        move.w  (sp)+,BLT_TCTRL(a5)
        move.w  (sp)+,BLT_DSTRIDE(a5)
        move.l  (sp)+,BLT_DST(a5)
        move.w  #3,BLT_CMD(a5)
.done:  movem.l (sp)+,d0-d7/a0-a5
        rts
.default:
        movem.l (sp)+,d0-d7/a0-a5
        move.l  PSSO_BoardInfo_BlitTemplateDefault(a0),-(sp)
        rts

; d4: a pen as Picasso96 passes it -> the pattern in memory order (d6: bpp)
PenToPat:
        cmp.w   #1,d6
        bne.s   .p2
        lsl.l   #8,d4
        lsl.l   #8,d4
        lsl.l   #8,d4
        rts
.p2:    cmp.w   #2,d6
        bne.s   .p4
        swap    d4
        clr.w   d4
.p4:    rts

TmplHalf:
        dc.l    0                       ; scratch area of the next template
        ENDC

;==============================================================================

ProgEnd:
        end

![GDS](../../workflows/gds/badge.svg) ![Docs](../../workflows/docs/badge.svg) ![Test](../../workflows/test/badge.svg)

# Bezier Curve VGA Rasterizer — 1×1 Tile
### Tiny Tapeout · Sky130A · 25 MHz · 1×1 tile

> **A 1×1 tile–constrained quadratic Bézier rasterizer. Reduced canvas (80×60) and precision (64 steps) compared to the full design, but fully functional and GDS-verified within a single Tiny Tapeout tile.**

---

## Table of Contents

- [Overview](#overview)
- [Why a Separate 1×1 Design?](#why-a-separate-11-design)
- [Features](#features)
- [Architecture](#architecture)
  - [What Changed From the 2×1 Design](#what-changed-from-the-21-design)
  - [Forward-Difference Parameters](#forward-difference-parameters)
  - [Timing Budget](#timing-budget)
- [Pin Assignment](#pin-assignment)
- [How to Use (Hardware)](#how-to-use-hardware)
- [How to Use (Simulation)](#how-to-use-simulation)
- [Design Constraints & Area](#design-constraints--area)
- [Future Development](#future-development)
- [Silicon-Proven Results](#silicon-proven-results)

---

## Overview

This is a **1×1 tile edition** of the Bézier curve VGA rasterizer, optimised to fit inside the 16,493 µm² core area of a single Tiny Tapeout tile. It renders a quadratic Bézier curve to a 640×480 VGA display in real time with no framebuffer and no CPU — the curve is re-computed from three control points every horizontal blanking interval.

The canvas is **80×60 logical pixels**, each displayed as an 8×8 VGA block, and the stepper uses **64 forward-difference steps** with 13 fractional bits. These reductions shrink the register file and mux trees enough to pass the OpenROAD global placement step that the original design failed.

---

## Why a Separate 1×1 Design?

The full-featured design (160×120 canvas, 128 steps, 14 fractional bits) synthesises to **25,162 µm²**, which is 52% over the 16,493 µm² limit of a 1×1 tile — it requires a **2×1 tile** and is maintained separately in [`tt_bezier_rasteriser`](../tt_bezier_rasteriser).

This repository exists to explore the **minimum viable rasterizer** that fits in one tile, making it accessible to shuttles that only offer 1×1 slots, and as a reference for how far the design can be trimmed without losing functionality.

| | This repo (1×1) | [`tt_bezier_rasteriser`](../tt_bezier_rasteriser) (2×1) |
|---|---|---|
| Canvas | 80×60 | 160×120 |
| Pixel block | 8×8 VGA | 4×4 VGA |
| Bezier steps | 64 | 128 |
| Fractional bits | 13 | 14 |
| Cell area | ~14,000 µm² | ~25,162 µm² |
| Tile | 1×1 | 2×1 |
| GDS status | ✅ passes | ✅ passes |

---

## Features

| Feature | Detail |
|---|---|
| **Curve type** | Quadratic Bézier — Q(t) = (1−t)²P₀ + 2t(1−t)P₁ + t²P₂ |
| **Canvas** | 80×60 logical pixels, each rendered as an 8×8 VGA block |
| **VGA output** | 640×480 @ 25 MHz, TinyVGA PMOD pinout |
| **Framebuffer** | None — 80-bit row buffer, refilled every H-blank |
| **Rasterization** | 64-step forward-difference stepper, 65 cycles per row |
| **Control** | 5 edge-triggered pins: Load X, Load Y, Add Point, Submit, Clear |
| **Tile size** | 1×1 Tiny Tapeout (≈ 167×108 µm core) |
| **Process** | SkyWater Sky130A 130 nm |
| **Clock** | 25 MHz pixel clock |

---

## Architecture

### What Changed From the 2×1 Design

The rasterization algorithm and control interface are identical to the 2×1 design. Only the numeric parameters were reduced to shrink register widths:

| Parameter | 1×1 (this) | 2×1 |
|---|---|---|
| Canvas width | 80 px | 160 px |
| Canvas height | 60 px | 120 px |
| Pixel block size | 8×8 VGA | 4×4 VGA |
| Bezier steps N | 64 | 128 |
| Fractional bits | 13 | 14 |
| `x_d0` width | 21-bit signed | 23-bit signed |
| `y_d0` width | 20-bit signed | 23-bit signed |
| `d1` width | 16-bit signed | 18-bit signed |
| `d2` width | 10-bit signed | 12-bit signed |
| Row buffer | 80 bits | 160 bits |
| `scan_t` counter | 7 bits (0–64) | 8 bits (0–128) |
| Trigger condition | `pix_y[2:0] == 3'b111` | `pix_y[1:0] == 2'b11` |
| `lx` (display index) | `pix_x[9:3]` | `pix_x[9:2]` |

---

### Forward-Difference Parameters

For 64 uniform steps (h = 1/64) with 13 fractional bits (scale = 2¹³ = 8192):

```
d0[0]  = P * 8192           (position in fixed-point)
d1[0]  = -254*P0 + 252*P1 + 2*P2
d2     =    4*P0 -   8*P1 + 4*P2   (constant per row)

Each step:  d0 += d1
            d1 += d2
pixel x/y = d0 >> 13
```

Derivation (from Q(t) with h = 1/64, scale = 2¹³):
- `d1 = S·[-2/N + 1/N²]·P0 + S·[2/N - 2/N²]·P1 + S·[1/N²]·P2`
  with S=8192, N=64: `-254·P0 + 252·P1 + 2·P2`
- `d2 = S·[2/N²]·(P0 - 2P1 + P2)` = `4·(P0 - 2P1 + P2)`

---

### Timing Budget

Each logical row spans 8 VGA rows (480 ÷ 60 = 8). The scan trigger fires on the 8th VGA row of each group at `pix_x == 640`:

```
H-blank available : 160 cycles
Init cycle        :   1 cycle   (clear row_buf, load d0/d1/d2)
Stepper cycles    :  65 cycles  (steps 0..64 inclusive)
─────────────────────────────────
Total used        :  66 cycles
Margin            :  94 cycles  (vs 30 in the 2×1 design)
```

The extra margin (94 vs 30 cycles) means this design could accommodate a second curve pass per H-blank if needed in a future revision.

---

## Pin Assignment

### Inputs (`ui_in`)

| Bit | Function |
|---|---|
| `ui_in[6:0]` | X coordinate (0–79) when loading X |
| `ui_in[5:0]` | Y coordinate (0–59) when loading Y |
| `ui_in[7]` | Unused |

### Outputs (`uo_out` — TinyVGA PMOD)

| Bit | Signal |
|---|---|
| `uo_out[7]` | HSync (active-low) |
| `uo_out[6]` | B0 |
| `uo_out[5]` | G0 |
| `uo_out[4]` | R0 |
| `uo_out[3]` | VSync (active-low) |
| `uo_out[2]` | B1 |
| `uo_out[1]` | G1 |
| `uo_out[0]` | R1 |

### Bidirectional (`uio_in` — inputs only, `uio_oe = 0`)

| Bit | Function |
|---|---|
| `uio_in[0]` | Load X (rising edge latches `ui_in[6:0]`) |
| `uio_in[1]` | Load Y (rising edge latches `ui_in[5:0]`) |
| `uio_in[2]` | Add Point (commits staged X,Y as P0→P1→P2→P0) |
| `uio_in[3]` | Submit — activates curve |
| `uio_in[4]` | Clear — blanks screen |
| `uio_in[7:5]` | Unused |

---

## How to Use (Hardware)

### Requirements

- Tiny Tapeout evaluation board
- [TinyVGA PMOD](https://tinytapeout.com/specs/pinouts/#tinyvga-pmod) on `uo` port
- VGA monitor
- DIP switches or buttons on `uio_in[4:0]`

### Steps

1. Connect TinyVGA PMOD and VGA cable.
2. Power on — screen is blank.
3. Set `ui_in[6:0]` to X coordinate of P0 (range 0–79), pulse `uio_in[0]`.
4. Set `ui_in[5:0]` to Y coordinate of P0 (range 0–59), pulse `uio_in[1]`.
5. Pulse `uio_in[2]` to commit P0.
6. Repeat steps 3–5 for P1 and P2.
7. Pulse `uio_in[3]` — curve appears on screen within one frame (~16 ms).
8. Pulse `uio_in[4]` to clear.

---

## How to Use (Simulation)

```bash
# Install dependencies
pip install cocotb
brew install icarus-verilog   # macOS
# sudo apt install iverilog   # Ubuntu

cd test
make
```

---

## Design Constraints & Area

| Metric | Value |
|---|---|
| Tile size | 1×1 (≈ 167×108 µm) |
| PDK | SkyWater Sky130A |
| Target density | 60% |
| Clock period | 40 ns (25 MHz) |
| Estimated cell area | ~14,000 µm² |
| Available core area | 16,493 µm² |
| Estimated utilisation | ~85% |

The area reduction vs the 2×1 design comes from:
- Row buffer: 80 bits instead of 160 (−80 FFs)
- d0 registers: 41 bits total instead of 46 (−5 FFs)
- d1 registers: 32 bits instead of 36 (−4 FFs)
- d2 registers: 20 bits instead of 24 (−4 FFs)
- Mux tree for `row_buf` write: 80:1 instead of 160:1 (~halved)
- scan_t: 7 bits instead of 8 (−1 FF)

---

## Future Development

This 1×1 design intentionally trades resolution and curve precision for silicon area. The natural upgrade path is:

### Immediate next step — 2×1 tile submission

The full 160×120 canvas design is already complete and GDS-verified. It lives in [`tt_bezier_rasteriser`](../tt_bezier_rasteriser) and is ready to submit to the next Tiny Tapeout shuttle that supports 2×1 tiles. No RTL changes are needed — just a compatible shuttle slot.

The 2×1 design restores:
- **160×120 canvas** (4× more logical pixels)
- **4×4 VGA blocks** per pixel (finer appearance)
- **128 bezier steps** (smoother curves)
- **14 fractional bits** (higher position accuracy)

### Longer term — framebuffer with larger tile

With a **4×4 tile** (~530,000 µm²), a full 1bpp 160×120 framebuffer becomes feasible. This would:
- Allow the stepper to run once per frame during V-blank instead of every H-blank
- Enable multiple curves to accumulate on screen simultaneously
- Remove the 160-cycle H-blank timing constraint entirely

See the [`tt_bezier_rasteriser`](../tt_bezier_rasteriser) README for a full breakdown of the framebuffer upgrade path and other future improvements.

---

## Silicon-Proven Results

> **Status: Not yet submitted to a shuttle.**

| Milestone | Status |
|---|---|
| RTL complete | ✅ |
| Simulation tests passing (cocotb) | ✅ |
| GDS passes at 1×1 (LibreLane) | ✅ |
| Submitted to shuttle | ⏳ Pending |
| Chip received | ⏳ TBD |
| Bring-up on eval board | ⏳ TBD |

| Metric | Expected | Measured |
|---|---|---|
| VGA sync locked | ✅ | TBD |
| Bézier curve visible on screen | ✅ | TBD |
| Control interface responsive | ✅ | TBD |
| Max reliable clock frequency | 25 MHz | TBD |
| Current draw @ 25 MHz, 3.3 V | — | TBD |
| Observed glitches / artifacts | None | TBD |
| Die photograph | — | TBD |

---

<div align="center">

**Built with [Tiny Tapeout](https://tinytapeout.com) · Sky130A · LibreLane**

*Henry Huu Nguyen — 2025*

</div>

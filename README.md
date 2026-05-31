![GDS](../../workflows/gds/badge.svg) ![Docs](../../workflows/docs/badge.svg) ![Test](../../workflows/test/badge.svg)

# Bezier Curve VGA Rasterizer
### Tiny Tapeout — 2×1 Tile · Sky130A · 25 MHz

> **A real-time quadratic Bézier curve rasterizer implemented entirely in synthesisable Verilog, submitted to the Tiny Tapeout ASIC shuttle. No CPU, no framebuffer — pure combinatorial and sequential logic driving a live 640×480 VGA signal.**

---

## Table of Contents

- [Overview](#overview)
- [Features](#features)
- [Architecture](#architecture)
  - [VGA Signal Generation](#vga-signal-generation)
  - [Coordinate System](#coordinate-system)
  - [Forward-Difference Algorithm](#forward-difference-algorithm)
  - [Scanline Row Buffer](#scanline-row-buffer)
  - [Control Interface](#control-interface)
- [Pin Assignment](#pin-assignment)
- [How to Use (Hardware)](#how-to-use-hardware)
- [How to Use (Simulation)](#how-to-use-simulation)
- [Design Constraints & Area](#design-constraints--area)
- [Future Learning & Extensions](#future-learning--extensions)
- [Silicon-Proven Results](#silicon-proven-results)

---

## Overview

This project renders a single quadratic Bézier curve to a **640×480 VGA display** in real-time, using only the resources available on a **2×1 Tiny Tapeout tile** (~33,000 µm² core area, Sky130A PDK).

The key constraint is that Sky130A provides roughly **~1,600 standard-cell flip-flops per mm²**. A naïve framebuffer for 640×480 pixels would require 307,200 bits — approximately **60× more flip-flops than the entire tile can hold**. This design solves the problem by eliminating the framebuffer entirely and re-computing each row of the curve on-the-fly during the horizontal blanking interval.

---

## Features

| Feature | Detail |
|---|---|
| **Curve type** | Quadratic Bézier — Q(t) = (1−t)²P₀ + 2t(1−t)P₁ + t²P₂ |
| **Resolution** | 160×120 logical pixels, each rendered as a 4×4 VGA block |
| **VGA output** | 640×480 @ 25 MHz, standard TinyVGA PMOD pinout |
| **Framebuffer** | None — single 160-bit row buffer, refilled every H-blank |
| **Rasterization** | 129-step forward-difference stepper, runs in 130 clock cycles |
| **Control** | 5 edge-triggered pins: Load X, Load Y, Add Point, Submit, Clear |
| **Tile size** | 2×1 Tiny Tapeout (≈ 334×108 µm core) |
| **Process** | SkyWater Sky130A 130 nm |
| **Clock** | 25 MHz pixel clock |

---

## Architecture

### VGA Signal Generation

The design uses a standard `hvsync_generator` module clocked at **25 MHz** (40 ns period), producing the full 640×480 @ 60 Hz VGA waveform:

```
Horizontal: 640 active + 16 front porch + 96 sync + 48 back porch = 800 total
Vertical:   480 active + 10 front porch +  2 sync + 33 back porch = 525 total
```

Sync polarity follows the TinyVGA PMOD standard — `hsync` and `vsync` are active-low and mapped directly to `uo_out[7]` and `uo_out[3]` respectively.

---

### Coordinate System

The logical canvas maps 160×120 pixels onto the 640×480 VGA frame, where each logical pixel occupies a **4×4 block** of physical VGA pixels:

```
Logical pixel (lx, ly)  →  VGA pixels (lx*4 .. lx*4+3, ly*4 .. ly*4+3)
X range: 0–159   (maps to VGA columns  0–639)
Y range: 0–119   (maps to VGA rows     0–479)
```

Control points are specified in logical coordinates, keeping the input interface to just **8 bits for X** and **7 bits for Y**.

---

### Forward-Difference Algorithm

Evaluating a Bézier curve naïvely requires two multiplications per step — impossible to do cheaply in hardware every clock cycle. Instead, this design uses the **method of forward differences**, which reduces evaluation to pure addition.

For a quadratic Bézier sampled at 129 uniformly spaced values of t (t = 0/128 … 128/128), the first and second finite differences are constant, allowing the following recurrence at each step:

```
d2  = constant (computed once from control points)
d1 += d2        (one addition per step)
d0 += d1        (one addition per step)
pixel = d0 >> 14
```

The initial values are derived combinatorially from the three control points before the scan begins:

| Register | Width | Role |
|---|---|---|
| `x_d0`, `y_d0` | 23-bit signed | Current scaled position (fixed-point, 14 fractional bits) |
| `x_d1`, `y_d1` | 18-bit signed | First difference (Δ per step) |
| `x_d2`, `y_d2` | 12-bit signed | Second difference (constant) |

No multipliers are synthesised at runtime — all setup arithmetic resolves to a short combinatorial adder chain that fires once per H-blank.

---

### Scanline Row Buffer

The row buffer is the heart of the no-framebuffer design:

```
┌─────────────┐   H-blank (160 cycles)    ┌──────────────────────┐
│  row_buf    │ ◄── 130 cycle scan fills ──┤  Forward-diff engine │
│  [159:0]    │                            │  (one step / cycle)  │
└──────┬──────┘                            └──────────────────────┘
       │  active video
       ▼
  pixel_on = row_buf[pix_x >> 2]   →   VGA output (white = curve)
```

**Timing budget per logical row:**

| Phase | Cycles | Budget |
|---|---|---|
| Active video (640 VGA cols) | 640 | — |
| Front porch | 16 | — |
| **H-blank available** | **160** | **target window** |
| Init (clear + load d0/d1/d2) | 1 | |
| Forward-difference steps × 129 | 129 | |
| **Total used** | **130** | **30 cycles margin** |

The trigger fires at `pix_x == 640` on the **last VGA row of each logical row** (when `pix_y[1:0] == 3`) and also on the **final VGA line of the frame** (`pix_y == 524`) to pre-fill row 0 for the next frame. This ensures the row buffer is always ready before the active display region begins.

---

### Control Interface

Points are staged and committed using five edge-triggered control pins on `uio_in`. All transitions are detected by comparing the current and previous cycle values, so pulses of exactly one clock cycle are sufficient.

```
┌──────────┬─────────┬────────────────────────────────────────────┐
│ Pin      │ Signal  │ Action on rising edge                      │
├──────────┼─────────┼────────────────────────────────────────────┤
│ uio_in[0]│ Load X  │ Latches ui_in[7:0] into staging register   │
│ uio_in[1]│ Load Y  │ Latches ui_in[6:0] into staging register   │
│ uio_in[2]│ Add Pt  │ Commits staged (X,Y) as P0 → P1 → P2 → P0 │
│ uio_in[3]│ Submit  │ Sets curve_active = 1 (curve appears)      │
│ uio_in[4]│ Clear   │ Sets curve_active = 0 (screen blanks)      │
└──────────┴─────────┴────────────────────────────────────────────┘
```

**Adding a complete curve (minimum sequence):**

```
ui_in ← X0  →  pulse Load X  →  ui_in ← Y0  →  pulse Load Y  →  pulse Add Point   (P0)
ui_in ← X1  →  pulse Load X  →  ui_in ← Y1  →  pulse Load Y  →  pulse Add Point   (P1)
ui_in ← X2  →  pulse Load X  →  ui_in ← Y2  →  pulse Load Y  →  pulse Add Point   (P2)
pulse Submit
```

Submitting a new set of three points while a curve is visible replaces it immediately on the next frame — no explicit clear required.

---

## Pin Assignment

### Inputs (`ui_in` — used as data bus)

| Bit | Function |
|---|---|
| `ui_in[7:0]` | X coordinate (0–159) when loading X |
| `ui_in[6:0]` | Y coordinate (0–119) when loading Y |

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

Curve pixels output full white (`R=G=B=11`); all other pixels are black (`R=G=B=00`).

### Bidirectional (`uio_in` — used as inputs, `uio_oe = 0`)

| Bit | Function |
|---|---|
| `uio_in[0]` | Load X (rising edge) |
| `uio_in[1]` | Load Y (rising edge) |
| `uio_in[2]` | Add Point (rising edge) |
| `uio_in[3]` | Submit / Activate (rising edge) |
| `uio_in[4]` | Clear / Deactivate (rising edge) |
| `uio_in[7:5]` | Unused |

---

## How to Use (Hardware)

### Requirements

- Tiny Tapeout evaluation board
- [TinyVGA PMOD](https://tinytapeout.com/specs/pinouts/#tinyvga-pmod) connected to `uo` port
- VGA monitor (or HDMI adapter with VGA input)
- DIP switches or push-buttons wired to `uio_in[4:0]`

### Steps

1. Connect the TinyVGA PMOD to the `uo` output port.
2. Connect a VGA cable from the PMOD to your monitor.
3. Power on the board. The screen should be blank (black).
4. Set `ui_in` to the X coordinate of P0 (e.g. `00001010` = 10), then briefly pulse `uio_in[0]` (Load X).
5. Set `ui_in` to the Y coordinate of P0, pulse `uio_in[1]` (Load Y).
6. Pulse `uio_in[2]` (Add Point) to commit P0.
7. Repeat steps 4–6 for P1 and P2.
8. Pulse `uio_in[3]` (Submit) — the curve appears on screen within one frame (~16 ms).
9. To erase, pulse `uio_in[4]` (Clear).

---

## How to Use (Simulation)

Tests are written in Python using [cocotb](https://www.cocotb.org/) and [Icarus Verilog](http://iverilog.icarus.com/).

### Setup

```bash
# Install dependencies (Python 3.8+)
pip install cocotb

# Install Icarus Verilog
# macOS:   brew install icarus-verilog
# Ubuntu:  sudo apt install iverilog
```

### Running Tests

```bash
cd test
make
```

### Test Suite

| Test | Description |
|---|---|
| `test_reset_blank` | After reset with no curve submitted, all pixels must be black |
| `test_vga_sync_timing` | VSync and HSync pulse widths must match VGA specification |
| `test_straight_line_bezier` | Collinear P0/P1/P2 must produce a straight horizontal line |
| `test_curved_bezier` | Curved bezier pixels must be within ±1 logical pixel of software reference |
| `test_replace_curve` | Submitting a second curve must replace the first |
| `test_clear` | `ctrl_clr` must blank the display within one frame |
| `test_out_of_range_safe` | Out-of-range coordinates (X>159, Y>119) must not produce lit pixels |

---

## Design Constraints & Area

| Metric | Value |
|---|---|
| Tile size | 2×1 (≈ 334×108 µm) |
| PDK | SkyWater Sky130A |
| Target density | 60% |
| Clock period | 40 ns (25 MHz) |
| Synthesised cells | ~2,098 |
| Estimated cell area | ~25,162 µm² |
| Available core area | ~33,000 µm² |
| Estimated utilisation | ~76% |

The largest area contributors are the 160-bit row buffer flip-flops, the forward-difference registers (six 12–23-bit signed registers), and the mux trees for variable-indexed writes into the row buffer.

---

## Future Learning & Extensions

This project was designed as an introduction to digital ASIC design through a constrained but visual problem. Below are natural next steps, roughly ordered from beginner to advanced.

### Beginner

- **Multiple colours** — The VGA output currently drives R, G, B identically (white only). Storing a 2-bit colour index per control point and routing different colour channels per curve would add vibrancy with minimal area overhead.
- **Curve thickness** — Set a neighbourhood of `row_buf` bits around each plotted point (e.g. ±1) to render a thicker stroke.
- **Animated control points** — Add a counter-driven sine/cosine approximation to slowly move P1 each frame, producing smooth curve animation without any external input.

### Intermediate

- **Multiple simultaneous curves** — Extend the row buffer to a double-buffer scheme and time-multiplex the H-blank scanner across N curves per frame. With a 160-cycle budget and 130 cycles per curve, one additional curve fits with careful scheduling.
- **Cubic Bézier** — A cubic Q(t) = (1−t)³P₀ + 3t(1−t)²P₁ + 3t²(1−t)P₂ + t³P₃ adds a third-order finite difference register (`d3 = constant`), requiring only one extra accumulator at the cost of a slightly wider bit-width.
- **UART control interface** — Replace the DIP-switch protocol with a simple 8N1 UART receiver, allowing a host computer to stream new control points to the chip in real time.
- **Bresenham's line algorithm** — Implement an alternative rasterizer using integer-only arithmetic to compare area cost against the forward-difference approach.

### Advanced

- **Scan-conversion to a tile map** — Instead of a 160-bit row buffer, store a compact run-length encoded span list per row to support filled curves (flood-fill interiors).
- **OpenROAD timing closure** — Investigate the critical path through the forward-difference adder chain. Experiment with pipelining `d0 += d1` across two cycles to reduce the critical path and potentially reach 50 MHz.
- **Multi-tile design** — Extend to a 2×2 or 4×1 tile to fit a true 640×480 1bpp framebuffer (307,200 bits ≈ ~2,500 scan-chain FFs — still too large, but a compressed tile-based framebuffer becomes feasible at 4×1).
- **Analog-on-chip** — Explore Tiny Tapeout's analog tile option to implement a DAC for 4-bit greyscale VGA output instead of the 2-bit R2R implied by the PMOD.
- **Formal verification** — Write SVA (SystemVerilog Assertions) or use SymbiYosys to formally prove that `scan_t` always reaches 128 within the H-blank window for any valid control point input.

---

## Silicon-Proven Results

> **Status: Awaiting physical chip — Expected: 2026-12-20.**

Once the fabricated chip is received from the Tiny Tapeout shuttle, the following results will be recorded here:

| Metric | Expected | Measured |
|---|---|---|
| VGA sync locked | ✅ | TBD |
| Bézier curve visible on screen | ✅ | TBD |
| Control interface responsive | ✅ | TBD |
| Max reliable clock frequency | 25 MHz | TBD |
| Current draw @ 25 MHz, 3.3 V | — | TBD |
| Observed glitches / artifacts | None | TBD |
| Die photograph | — | TBD |

> *Results and photographs will be added to this section after board bring-up.*

---

<div align="center">

**Built with [Tiny Tapeout](https://tinytapeout.com) · Sky130A · LibreLane**

*Henry Huu Nguyen — 2025*

</div>

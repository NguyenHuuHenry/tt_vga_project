/*
 * Bezier Curve Rasterizer — 1x1 tile edition
 *
 * Fits within a single Tiny Tapeout 1x1 tile (~16,493 µm² core area) by
 * reducing the logical canvas to 80x60 pixels and using 64 forward-difference
 * steps with 13 fractional bits, cutting register widths throughout.
 *
 * Architecture (identical pattern to the 2x1 design, smaller numbers):
 *   - 3 bezier control points (P0, P1, P2).
 *   - Every H-blank (160 cycles) the 65-step forward-difference stepper
 *     fills an 80-bit row buffer for the next logical row.
 *   - During active video the row buffer is streamed to VGA output
 *     (each logical pixel is an 8x8 VGA block).
 *   - No framebuffer: re-rendered every scanline, one curve visible at a time.
 *
 * Canvas: 80x60 logical pixels  (each = 8x8 VGA pixels on 640x480)
 *
 * Forward-difference parameters (64 steps, h = 1/64):
 *   d1_init = -254*P0 + 252*P1 + 2*P2   (16-bit signed, 13 frac bits)
 *   d2_init =    4*P0 -   8*P1 + 4*P2   (10-bit signed)
 *   pixel   = d0 >> 13
 *
 * Control pins (uio_in, uio_oe = 0):
 *   uio_in[0] rising -> latch ui_in[6:0] as staging X  (0-79)
 *   uio_in[1] rising -> latch ui_in[5:0] as staging Y  (0-59)
 *   uio_in[2] rising -> commit staged (X,Y) as next control point
 *   uio_in[3] rising -> activate curve
 *   uio_in[4] rising -> deactivate curve (blank screen)
 *
 * SPDX-License-Identifier: Apache-2.0
 */

`default_nettype none

module tt_um_bezier_vga (
    input  wire [7:0] ui_in,
    output wire [7:0] uo_out,
    input  wire [7:0] uio_in,
    output wire [7:0] uio_out,
    output wire [7:0] uio_oe,
    input  wire       ena,
    input  wire       clk,
    input  wire       rst_n
);

  // ---------------------------------------------------------------------------
  // VGA sync generator (25 MHz -> 640x480)
  // ---------------------------------------------------------------------------
  wire        hsync, vsync, video_active;
  wire [9:0]  pix_x, pix_y;

  hvsync_generator hvsync_gen (
      .clk        (clk),
      .reset      (~rst_n),
      .hsync      (hsync),
      .vsync      (vsync),
      .display_on (video_active),
      .hpos       (pix_x),
      .vpos       (pix_y)
  );

  reg [1:0] R, G, B;
  assign uo_out  = {hsync, B[0], G[0], R[0], vsync, B[1], G[1], R[1]};
  assign uio_out = 8'b0;
  assign uio_oe  = 8'b0;

  // ---------------------------------------------------------------------------
  // Control pin aliases and edge-detect
  // ---------------------------------------------------------------------------
  wire ctrl_ldx = uio_in[0];
  wire ctrl_ldy = uio_in[1];
  wire ctrl_apt = uio_in[2];
  wire ctrl_sub = uio_in[3];
  wire ctrl_clr = uio_in[4];
  reg  [4:0] prev_ctrl;

  // ---------------------------------------------------------------------------
  // Bezier control points and staging
  // X: 0-79 (7 bits)   Y: 0-59 (6 bits)
  // ---------------------------------------------------------------------------
  reg [6:0] px [0:2];
  reg [5:0] py [0:2];
  reg [6:0] stg_x;
  reg [5:0] stg_y;
  reg [1:0] pt_idx;
  reg       curve_active;

  // ---------------------------------------------------------------------------
  // Row buffer: 80 bits (one logical row)
  // ---------------------------------------------------------------------------
  reg [79:0] row_buf;

  // ---------------------------------------------------------------------------
  // Forward-difference registers (signed, 13 fractional bits, 64 steps)
  //   x_d0: 21-bit  (79 << 13 = 647168, fits in 20 bits unsigned -> 21 signed)
  //   y_d0: 20-bit  (59 << 13 = 483328, fits in 19 bits unsigned -> 20 signed)
  //   d1  : 16-bit  (worst case |-254*79| = 20066, fits in 15 bits -> 16 signed)
  //   d2  : 10-bit  (worst case |4*79*2| = 632,   fits in 10 bits signed)
  // ---------------------------------------------------------------------------
  reg signed [20:0] x_d0;
  reg signed [15:0] x_d1;
  reg signed  [9:0] x_d2;
  reg signed [19:0] y_d0;
  reg signed [15:0] y_d1;
  reg signed  [9:0] y_d2;

  // Scan state
  reg       scanning;
  reg [6:0] scan_t;   // counts 0..64  (65 evaluations, 7 bits)
  reg [5:0] scan_y;   // target logical row 0-59

  // ---------------------------------------------------------------------------
  // Combinatorial forward-difference init values
  //   d1 = -254*P0 + 252*P1 + 2*P2
  //      = -(P0<<8) + (P0<<1) + (P1<<8) - (P1<<2) + (P2<<1)
  //   d2 =    4*P0 -   8*P1  + 4*P2
  //      =  (P0<<2) -  (P1<<3) + (P2<<2)
  // ---------------------------------------------------------------------------
  wire signed [15:0] px0e = {9'b0, px[0]};
  wire signed [15:0] px1e = {9'b0, px[1]};
  wire signed [15:0] px2e = {9'b0, px[2]};
  wire signed [15:0] py0e = {10'b0, py[0]};
  wire signed [15:0] py1e = {10'b0, py[1]};
  wire signed [15:0] py2e = {10'b0, py[2]};

  wire signed [15:0] x_d1_init = -(px0e<<<8) + (px0e<<<1) + (px1e<<<8) - (px1e<<<2) + (px2e<<<1);
  wire signed [15:0] y_d1_init = -(py0e<<<8) + (py0e<<<1) + (py1e<<<8) - (py1e<<<2) + (py2e<<<1);
  wire signed  [9:0] x_d2_init = (px0e[9:0]<<<2) - (px1e[9:0]<<<3) + (px2e[9:0]<<<2);
  wire signed  [9:0] y_d2_init = (py0e[9:0]<<<2) - (py1e[9:0]<<<3) + (py2e[9:0]<<<2);

  // ---------------------------------------------------------------------------
  // Current scan pixel
  // ---------------------------------------------------------------------------
  wire [6:0] x_pix   = x_d0[19:13];
  wire [5:0] y_pix   = y_d0[18:13];
  wire       x_valid = !x_d0[20] && (x_pix <= 7'd79);
  wire       y_match = (y_pix == scan_y);

  // ---------------------------------------------------------------------------
  // Scan trigger
  // Each logical row = 8 VGA rows (480/60=8), trigger when pix_y[2:0]==3'b111
  // Also trigger on last VGA line (pix_y==524) to pre-fill row 0
  // ---------------------------------------------------------------------------
  wire trigger = (pix_x == 10'd640) && curve_active &&
                 ((pix_y[2:0] == 3'b111) || (pix_y == 10'd524));

  wire [5:0] trigger_row = (pix_y == 10'd524) ? 6'd0 : pix_y[8:3] + 6'd1;

  // ---------------------------------------------------------------------------
  // VGA display  (lx = pix_x / 8 = pix_x[9:3])
  // ---------------------------------------------------------------------------
  wire [6:0] lx       = pix_x[9:3];
  wire       pixel_on = video_active && curve_active && row_buf[lx];

  // ---------------------------------------------------------------------------
  // Main clocked process
  // ---------------------------------------------------------------------------
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      R <= 2'b00; G <= 2'b00; B <= 2'b00;
      pt_idx       <= 2'd0;
      stg_x        <= 7'd0;  stg_y <= 6'd0;
      px[0] <= 7'd0; px[1] <= 7'd0; px[2] <= 7'd0;
      py[0] <= 6'd0; py[1] <= 6'd0; py[2] <= 6'd0;
      curve_active <= 1'b0;
      row_buf      <= 80'b0;
      scanning     <= 1'b0;
      scan_t       <= 7'd0;
      scan_y       <= 6'd0;
      x_d0 <= 21'sd0; x_d1 <= 16'sd0; x_d2 <= 10'sd0;
      y_d0 <= 20'sd0; y_d1 <= 16'sd0; y_d2 <= 10'sd0;
      prev_ctrl    <= 5'd0;
    end else begin

      prev_ctrl <= {ctrl_clr, ctrl_sub, ctrl_apt, ctrl_ldy, ctrl_ldx};

      // VGA output
      R <= pixel_on ? 2'b11 : 2'b00;
      G <= pixel_on ? 2'b11 : 2'b00;
      B <= pixel_on ? 2'b11 : 2'b00;

      // Control inputs
      if (ctrl_ldx && !prev_ctrl[0]) stg_x <= ui_in[6:0];
      if (ctrl_ldy && !prev_ctrl[1]) stg_y <= ui_in[5:0];
      if (ctrl_apt && !prev_ctrl[2]) begin
        px[pt_idx] <= stg_x;
        py[pt_idx] <= stg_y;
        pt_idx <= (pt_idx == 2'd2) ? 2'd0 : pt_idx + 2'd1;
      end
      if (ctrl_sub && !prev_ctrl[3]) curve_active <= 1'b1;
      if (ctrl_clr && !prev_ctrl[4]) curve_active <= 1'b0;

      // Scan trigger: initialise for next logical row
      if (trigger) begin
        row_buf  <= 80'b0;
        x_d0     <= {1'b0, px[0], 13'b0};
        x_d1     <= x_d1_init;
        x_d2     <= x_d2_init;
        y_d0     <= {2'b0, py[0], 13'b0};
        y_d1     <= y_d1_init;
        y_d2     <= y_d2_init;
        scan_t   <= 7'd0;
        scan_y   <= trigger_row;
        scanning <= 1'b1;

      // Scan running: one bezier step per cycle
      end else if (scanning) begin
        if (y_match && x_valid)
          row_buf[x_pix] <= 1'b1;

        x_d0 <= x_d0 + {{5{x_d1[15]}}, x_d1};
        x_d1 <= x_d1 + {{6{x_d2[9]}},  x_d2};
        y_d0 <= y_d0 + {{4{y_d1[15]}}, y_d1};
        y_d1 <= y_d1 + {{6{y_d2[9]}},  y_d2};

        if (scan_t == 7'd64) scanning <= 1'b0;
        scan_t <= scan_t + 7'd1;
      end

    end
  end

  wire _unused = &{ena, uio_in[7:5], pix_x[2:0]};

endmodule

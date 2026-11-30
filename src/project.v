
/*
 * Temporizador Pomodoro con salida VGA y alarma sonora
 * Base: plantilla Tiny Tapeout VGA
 *
 * Entradas (ui_in, activas en alto, con sincronizador + antirrebote por frame):
 *   ui_in[0] : START / PAUSA  (si suena la alarma, la silencia)
 *   ui_in[1] : RESET          (recarga el preset actual y detiene)
 *   ui_in[2] : +1 minuto      (solo en pausa)
 *   ui_in[3] : -1 minuto      (solo en pausa)
 *   ui_in[4] : cambia preset  (25 -> 5 -> 15 -> 25 ...) (solo en pausa)
 *
 * Salidas:
 *   uo_out  : TinyVGA PMOD (640x480 @ 60 Hz, reloj 25.175 MHz)
 *   uio_out[7] : audio (onda cuadrada, filtro RC o buzzer pasivo)
 *
 * Colores del contador: amarillo = en pausa, verde = corriendo,
 * blanco sobre fondo rojo parpadeante = alarma.
 * Cuadritos inferiores: preset seleccionado (izq=25, centro=5, der=15).
 */

`default_nettype none





module tt_um_brago_pomodoro(
  input  wire [7:0] ui_in,    // Dedicated inputs
  output wire [7:0] uo_out,   // Dedicated outputs
  input  wire [7:0] uio_in,   // IOs: Input path
  output wire [7:0] uio_out,  // IOs: Output path
  output wire [7:0] uio_oe,   // IOs: Enable path (active high: 0=input, 1=output)
  input  wire       ena,      // always 1 when the design is powered, so you can ignore it
  input  wire       clk,      // clock
  input  wire       rst_n     // reset_n - low to reset
);

  // ------------------------------------------------------------------
  // Parametros (se pueden reducir en simulacion con defparam)
  // ------------------------------------------------------------------
  parameter FPS          = 60;    // frames por segundo (~59.94 reales)
  parameter ALARM_FRAMES = 1800;  // la alarma se apaga sola a los ~30 s
  parameter TONE_LOW     = 36;    // semiperiodo en lineas -> ~437 Hz
  parameter TONE_HIGH    = 24;    // semiperiodo en lineas -> ~656 Hz

  // ------------------------------------------------------------------
  // VGA
  // ------------------------------------------------------------------
  wire hsync, vsync, video_active;
  wire [9:0] x, y;
  reg  [1:0] R, G, B;
  wire       audio;

  hvsync_generator hvsync_gen(
    .clk(clk),
    .reset(~rst_n),
    .hsync(hsync),
    .vsync(vsync),
    .display_on(video_active),
    .hpos(x),
    .vpos(y)
  );

  assign uo_out  = {hsync, B[0], G[0], R[0], vsync, B[1], G[1], R[1]};
  assign uio_out = {audio, 7'b0};
  assign uio_oe  = 8'hff;

  wire _unused_ok = &{ena, ui_in[7:5], uio_in};

  // Un pulso (1 ciclo de reloj) por frame
  wire frame_tick = (x == 10'd0) && (y == 10'd0);

  // ------------------------------------------------------------------
  // Botones: sincronizador de 2 FF + deteccion de flanco muestreada
  // a 60 Hz (esto tambien filtra los rebotes mecanicos)
  // ------------------------------------------------------------------
  reg [4:0] btn_s1, btn_s2, btn_prev;
  wire [4:0] press = btn_s2 & ~btn_prev;   // valido en frame_tick

  // ------------------------------------------------------------------
  // Estado del temporizador (BCD: mt mu : st su)
  // ------------------------------------------------------------------
  reg [1:0]  preset;       // 0 = 25 min, 1 = 5 min, 2 = 15 min
  reg        running;
  reg        alarm_on;
  reg [3:0]  mt, mu, st, su;
  reg [5:0]  frame_div;    // cuenta frames dentro del segundo
  reg [7:0]  fcnt;         // contador libre de frames (parpadeos/tonos)
  reg [10:0] alarm_cnt;

  function [7:0] preset_bcd(input [1:0] p);
    case (p)
      2'd0:    preset_bcd = 8'h25;
      2'd1:    preset_bcd = 8'h05;
      default: preset_bcd = 8'h15;
    endcase
  endfunction

  wire [1:0] cycle_preset = (preset == 2'd2) ? 2'd0 : preset + 2'd1;
  // Tras una alarma: trabajo -> descanso corto, y cualquier descanso -> trabajo
  wire [1:0] after_alarm  = (preset == 2'd0) ? 2'd1 : 2'd0;
  wire       time_zero    = ({mt, mu, st, su} == 16'd0);

  always @(posedge clk) begin
    btn_s1 <= ui_in[4:0];
    btn_s2 <= btn_s1;

    if (~rst_n) begin
      btn_prev  <= 5'd0;
      preset    <= 2'd0;
      running   <= 1'b0;
      alarm_on  <= 1'b0;
      {mt, mu}  <= 8'h25;
      {st, su}  <= 8'h00;
      frame_div <= 6'd0;
      fcnt      <= 8'd0;
      alarm_cnt <= 11'd0;
    end else if (frame_tick) begin
      btn_prev <= btn_s2;
      fcnt     <= fcnt + 1'b1;

      if (alarm_on) begin
        // ---- Alarma sonando: cualquier boton (o el timeout) la apaga ----
        alarm_cnt <= alarm_cnt + 1'b1;
        if (|press || alarm_cnt == ALARM_FRAMES) begin
          alarm_on  <= 1'b0;
          preset    <= after_alarm;
          {mt, mu}  <= preset_bcd(after_alarm);
          {st, su}  <= 8'h00;
          frame_div <= 6'd0;
        end

      end else if (press[1]) begin
        // ---- RESET ----
        running   <= 1'b0;
        {mt, mu}  <= preset_bcd(preset);
        {st, su}  <= 8'h00;
        frame_div <= 6'd0;

      end else if (press[0]) begin
        // ---- START / PAUSA ----
        if (running)
          running <= 1'b0;
        else if (!time_zero) begin
          running   <= 1'b1;
          frame_div <= 6'd0;
        end

      end else if (!running && press[4]) begin
        // ---- Cambiar preset ----
        preset   <= cycle_preset;
        {mt, mu} <= preset_bcd(cycle_preset);
        {st, su} <= 8'h00;

      end else if (!running && press[2]) begin
        // ---- +1 minuto ----
        {st, su} <= 8'h00;
        if (mu == 4'd9) begin
          mu <= 4'd0;
          mt <= (mt == 4'd9) ? 4'd0 : mt + 1'b1;
        end else
          mu <= mu + 1'b1;

      end else if (!running && press[3]) begin
        // ---- -1 minuto ----
        {st, su} <= 8'h00;
        if (mu == 4'd0) begin
          mu <= 4'd9;
          mt <= (mt == 4'd0) ? 4'd9 : mt - 1'b1;
        end else
          mu <= mu - 1'b1;

      end else if (running) begin
        // ---- Cuenta regresiva ----
        if (time_zero) begin
          running   <= 1'b0;
          alarm_on  <= 1'b1;
          alarm_cnt <= 11'd0;
        end else if (frame_div == FPS - 1) begin
          frame_div <= 6'd0;
          if (su != 4'd0)
            su <= su - 1'b1;
          else if (st != 4'd0) begin
            st <= st - 1'b1;
            su <= 4'd9;
          end else if (mu != 4'd0) begin
            mu <= mu - 1'b1;
            st <= 4'd5;
            su <= 4'd9;
          end else begin            // mt != 0 garantizado (time_zero = 0)
            mt <= mt - 1'b1;
            mu <= 4'd9;
            st <= 4'd5;
            su <= 4'd9;
          end
        end else
          frame_div <= frame_div + 1'b1;
      end
    end
  end

  // ------------------------------------------------------------------
  // Fuente 5x7 (fila superior en los bits [34:30]); 0-9 y ':' (=10)
  // ------------------------------------------------------------------
  function [34:0] glyph(input [3:0] d);
    case (d)
      4'd0:  glyph = 35'b01110_10001_10011_10101_11001_10001_01110;
      4'd1:  glyph = 35'b00100_01100_00100_00100_00100_00100_01110;
      4'd2:  glyph = 35'b01110_10001_00001_00010_00100_01000_11111;
      4'd3:  glyph = 35'b11110_00001_00001_01110_00001_00001_11110;
      4'd4:  glyph = 35'b00010_00110_01010_10010_11111_00010_00010;
      4'd5:  glyph = 35'b11111_10000_11110_00001_00001_10001_01110;
      4'd6:  glyph = 35'b00110_01000_10000_11110_10001_10001_01110;
      4'd7:  glyph = 35'b11111_00001_00010_00100_01000_01000_01000;
      4'd8:  glyph = 35'b01110_10001_10001_01110_10001_10001_01110;
      4'd9:  glyph = 35'b01110_10001_10001_01111_00001_00010_01100;
      4'd10: glyph = 35'b00000_00100_00100_00000_00100_00100_00000;  // ':'
      default: glyph = 35'd0;
    endcase
  endfunction

  // ------------------------------------------------------------------
  // Texto "MM:SS": 5 celdas de 96x112 px (glifo 5x7 con escala x16 + 1 col
  // de espacio). Origen en (80,184) -> queda centrado en 640x480.
  // ------------------------------------------------------------------
  wire [9:0] tx = x - 10'd80;
  wire [9:0] ty = y - 10'd184;
  wire in_text  = (x >= 10'd80) && (x < 10'd560) && (y >= 10'd184) && (y < 10'd296);

  reg [2:0] char_idx;
  reg [6:0] lx;               // x local dentro de la celda (0..95)
  always @* begin
    // (tx - k*96) mod 128 es correcto porque el resultado esta en 0..95
    if      (tx < 10'd96)  begin char_idx = 3'd0; lx = tx[6:0];           end
    else if (tx < 10'd192) begin char_idx = 3'd1; lx = tx[6:0] - 7'd96;   end
    else if (tx < 10'd288) begin char_idx = 3'd2; lx = tx[6:0] - 7'd64;   end
    else if (tx < 10'd384) begin char_idx = 3'd3; lx = tx[6:0] - 7'd32;   end
    else                   begin char_idx = 3'd4; lx = tx[6:0];           end
  end

  wire [2:0] col  = lx[6:4];          // 0..5 (5 = espacio entre digitos)
  wire [2:0] row  = ty[6:4];          // 0..6
  wire [2:0] rrow = 3'd6 - row;

  reg [3:0] digit;
  always @* begin
    case (char_idx)
      3'd0:    digit = mt;
      3'd1:    digit = mu;
      3'd2:    digit = 4'd10;
      3'd3:    digit = st;
      default: digit = su;
    endcase
  end

  wire [34:0] g      = glyph(digit);
  wire [5:0]  bitpos = {3'b000, rrow} * 6'd5 + 6'd4 - {3'b000, col};
  // Los dos puntos parpadean cada segundo mientras corre
  wire colon_hide = (char_idx == 3'd2) && running && (frame_div >= FPS/2);
  wire pixel_on   = in_text && (col < 3'd5) && g[bitpos] && !colon_hide;

  // ------------------------------------------------------------------
  // Indicadores de preset (3 cuadritos de 24x24 px)
  // ------------------------------------------------------------------
  wire [9:0] ix   = x - 10'd80;
  wire       in_iy = (y >= 10'd330) && (y < 10'd354);
  wire       ind0 = in_iy && (ix < 10'd24);
  wire       ind1 = in_iy && (ix >= 10'd48) && (ix < 10'd72);
  wire       ind2 = in_iy && (ix >= 10'd96) && (ix < 10'd120);
  wire       ind_on  = ind0 | ind1 | ind2;
  wire       ind_sel = (ind0 && preset == 2'd0) |
                       (ind1 && preset == 2'd1) |
                       (ind2 && preset == 2'd2);

  // ------------------------------------------------------------------
  // Color
  // ------------------------------------------------------------------
  wire blink = fcnt[3];                      // ~3.75 Hz

  always @* begin
    {R, G, B} = 6'b000000;
    if (video_active) begin
      if (alarm_on && blink) R = 2'b10;      // fondo rojo parpadeante
      if (ind_sel)                {R, G, B} = 6'b111111;
      else if (ind_on)            {R, G, B} = 6'b000001;
      else if (pixel_on) begin
        if (alarm_on)             {R, G, B} = 6'b111111;  // blanco
        else if (running)         {R, G, B} = 6'b001100;  // verde
        else                      {R, G, B} = 6'b111100;  // amarillo
      end
    end
  end

  // ------------------------------------------------------------------
  // Audio: onda cuadrada actualizada una vez por linea horizontal
  // (f = 31469 / (2*semiperiodo)). Dos tonos alternados + beep-beep.
  // ------------------------------------------------------------------
  reg [5:0] tone_cnt;
  reg       tone;
  wire [5:0] tone_div = fcnt[5] ? TONE_HIGH : TONE_LOW;

  always @(posedge clk) begin
    if (~rst_n) begin
      tone_cnt <= 6'd0;
      tone     <= 1'b0;
    end else if (x == 10'd0) begin
      if (tone_cnt + 6'd1 >= tone_div) begin
        tone_cnt <= 6'd0;
        tone     <= ~tone;
      end else
        tone_cnt <= tone_cnt + 1'b1;
    end
  end

  assign audio = alarm_on & fcnt[3] & tone;   // 8 frames on / 8 off



endmodule

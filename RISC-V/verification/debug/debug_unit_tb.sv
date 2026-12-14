`timescale 1ns / 1ps

/* Testbench autoverificable de la Debug Unit.
   Un modelo de la PC manda y recibe bytes por la linea serie a 115200 baud, con los modulos UART
   reales (baud_rate_gen, uart_rx, uart_tx). El procesador es un modelo falso (du_cpu_stub, al final
   de este archivo): cuenta ciclos, se detiene en el ciclo halt_at, y sus registros, memoria y latches
   tienen valores conocidos, asi se comprueba que cada dato llega al lugar correcto del paquete

   Pruebas: comando desconocido, LOAD (relleno con HALT, N invalido, N = IMEM_DEPTH), RUN (estado
   final, dos veces seguidas, errores de imem y de dmem, el procesador se congela antes de resetearse),
   STEP (sesion completa, fin de sesion en el HALT, nueva sesion), MEM (incluso entre pasos), y
   cancelacion de una sesion de paso a paso por RUN y por LOAD. */

module debug_unit_tb;

localparam CLK_FREQ    = 50_000_000;
localparam BAUD        = 115200;
localparam real BIT_NS = 1.0e9 / BAUD;
localparam IMEM_DEPTH  = 32;                // chicas para que la simulacion sea corta
localparam DMEM_DEPTH  = 16;
localparam TIMEOUT_MS  = 2;
localparam SILENCIO_US = 3 * TIMEOUT_MS * 1000;
localparam NLAT        = 18;
localparam HALT_WORD   = 32'h0000000B;

// Posiciones en los paquetes 10 y 11
localparam OFF_PC  = 2;
localparam OFF_RET = 6;
localparam OFF_CLK = 10;
localparam OFF_REG = 14;
localparam OFF_LAT = OFF_REG + 128;
localparam LEN_STEP  = OFF_LAT + 4 * NLAT;                  // paquete 11
localparam OFF_NW    = LEN_STEP;
localparam LEN_FINAL = LEN_STEP + 2 + 4 * DMEM_DEPTH;       // paquete 10
localparam LEN_MEM   = 1 + 2 + 4 * DMEM_DEPTH;              // paquete 12

reg clock = 1'b0;
always #10 clock = ~clock;                   // 50 MHz

reg rst_n = 1'b0;
initial begin repeat (10) @(posedge clock); rst_n = 1'b1; end

reg  rx_line = 1'b1;                         // PC -> FPGA
wire tx_line;                                // FPGA -> PC

wire        tick, rx_valid, tx_start, tx_busy;
wire [7:0]  rx_data, tx_data;
wire        cpu_rst_n, cpu_enable, cpu_halt, cpu_retire, imem_err, dmem_err;
wire [31:0] cpu_pc;
wire        imem_we;
wire [4:0]  imem_waddr;
wire [31:0] imem_wdata;
wire [4:0]  dbg_reg_addr;
wire [3:0]  dbg_mem_addr;
wire [1:0]  dbg_lat_sel;
wire [2:0]  dbg_lat_word;
wire [31:0] dbg_reg_data, dbg_mem_data, dbg_lat_data;

baud_rate_gen #(.CLK_FREQ(CLK_FREQ), .BAUD_RATE(BAUD)) u_baud (.clock(clock), .i_rst_n(rst_n), .o_tick(tick));
uart_rx u_rx (.clock(clock), .i_rst_n(rst_n), .i_tick(tick), .i_rx(rx_line), .o_data(rx_data), .o_valid(rx_valid));
uart_tx u_tx (.clock(clock), .i_rst_n(rst_n), .i_tick(tick), .i_tx_start(tx_start), .i_data(tx_data),
              .o_tx(tx_line), .o_tx_done(), .o_tx_busy(tx_busy));

debug_unit #(.IMEM_DEPTH(IMEM_DEPTH), .DMEM_DEPTH(DMEM_DEPTH), .CLK_FREQ(CLK_FREQ), .TIMEOUT_MS(TIMEOUT_MS)) dut (
    .clock(clock), .i_rst_n(rst_n),
    .i_rx_data(rx_data), .i_rx_valid(rx_valid), .i_tx_busy(tx_busy),
    .o_tx_data(tx_data), .o_tx_start(tx_start),
    .o_cpu_rst_n(cpu_rst_n), .o_cpu_enable(cpu_enable),
    .i_cpu_halt(cpu_halt), .i_cpu_retire(cpu_retire), .i_cpu_pc(cpu_pc),
    .i_imem_err(imem_err), .i_dmem_err(dmem_err),
    .o_imem_we(imem_we), .o_imem_waddr(imem_waddr), .o_imem_wdata(imem_wdata),
    .o_dbg_reg_addr(dbg_reg_addr), .i_dbg_reg_data(dbg_reg_data),
    .o_dbg_mem_addr(dbg_mem_addr), .i_dbg_mem_data(dbg_mem_data),
    .o_dbg_latch_sel(dbg_lat_sel), .o_dbg_latch_word(dbg_lat_word), .i_dbg_latch_data(dbg_lat_data));

du_cpu_stub #(.IMEM_DEPTH(IMEM_DEPTH), .DMEM_DEPTH(DMEM_DEPTH)) u_cpu (
    .clock(clock), .i_rst_n(cpu_rst_n), .i_enable(cpu_enable),
    .i_imem_write_enable(imem_we), .i_imem_write_addr(imem_waddr), .i_imem_write_data(imem_wdata),
    .o_pc(cpu_pc), .o_halt(cpu_halt), .o_retire(cpu_retire),
    .o_imem_addr_error(imem_err), .o_dmem_addr_error(dmem_err),
    .i_debug_reg_addr(dbg_reg_addr), .o_debug_reg_data(dbg_reg_data),
    .i_debug_mem_addr(dbg_mem_addr), .o_debug_mem_data(dbg_mem_data),
    .i_debug_latch_sel(dbg_lat_sel), .i_debug_latch_word(dbg_lat_word), .o_debug_latch_data(dbg_lat_data));

// ---------------- modelo de la PC ----------------
integer errors = 0;

task fail(input [8*40-1:0] msg);
    begin
        errors = errors + 1;
        if (errors <= 30) $display("ERROR [%0s] (t=%0t)", msg, $time);
    end
endtask

task check(input cond, input [8*40-1:0] msg);
    begin if (!cond) fail(msg); end
endtask

task check32(input [31:0] got, input [31:0] exp, input [8*40-1:0] msg);
    begin
        if (got !== exp) begin
            errors = errors + 1;
            if (errors <= 30) $display("ERROR [%0s]: obtenido %h, esperado %h (t=%0t)", msg, got, exp, $time);
        end
    end
endtask

task send_byte(input [7:0] b);
    integer i;
    begin
        rx_line = 1'b0; #(BIT_NS);
        for (i = 0; i < 8; i = i + 1) begin rx_line = b[i]; #(BIT_NS); end
        rx_line = 1'b1; #(BIT_NS);
    end
endtask

task send_word(input [31:0] w);
    begin send_byte(w[7:0]); send_byte(w[15:8]); send_byte(w[23:16]); send_byte(w[31:24]); end
endtask

reg [7:0] rxq [0:4095];
integer   q_wr = 0, q_rd = 0;
reg [7:0] rcv;
integer   ri;
always @(negedge tx_line) begin : pc_rx
    #(BIT_NS * 1.5);
    for (ri = 0; ri < 8; ri = ri + 1) begin rcv[ri] = tx_line; #(BIT_NS); end
    rxq[q_wr % 4096] = rcv;
    q_wr = q_wr + 1;
end

task recv_byte(output [7:0] b, output ok, input integer timeout_us);
    integer t;
    begin
        t = 0;
        while (q_rd == q_wr && t < timeout_us * 5) begin #200; t = t + 1; end
        if (q_rd != q_wr) begin b = rxq[q_rd % 4096]; q_rd = q_rd + 1; ok = 1'b1; end
        else              begin b = 8'h00; ok = 1'b0; end
    end
endtask

task expect_reply(input [7:0] exp, input [8*40-1:0] msg);
    reg [7:0] b; reg ok;
    begin
        recv_byte(b, ok, 50000);
        if (!ok || b !== exp) begin
            errors = errors + 1;
            if (errors <= 30) $display("ERROR [%0s]: respuesta %h (ok=%0d), se esperaba %h", msg, b, ok, exp);
        end
    end
endtask

task expect_quiet(input [8*40-1:0] msg);       // no deben haber llegado bytes de mas
    begin
        #(200_000.0);
        if (q_rd != q_wr) begin
            errors = errors + 1;
            if (errors <= 30) $display("ERROR [%0s]: llegaron %0d bytes de mas", msg, q_wr - q_rd);
            q_rd = q_wr;
        end
    end
endtask

task wait_silence;                             // silencio suficiente para que la Debug Unit se resincronice
    begin #(SILENCIO_US * 1000.0); end
endtask

// ---------------- paquetes ----------------
reg [7:0] pkt [0:4095];

task recv_packet(input integer n, output ok);
    integer i;
    reg [7:0] b; reg k;
    begin
        ok = 1'b1;
        for (i = 0; i < n; i = i + 1) begin
            recv_byte(b, k, 300000);
            if (!k) begin
                errors = errors + 1;
                $display("ERROR: el paquete se corto en el byte %0d de %0d", i, n);
                ok = 1'b0;
                i = n;
            end else pkt[i] = b;
        end
    end
endtask

function [31:0] w32(input integer off);
    w32 = {pkt[off + 3], pkt[off + 2], pkt[off + 1], pkt[off]};
endfunction

// Valores que devuelve el procesador falso
function [31:0] reg_val(input integer i);   reg_val = 32'hC0DE0000 | i; endfunction
function [31:0] mem_val(input integer i);   mem_val = 32'hD0000000 | i; endfunction

// Palabra de latch numero i (0 a NLAT-1): IF/ID 4, ID/EX 6, EX/MEM 4, MEM/WB 4
function integer lat_sel(input integer i);
    begin
        if      (i < 4)  lat_sel = 0;
        else if (i < 10) lat_sel = 1;
        else if (i < 14) lat_sel = 2;
        else             lat_sel = 3;
    end
endfunction

function integer lat_word(input integer i);
    begin
        if      (i < 4)  lat_word = i;
        else if (i < 10) lat_word = i - 4;
        else if (i < 14) lat_word = i - 10;
        else             lat_word = i - 14;
    end
endfunction

function [31:0] lat_val(input integer i, input integer cyc);   // lo que devuelve el procesador falso
    reg [1:0] s;
    reg [2:0] w;
    reg [7:0] c;
    begin
        s = lat_sel(i);
        w = lat_word(i);
        c = cyc;
        lat_val = {8'hAB, 6'd0, s, 5'd0, w, c};
    end
endfunction

// Comprueba un paquete 10 u 11 ya recibido
task check_state(input integer kind, input [7:0] flags, input integer cyc, input integer ret,
                 input integer clk, input [8*40-1:0] msg);
    integer i;
    begin
        check32(pkt[0], (kind == 10) ? 32'h10 : 32'h11, msg);
        check32(pkt[1], flags,        "flags");
        check32(w32(OFF_PC),  4 * cyc, "PC");
        check32(w32(OFF_RET), ret,     "CICLOS");
        check32(w32(OFF_CLK), clk,     "CICLOS_RELOJ");
        for (i = 0; i < 32; i = i + 1)
            check32(w32(OFF_REG + 4 * i), reg_val(i), "registro");
        for (i = 0; i < NLAT; i = i + 1)
            check32(w32(OFF_LAT + 4 * i), lat_val(i, cyc), "latch");
        if (kind == 10) begin
            check32({pkt[OFF_NW + 1], pkt[OFF_NW]}, DMEM_DEPTH, "cantidad de palabras de memoria");
            for (i = 0; i < DMEM_DEPTH; i = i + 1)
                check32(w32(OFF_NW + 2 + 4 * i), mem_val(i), "memoria");
        end
    end
endtask

// ---------------- operaciones ----------------
task do_load(input integer n, input [31:0] base);
    integer i;
    begin
        send_byte(8'h01); send_byte(n[7:0]); send_byte(n[15:8]);
        for (i = 0; i < n; i = i + 1) send_word(base + i);
        expect_reply(8'h00, "OK de LOAD");
    end
endtask

task check_imem(input integer n, input [31:0] base, input [8*40-1:0] msg);
    integer i;
    begin
        for (i = 0; i < IMEM_DEPTH; i = i + 1)
            check32(u_cpu.imem[i], (i < n) ? base + i : HALT_WORD, msg);
    end
endtask

task do_run(input integer halt_at, input [7:0] flags, input [8*40-1:0] msg);
    reg ok;
    integer ret;
    begin
        send_byte(8'h02);
        expect_reply(8'h00, "OK de RUN");
        recv_packet(LEN_FINAL, ok);
        ret = (halt_at > 2) ? halt_at - 2 : 0;
        if (ok) check_state(10, flags, halt_at, ret, halt_at, msg);
        #(2000.0);
        check(cpu_rst_n === 1'b0 && cpu_enable === 1'b0, "reset al terminar el RUN");
        expect_quiet("bytes de mas tras el RUN");
    end
endtask

task do_step(input integer k, input integer halt_at, input [8*40-1:0] msg);
    reg ok;
    integer ret;
    begin
        send_byte(8'h03);
        recv_packet(LEN_STEP, ok);
        ret = (k > 2) ? k - 2 : 0;
        if (ok) check_state(11, (k >= halt_at) ? 8'h01 : 8'h00, k, ret, k, msg);
        #(2000.0);
        check(cpu_enable === 1'b0, "enable debe volver a 0");
        if (k >= halt_at) check(cpu_rst_n === 1'b0, "la sesion termina en el HALT");
        else              check(cpu_rst_n === 1'b1, "la sesion sigue entre pasos");
        expect_quiet("bytes de mas tras el STEP");
    end
endtask

task do_mem(input [8*40-1:0] msg);
    reg ok;
    integer i;
    begin
        send_byte(8'h04);
        recv_packet(LEN_MEM, ok);
        if (ok) begin
            check32(pkt[0], 32'h12, msg);
            check32({pkt[2], pkt[1]}, DMEM_DEPTH, "cantidad de palabras (MEM)");
            for (i = 0; i < DMEM_DEPTH; i = i + 1)
                check32(w32(3 + 4 * i), mem_val(i), "memoria (MEM)");
        end
        expect_quiet("bytes de mas tras MEM");
    end
endtask

integer k;

initial begin
    wait (rst_n);
    repeat (20) @(posedge clock);
    check(cpu_rst_n === 1'b0 && cpu_enable === 1'b0, "procesador en reset al arrancar");

    // 1. Comando desconocido: responde 01 y descarta lo que sigue hasta que haya silencio
    send_byte(8'h7F);
    expect_reply(8'h01, "comando desconocido");
    send_byte(8'h01); send_byte(8'h02); send_byte(8'h03);
    wait_silence;
    expect_quiet("nada mas tras el error");

    // 2. LOAD: un programa largo y despues uno corto; lo que sobra debe quedar en HALT
    do_load(20, 32'hA0000100);
    check_imem(20, 32'hA0000100, "LOAD de 20 palabras");
    do_load(5, 32'hB0000200);
    check_imem(5, 32'hB0000200, "LOAD de 5, el resto en HALT");
    do_load(IMEM_DEPTH, 32'hC0000300);                      // N = IMEM_DEPTH: no hay nada que rellenar
    check_imem(IMEM_DEPTH, 32'hC0000300, "LOAD de IMEM_DEPTH palabras");
    do_load(1, 32'hD0000400);
    check_imem(1, 32'hD0000400, "LOAD de 1 palabra");

    // N invalidos: responde 02 y descarta; la memoria no cambia
    send_byte(8'h01); send_byte(8'h00); send_byte(8'h00);
    expect_reply(8'h02, "N = 0");
    wait_silence;
    send_byte(8'h01); send_byte(IMEM_DEPTH + 1); send_byte(8'h00);
    expect_reply(8'h02, "N > IMEM_DEPTH");
    wait_silence;
    check_imem(1, 32'hD0000400, "la memoria no cambia con N invalido");
    expect_quiet("nada mas tras N invalido");

    // 3. RUN: estado final; el procesador se congela y se resetea recien despues de mandarlo
    u_cpu.halt_at = 12;
    do_run(12, 8'h01, "RUN: paquete 10");
    do_run(12, 8'h01, "RUN otra vez");                      // sin LOAD: reinicia desde PC = 0

    // 4. Errores: ERROR_IMEM (bit 1) y ERROR_DMEM (bit 2)
    u_cpu.ierr_at = 7;
    do_run(12, 8'h03, "RUN con ERROR_IMEM");
    u_cpu.ierr_at = 32'hFFFFFFFF;
    u_cpu.derr_at = 5;
    do_run(12, 8'h05, "RUN con ERROR_DMEM");
    u_cpu.derr_at = 32'hFFFFFFFF;
    do_run(12, 8'h01, "RUN sin errores (se limpian)");

    // 5. STEP: una sesion completa, paso por paso, hasta el HALT
    u_cpu.halt_at = 5;
    for (k = 1; k <= 5; k = k + 1) do_step(k, 5, "STEP");
    do_step(1, 5, "STEP: nueva sesion tras el HALT");     // arranca de nuevo en PC = 0
    do_step(2, 5, "STEP: segundo paso");

    // 6. MEM, incluso en medio de una sesion (no la altera)
    do_mem("MEM");
    do_step(3, 5, "STEP tras MEM: la sesion sigue");

    // 7. RUN cancela una sesion de paso a paso
    u_cpu.halt_at = 8;
    do_run(8, 8'h01, "RUN tras STEP");

    // 8. LOAD cancela una sesion de paso a paso
    u_cpu.halt_at = 5;
    do_step(1, 5, "STEP antes del LOAD");
    do_step(2, 5, "STEP antes del LOAD (2)");
    do_load(3, 32'hE0000500);
    check(cpu_rst_n === 1'b0, "LOAD cancela la sesion");
    check_imem(3, 32'hE0000500, "LOAD tras STEP");
    do_step(1, 5, "STEP tras el LOAD: sesion nueva");

    // 9. La Debug Unit nunca escribio la memoria de programa con el procesador habilitado
    check(u_cpu.bad_write === 1'b0, "escritura de imem con enable = 1");
    expect_quiet("bytes de mas al final");

    if (errors == 0) $display("debug_unit_v1_tb: TODO OK");
    else             $display("debug_unit_v1_tb: HUBO %0d ERRORES", errors);
    $finish;
end

// Corte de seguridad
initial begin
    #2_000_000_000;                    // 2 s simulados (el TB necesita ~0.4 s); mas de 2^31 ns no entra en un retardo
    $display("debug_unit_v1_tb: TIMEOUT");
    $finish;
end

endmodule


// ---------------------------------------------------------------------
// Procesador falso: solo tiene la interfaz del pipeline y datos conocidos.
//   cyc            ciclos habilitados desde el reset; se detiene al llegar a halt_at
//   o_halt         cyc >= halt_at
//   o_retire       enable y no halt y cyc >= 2   (retira halt_at - 2 instrucciones)
//   o_pc           4 * cyc
//   errores        o_imem_addr_error en cyc == ierr_at, o_dmem_addr_error en cyc == derr_at
//   registro i     C0DE0000 | i       memoria i  D0000000 | i
//   latch (s, w)   {AB, s, w, cyc[7:0]}
// ---------------------------------------------------------------------
module du_cpu_stub
#(
    parameter IMEM_DEPTH = 32,
    parameter DMEM_DEPTH = 16,
    parameter IMEM_ADDR_BITS = $clog2(IMEM_DEPTH),
    parameter DMEM_ADDR_BITS = $clog2(DMEM_DEPTH)
)
(
    input  wire                          clock,
    input  wire                          i_rst_n,
    input  wire                          i_enable,
    input  wire                          i_imem_write_enable,
    input  wire [IMEM_ADDR_BITS - 1 : 0] i_imem_write_addr,
    input  wire [31 : 0]                 i_imem_write_data,
    output wire [31 : 0]                 o_pc,
    output wire                          o_halt,
    output wire                          o_retire,
    output wire                          o_imem_addr_error,
    output wire                          o_dmem_addr_error,
    input  wire [4 : 0]                  i_debug_reg_addr,
    output wire [31 : 0]                 o_debug_reg_data,
    input  wire [DMEM_ADDR_BITS - 1 : 0] i_debug_mem_addr,
    output wire [31 : 0]                 o_debug_mem_data,
    input  wire [1 : 0]                  i_debug_latch_sel,
    input  wire [2 : 0]                  i_debug_latch_word,
    output wire [31 : 0]                 o_debug_latch_data
);

reg [31 : 0] imem [0 : IMEM_DEPTH - 1];
reg [31 : 0] cyc = 32'd0;
reg [31 : 0] halt_at = 32'd10;
reg [31 : 0] derr_at = 32'hFFFFFFFF;
reg [31 : 0] ierr_at = 32'hFFFFFFFF;
reg          bad_write = 1'b0;

always @(posedge clock) begin
    if (i_imem_write_enable) begin
        imem[i_imem_write_addr] <= i_imem_write_data;
        if (i_enable) bad_write <= 1'b1;        // la memoria de programa solo se escribe con el procesador detenido
    end
end

always @(posedge clock or negedge i_rst_n) begin
    if (!i_rst_n)                    cyc <= 32'd0;
    else if (i_enable && !o_halt)    cyc <= cyc + 1'b1;
end

assign o_halt            = (cyc >= halt_at);
assign o_retire          = i_enable && !o_halt && (cyc >= 32'd2);
assign o_pc              = {cyc[29 : 0], 2'b00};
assign o_imem_addr_error = (cyc == ierr_at);
assign o_dmem_addr_error = (cyc == derr_at);
assign o_debug_reg_data  = 32'hC0DE0000 | {27'd0, i_debug_reg_addr};
assign o_debug_mem_data  = 32'hD0000000 | {{(32 - DMEM_ADDR_BITS){1'b0}}, i_debug_mem_addr};
assign o_debug_latch_data = {8'hAB, 6'd0, i_debug_latch_sel, 5'd0, i_debug_latch_word, cyc[7 : 0]};

endmodule
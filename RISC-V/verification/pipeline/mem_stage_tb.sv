`timescale 1ns / 1ps

/* Testbench autoverificable de mem_stage.
   Archivos a incluir en la simulacion: mem_stage.v, data_mem.v, mem_stage_tb.sv.
   Termina con "TODO OK" o con la cantidad de errores y el detalle.

   1) Casos dirigidos con valores absolutos (sb/sh/sw, lb/lbu/lh/lhu con signo,
      fuera de rango, enable=0, reset).
   2) Aleatorio (20.000 pasos) contra un modelo de memoria por bytes: compara
      todo MEM/WB despues de cada ciclo y, al final, toda la memoria por el
      puerto de debug. */

module mem_stage_tb;

localparam NBYTES = 1024;       // 256 palabras

reg         clock = 1'b0;
reg         rst_n = 1'b0;
reg         enable = 1'b1;

reg  [31:0] x_result = 0, x_store = 0, x_pc = 0;
reg  [4:0]  x_rd = 0;
reg  [2:0]  x_f3 = 0;
reg         x_valid = 0, x_ierr = 0, x_rw = 0, x_mr = 0, x_mw = 0, x_m2r = 0, x_halt = 0;
reg  [7:0]  dbg_addr = 0;

wire [31:0] dbg_data;
wire [31:0] o_result, o_data, o_pc;
wire [4:0]  o_rd;
wire        o_valid, o_ierr, o_derr, o_rw, o_m2r, o_halt;

mem_stage dut (
    .clock                  (clock      ),
    .i_rst_n                (rst_n      ),
    .i_enable               (enable     ),
    .i_exmem_result         (x_result   ),
    .i_exmem_store_data     (x_store    ),
    .i_exmem_pc             (x_pc       ),
    .i_exmem_rd             (x_rd       ),
    .i_exmem_funct3         (x_f3       ),
    .i_exmem_valid          (x_valid    ),
    .i_exmem_imem_err       (x_ierr     ),
    .i_exmem_reg_write      (x_rw       ),
    .i_exmem_mem_read       (x_mr       ),
    .i_exmem_mem_write      (x_mw       ),
    .i_exmem_mem_to_reg     (x_m2r      ),
    .i_exmem_halt           (x_halt     ),
    .i_debug_mem_addr       (dbg_addr   ),
    .o_debug_mem_data       (dbg_data   ),
    .o_memwb_result         (o_result   ),
    .o_memwb_mem_data       (o_data     ),
    .o_memwb_pc             (o_pc       ),
    .o_memwb_rd             (o_rd       ),
    .o_memwb_valid          (o_valid    ),
    .o_memwb_imem_err       (o_ierr     ),
    .o_memwb_dmem_err       (o_derr     ),
    .o_memwb_reg_write      (o_rw       ),
    .o_memwb_mem_to_reg     (o_m2r      ),
    .o_memwb_halt           (o_halt     )
);

always #5 clock = ~clock;

integer errors = 0;
integer n, i;

// ---------------- modelo de referencia ----------------
reg [7:0] ref_mem [0 : NBYTES + 3];

// Esperado de MEM/WB (se actualiza solo con enable = 1)
reg [31:0] e_result = 0, e_data = 0, e_pc = 0;
reg [4:0]  e_rd = 0;
reg        e_valid = 0, e_ierr = 0, e_derr = 0, e_rw = 0, e_m2r = 0, e_halt = 0;

function automatic [31:0] ref_load(input [31:0] a, input [2:0] f3);
    reg [7:0]  b;
    reg [15:0] h;
    reg [31:0] w;
    begin
        b = ref_mem[a];
        h = {ref_mem[a + 1], ref_mem[a]};
        w = {ref_mem[a + 3], ref_mem[a + 2], ref_mem[a + 1], ref_mem[a]};
        case (f3)
            3'b000:  ref_load = {{24{b[7]}},  b};
            3'b001:  ref_load = {{16{h[15]}}, h};
            3'b010:  ref_load = w;
            3'b100:  ref_load = {24'd0, b};
            3'b101:  ref_load = {16'd0, h};
            default: ref_load = 32'd0;
        endcase
    end
endfunction

task automatic ref_store(input [31:0] a, input [31:0] d, input [2:0] f3);
    begin
        ref_mem[a] = d[7:0];
        if (f3[1:0] != 2'b00) ref_mem[a + 1] = d[15:8];
        if (f3[1:0] == 2'b10) begin
            ref_mem[a + 2] = d[23:16];
            ref_mem[a + 3] = d[31:24];
        end
    end
endtask

task automatic check_outputs(input string name);
    begin
        if (o_result !== e_result || o_data !== e_data || o_pc !== e_pc || o_rd !== e_rd ||
            o_valid !== e_valid || o_ierr !== e_ierr || o_derr !== e_derr || o_rw !== e_rw ||
            o_m2r !== e_m2r || o_halt !== e_halt) begin
            errors = errors + 1;
            if (errors <= 10)
                $display("ERROR [%0s] t=%0t: result=%h/%h data=%h/%h pc=%h/%h rd=%0d/%0d v=%b/%b ie=%b/%b de=%b/%b rw=%b/%b m2r=%b/%b h=%b/%b  (obtenido/esperado)",
                         name, $time, o_result, e_result, o_data, e_data, o_pc, e_pc, o_rd, e_rd,
                         o_valid, e_valid, o_ierr, e_ierr, o_derr, e_derr, o_rw, e_rw, o_m2r, e_m2r, o_halt, e_halt);
        end
    end
endtask

task automatic expect32(input string name, input [31:0] got, input [31:0] exp);
    begin
        if (got !== exp) begin
            errors = errors + 1;
            $display("ERROR [%0s]: obtenido %h, esperado %h", name, got, exp);
        end
    end
endtask

// Un ciclo: aplica una instruccion en EX/MEM, espera el flanco y compara MEM/WB
task automatic step(input en, input mr, input mw, input [2:0] f3, input [31:0] addr, input [31:0] wdata,
                    input [31:0] pc, input [4:0] rd, input vld, input ierr, input rw, input m2r, input hlt,
                    input string name);
    reg in_range;
    begin
        enable = en;
        x_mr = mr; x_mw = mw; x_f3 = f3; x_result = addr; x_store = wdata;
        x_pc = pc; x_rd = rd; x_valid = vld; x_ierr = ierr; x_rw = rw; x_m2r = m2r; x_halt = hlt;
        in_range = (addr < NBYTES);
        if (en) begin
            e_result = addr;
            e_data   = (mr && in_range) ? ref_load(addr, f3) : 32'd0;
            e_pc = pc; e_rd = rd; e_valid = vld; e_ierr = ierr;
            e_derr   = (mr || mw) && !in_range;
            e_rw = rw; e_m2r = m2r; e_halt = hlt;
        end
        @(posedge clock); #1;
        if (en && mw && in_range) ref_store(addr, wdata, f3);
        check_outputs(name);
    end
endtask

task automatic store(input [2:0] f3, input [31:0] addr, input [31:0] wdata, input string name);
    step(1, 0, 1, f3, addr, wdata, 32'h100, 5'd0, 1, 0, 0, 0, 0, name);
endtask

task automatic load(input [2:0] f3, input [31:0] addr, input string name);
    step(1, 1, 0, f3, addr, 32'd0, 32'h104, 5'd7, 1, 0, 1, 1, 0, name);
endtask

task automatic check_memory(input string name);
    integer j;
    begin
        for (j = 0; j < NBYTES / 4; j = j + 1) begin
            dbg_addr = j; #1;
            if (dbg_data !== {ref_mem[4*j + 3], ref_mem[4*j + 2], ref_mem[4*j + 1], ref_mem[4*j]}) begin
                errors = errors + 1;
                if (errors <= 10) $display("ERROR [%0s]: palabra %0d = %h", name, j, dbg_data);
            end
        end
    end
endtask

function automatic [31:0] rand_addr(input [2:0] f3);
    reg [31:0] a;
    begin
        case ($urandom % 10)
            0:       a = 1024 + ($urandom % 3000);               // fuera de rango
            1:       a = 32'h8000_0000 | (($urandom % 64) * 4);  // muy fuera de rango
            default: a = $urandom % NBYTES;
        endcase
        if (f3[1:0] == 2'b10) a = a & ~32'd3;
        else if (f3[1:0] == 2'b01) a = a & ~32'd1;
        rand_addr = a;
    end
endfunction

// ---------------- secuencia principal ----------------
reg [2:0] f3r;
reg [31:0] ar;

initial begin
    for (i = 0; i < NBYTES + 4; i = i + 1) ref_mem[i] = 8'd0;

    #12; rst_n = 1'b1;
    @(posedge clock); #1;

    // ---------- 1) dirigidos ----------
    store(3'b010, 32'd0, 32'h1122_3344, "sw");
    load (3'b010, 32'd0, "lw");        expect32("lw",  o_data, 32'h1122_3344);
    load (3'b000, 32'd0, "lb +0");     expect32("lb 0", o_data, 32'h0000_0044);
    load (3'b000, 32'd1, "lb +1");     expect32("lb 1", o_data, 32'h0000_0033);
    load (3'b000, 32'd3, "lb +3");     expect32("lb 3", o_data, 32'h0000_0011);

    store(3'b001, 32'd2, 32'h0000_BEEF, "sh en +2");
    load (3'b010, 32'd0, "lw tras sh"); expect32("sh no pisa +0/+1", o_data, 32'hBEEF_3344);
    load (3'b001, 32'd2, "lh");        expect32("lh con signo",  o_data, 32'hFFFF_BEEF);
    load (3'b101, 32'd2, "lhu");       expect32("lhu sin signo", o_data, 32'h0000_BEEF);

    store(3'b000, 32'd3, 32'h0000_0080, "sb en +3");
    load (3'b000, 32'd3, "lb");        expect32("lb con signo",  o_data, 32'hFFFF_FF80);
    load (3'b100, 32'd3, "lbu");       expect32("lbu sin signo", o_data, 32'h0000_0080);
    load (3'b010, 32'd0, "lw tras sb"); expect32("sb solo +3",   o_data, 32'h80EF_3344);

    // Fuera de rango: la escritura se ignora, la lectura da 0 y marca error
    store(3'b010, 32'd1024, 32'hDEAD_BEEF, "sw fuera");
    expect32("dmem_err sw fuera", {31'd0, o_derr}, 32'd1);
    load (3'b010, 32'd1024, "lw fuera");
    expect32("lw fuera = 0", o_data, 32'd0);
    expect32("dmem_err lw fuera", {31'd0, o_derr}, 32'd1);
    load (3'b010, 32'h8000_0000, "lw muy fuera");
    expect32("dmem_err muy fuera", {31'd0, o_derr}, 32'd1);
    load (3'b010, 32'd1020, "lw ultima palabra");
    expect32("dmem_err ultima palabra", {31'd0, o_derr}, 32'd0);

    // Instruccion sin acceso a memoria: no hay error aunque la "direccion" sea cualquiera
    step(1, 0, 0, 3'b000, 32'hFFFF_FFFF, 32'd0, 32'h200, 5'd3, 1, 0, 1, 0, 0, "ALU con valor grande");
    expect32("sin acceso no hay error", {31'd0, o_derr}, 32'd0);

    // Paso de campos: halt e imem_err
    step(1, 0, 0, 3'b000, 32'd0, 32'd0, 32'h300, 5'd0, 1, 1, 0, 0, 1, "halt + imem_err");
    expect32("halt viaja", {31'd0, o_halt}, 32'd1);
    expect32("imem_err viaja", {31'd0, o_ierr}, 32'd1);

    // enable = 0: no escribe y MEM/WB queda congelado
    step(0, 0, 1, 3'b010, 32'd8, 32'hCAFE_F00D, 32'h400, 5'd9, 1, 0, 1, 0, 0, "sw con enable=0");
    load (3'b010, 32'd8, "lw tras sw congelado");
    expect32("sw con enable=0 no escribio", o_data, 32'd0);

    // reset asincronico: limpia MEM/WB, la memoria no se toca
    rst_n = 1'b0; #1;
    expect32("reset result",   o_result, 32'd0);
    expect32("reset valid",    {31'd0, o_valid}, 32'd0);
    expect32("reset reg_write", {31'd0, o_rw}, 32'd0);
    expect32("reset halt",     {31'd0, o_halt}, 32'd0);
    rst_n = 1'b1;
    e_result = 0; e_data = 0; e_pc = 0; e_rd = 0; e_valid = 0; e_ierr = 0;
    e_derr = 0; e_rw = 0; e_m2r = 0; e_halt = 0;
    check_outputs("tras reset");
    check_memory("memoria tras dirigidos");

    // ---------- 2) aleatorio ----------
    for (n = 0; n < 20000; n = n + 1) begin
        case ($urandom % 5)
            0, 1: begin     // store
                f3r = ($urandom % 3);
                ar  = rand_addr(f3r);
                step(($urandom % 8) != 0, 0, 1, f3r, ar, $urandom, $urandom, $urandom % 32,
                     $urandom % 2, $urandom % 2, $urandom % 2, $urandom % 2, $urandom % 2, "rnd store");
            end
            2, 3: begin     // load
                case ($urandom % 5)
                    0: f3r = 3'b000;  1: f3r = 3'b001;  2: f3r = 3'b010;
                    3: f3r = 3'b100;  default: f3r = 3'b101;
                endcase
                ar = rand_addr(f3r);
                step(($urandom % 8) != 0, 1, 0, f3r, ar, $urandom, $urandom, $urandom % 32,
                     $urandom % 2, $urandom % 2, $urandom % 2, $urandom % 2, $urandom % 2, "rnd load");
            end
            default: begin  // sin acceso a memoria
                step(($urandom % 8) != 0, 0, 0, $urandom % 8, $urandom, $urandom, $urandom, $urandom % 32,
                     $urandom % 2, $urandom % 2, $urandom % 2, $urandom % 2, $urandom % 2, "rnd sin acceso");
            end
        endcase
    end
    check_memory("memoria tras aleatorio");

    // ---------- resultado ----------
    if (errors == 0) $display("mem_stage_tb: TEST PASSED");
    else             $display("mem_stage_tb: TEST FAILED - HUBO %0d ERRORES", errors);
    $finish;
end

// Corte de seguridad
initial begin
    #50000000;
    $display("mem_stage_tb: TIMEOUT");
    $finish;
end

endmodule
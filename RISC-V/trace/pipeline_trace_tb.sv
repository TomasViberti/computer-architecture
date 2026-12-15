`timescale 1ns / 1ps
// Traza del pipeline: despues de cada flanco guarda las 18 palabras de latch (las que lee la
// Debug Unit), el PC de salida y los contadores. tests/check_trace.py las compara con pipeline_sim.py.
module pipeline_trace_tb;
localparam PROG_LEN   = 256;
localparam MAX_CYCLES = 3000;
localparam RUTA_PROGRAMA = "F:/FACULTAD/5to/ArqDeComp/computer-architecture/RISC-V/scripts/machine_code.txt";
localparam RUTA_TRAZA    = "F:/FACULTAD/5to/ArqDeComp/computer-architecture/RISC-V/scripts/rtl_trace.txt";

reg         clock = 1'b0;
always #5 clock = ~clock;
reg         rst_n = 1'b0, enable = 1'b0, we = 1'b0;
reg  [7:0]  waddr = 0;
reg  [31:0] wdata = 0;
reg  [1:0]  lsel  = 0;
reg  [2:0]  lword = 0;
wire [31:0] pc, dbg_reg, dbg_mem, ldata;
wire        halt, retire, imem_err, dmem_err;
reg  [31:0] prog [0:PROG_LEN-1];
integer     k, fd, cycles, r, n, idx, ret;
reg [31:0]  palabra;
reg [8*256-1:0] linea;

pipeline dut (
    .clock(clock), .i_rst_n(rst_n), .i_enable(enable),
    .i_imem_write_enable(we), .i_imem_write_addr(waddr), .i_imem_write_data(wdata),
    .o_pc(pc), .o_halt(halt), .o_retire(retire),
    .o_imem_addr_error(imem_err), .o_dmem_addr_error(dmem_err),
    .i_debug_reg_addr(5'd0), .o_debug_reg_data(dbg_reg),
    .i_debug_mem_addr(8'd0), .o_debug_mem_data(dbg_mem),
    .i_debug_latch_sel(lsel), .i_debug_latch_word(lword), .o_debug_latch_data(ldata)
);

task write_word(input [7:0] a, input [31:0] d);
    begin
        @(negedge clock);
        waddr = a; wdata = d; we = 1'b1;
        @(posedge clock);
        #1 we = 1'b0;
    end
endtask

// Una linea: ciclo, halt, PC y las 18 palabras de latch (hex). Se llama con enable = 0
// (el pipeline queda quieto mientras se leen las palabras una por una)
task dump_line;
    integer s, w, nw;
    begin
        $fwrite(fd, "%0d %0d %08h", cycles, halt, pc);
        for (s = 0; s < 4; s = s + 1) begin
            nw = (s == 1) ? 6 : 4;
            for (w = 0; w < nw; w = w + 1) begin
                lsel = s[1:0]; lword = w[2:0]; #1;
                $fwrite(fd, " %08h", ldata);
            end
        end
        $fwrite(fd, "\n");
    end
endtask

initial begin
    for (k = 0; k < PROG_LEN; k = k + 1) prog[k] = 32'h0000000B;
    fd = $fopen(RUTA_PROGRAMA, "r");
    if (fd == 0) begin $display("ERROR: no se pudo abrir %0s", RUTA_PROGRAMA); $finish; end
    r = $fgets(linea, fd);
    while (r != 0) begin
        n = $sscanf(linea, "prog[%d] = 32'h%h;", idx, palabra);
        if (n == 2 && idx >= 0 && idx < PROG_LEN) prog[idx] = palabra;
        r = $fgets(linea, fd);
    end
    $fclose(fd);
    #50;
    for (k = 0; k < PROG_LEN; k = k + 1) write_word(k[7:0], prog[k]);
    fd = $fopen(RUTA_TRAZA, "w");
    if (fd == 0) begin $display("ERROR: no se pudo abrir %0s", RUTA_TRAZA); $finish; end
    @(negedge clock); rst_n = 1'b1;
    @(negedge clock);
    cycles = 0;
    dump_line;                                 // ciclo 0: recien salido del reset
    // Un flanco por vez: enable = 1 durante un solo flanco, como el STEP de la Debug Unit
    while (!halt && cycles < MAX_CYCLES) begin
        @(negedge clock); enable = 1'b1;
        @(posedge clock); #1 enable = 1'b0;
        cycles = cycles + 1;
        dump_line;
    end
    if (halt) begin                            // el HALT esta en MEM/WB: un flanco mas, como en RUN
        @(negedge clock); enable = 1'b1;
        @(posedge clock); #1 enable = 1'b0;
        cycles = cycles + 1;
        dump_line;
    end
    $fclose(fd);
    $display("Traza escrita en %0s: %0d ciclos", RUTA_TRAZA, cycles);
    $finish;
end
endmodule

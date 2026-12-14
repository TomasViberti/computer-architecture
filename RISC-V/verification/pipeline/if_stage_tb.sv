`timescale 1ns / 1ps

module if_stage_tb;

localparam DEPTH     = 16;                  // chica, para probar fuera de rango
localparam ADDR_BITS = $clog2(DEPTH);
localparam [31 : 0] NOP  = 32'h00000013;
localparam [31 : 0] HALT = 32'h0000000B;

reg                    clock       = 1'b0;
reg                    rst_n       = 1'b0;
reg                    enable      = 1'b0;
reg                    stall       = 1'b0;
reg                    flush       = 1'b0;
reg                    redirect    = 1'b0;
reg  [31 : 0]          redirect_pc = 32'd0;
reg                    halted      = 1'b1;
reg                    we          = 1'b0;
reg  [ADDR_BITS-1 : 0] waddr       = 0;
reg  [31 : 0]          wdata       = 32'd0;

wire [31 : 0] id_pc;
wire [31 : 0] id_pc4;
wire [31 : 0] id_instr;
wire          id_valid;
wire          id_err;
wire [31 : 0] fetch_pc;

if_stage #(
    .IMEM_DEPTH (DEPTH)
) dut (
    .clock               (clock       ),
    .i_rst_n             (rst_n       ),
    .i_enable            (enable      ),
    .i_stall             (stall       ),
    .i_flush             (flush       ),
    .i_redirect          (redirect    ),
    .i_redirect_pc       (redirect_pc ),
    .i_halted            (halted      ),
    .i_imem_write_enable (we          ),
    .i_imem_write_addr   (waddr       ),
    .i_imem_write_data   (wdata       ),
    .o_ifid_pc           (id_pc       ),
    .o_ifid_pc_plus4     (id_pc4      ),
    .o_ifid_instr        (id_instr    ),
    .o_ifid_valid        (id_valid    ),
    .o_ifid_imem_err     (id_err      ),
    .o_fetch_pc          (fetch_pc    )
);

always #5 clock = ~clock;

integer errors = 0;
integer i;

// Palabra n del programa de prueba (cada una distinta, no se decodifican)
function [31 : 0] word(input integer n);
    begin
        word = 32'hA0000000 + n;
    end
endfunction

task step;
    begin
        @(posedge clock);
        #1;
    end
endtask

// IF/ID con una instruccion valida
task automatic expect_ifid(input [31 : 0] e_pc, input [31 : 0] e_instr, input e_err, input string name);
    begin
        if (id_valid !== 1'b1 || id_pc !== e_pc || id_pc4 !== (e_pc + 32'd4) ||
            id_instr !== e_instr || id_err !== e_err) begin
            errors = errors + 1;
            $display("ERROR [%0s]: IF/ID valid=%b pc=%h pc+4=%h instr=%h err=%b | esperado pc=%h instr=%h err=%b",
                     name, id_valid, id_pc, id_pc4, id_instr, id_err, e_pc, e_instr, e_err);
        end
    end
endtask

// IF/ID con una burbuja
task automatic expect_bubble(input string name);
    begin
        if (id_valid !== 1'b0 || id_instr !== NOP || id_err !== 1'b0) begin
            errors = errors + 1;
            $display("ERROR [%0s]: se esperaba burbuja y hay valid=%b instr=%h err=%b",
                     name, id_valid, id_instr, id_err);
        end
    end
endtask

task automatic expect_pc(input [31 : 0] e_pc, input string name);
    begin
        if (dut.u_pc.o_current_pc !== e_pc) begin
            errors = errors + 1;
            $display("ERROR [%0s]: PC=%h, esperado %h", name, dut.u_pc.o_current_pc, e_pc);
        end
        if (fetch_pc !== e_pc) begin
            errors = errors + 1;
            $display("ERROR [%0s]: o_fetch_pc=%h, esperado %h", name, fetch_pc, e_pc);
        end
    end
endtask

initial begin
    // ---------- carga del programa (con el reset activo) ----------
    rst_n = 1'b0; halted = 1'b1; enable = 1'b0;
    repeat (2) step;
    for (i = 0; i < DEPTH; i = i + 1) begin
        we = 1'b1; waddr = i; wdata = word(i);
        step;
    end
    we = 1'b0;

    // T1: estado de reset
    expect_bubble("T1 reset");
    expect_pc(32'h0, "T1 reset");

    // T2: busqueda secuencial
    halted = 1'b0; rst_n = 1'b1; enable = 1'b1;
    step; expect_ifid(32'h00, word(0), 1'b0, "T2 fetch 0");
    step; expect_ifid(32'h04, word(1), 1'b0, "T2 fetch 1");
    step; expect_ifid(32'h08, word(2), 1'b0, "T2 fetch 2");
    expect_pc(32'h0C, "T2 PC");

    // T3: stall. IF/ID y PC se mantienen, y despues no se saltea ninguna palabra
    stall = 1'b1;
    step; step;
    expect_ifid(32'h08, word(2), 1'b0, "T3 stall mantiene IF/ID");
    expect_pc(32'h0C, "T3 stall mantiene PC");
    stall = 1'b0;
    step; expect_ifid(32'h0C, word(3), 1'b0, "T3 continua tras el stall");

    // T4: flush. Se descarta lo que se buscaba y el PC sigue avanzando
    flush = 1'b1;
    step;
    flush = 1'b0;
    expect_bubble("T4 flush");
    expect_pc(32'h14, "T4 el PC avanza igual");
    step; expect_ifid(32'h14, word(5), 1'b0, "T4 la palabra 4 se perdio");

    // T5: salto (redirect + flush, como lo hace la hazard_unit)
    redirect = 1'b1; redirect_pc = 32'h10; flush = 1'b1;
    step;
    redirect = 1'b0; flush = 1'b0;
    expect_bubble("T5 salto");
    expect_pc(32'h10, "T5 PC = destino");
    step; expect_ifid(32'h10, word(4), 1'b0, "T5 busca en el destino");

    // T6: frenado por HALT (stall + flush) y el salto gana al stall
    stall = 1'b1; flush = 1'b1;
    step; step; step;
    expect_bubble("T6 halt-hold");
    expect_pc(32'h14, "T6 el PC se mantiene");
    redirect = 1'b1; redirect_pc = 32'h08;
    step;
    redirect = 1'b0;
    expect_bubble("T6 salto con stall");
    expect_pc(32'h08, "T6 el salto gana al stall");
    stall = 1'b0; flush = 1'b0;
    step; expect_ifid(32'h08, word(2), 1'b0, "T6 reanuda");

    // T7: enable = 0 congela todo, aunque haya flush y salto
    enable = 1'b0; redirect = 1'b1; redirect_pc = 32'h20; flush = 1'b1;
    step; step;
    expect_ifid(32'h08, word(2), 1'b0, "T7 enable=0 mantiene IF/ID");
    expect_pc(32'h0C, "T7 enable=0 mantiene PC");
    redirect = 1'b0; flush = 1'b0; enable = 1'b1;
    step; expect_ifid(32'h0C, word(3), 1'b0, "T7 reanuda");

    // T8: direccion fuera de rango -> HALT con error
    redirect = 1'b1; redirect_pc = DEPTH * 4; flush = 1'b1;
    step;
    redirect = 1'b0; flush = 1'b0;
    expect_pc(DEPTH * 4, "T8 PC fuera de rango");
    step; expect_ifid(DEPTH * 4, HALT, 1'b1, "T8 HALT con error");

    // T9: no se puede escribir la memoria de programa con el procesador andando
    we = 1'b1; waddr = 1; wdata = 32'hDEADBEEF;
    redirect = 1'b1; redirect_pc = 32'h04; flush = 1'b1;
    step;
    we = 1'b0; redirect = 1'b0; flush = 1'b0;
    step; expect_ifid(32'h04, word(1), 1'b0, "T9 escritura ignorada con halted=0");

    // T10: reset asincronico (fuera de flanco)
    #2;
    rst_n = 1'b0;
    #1;
    expect_bubble("T10 reset asincronico");
    expect_pc(32'h0, "T10 reset asincronico");

    // ---------- resultado ----------
    if (errors == 0) $display("if_stage_tb: TODO OK");
    else             $display("if_stage_tb: HUBO %0d ERRORES", errors);
    $finish;
end

// Corte de seguridad
initial begin
    #100000;
    $display("if_stage_tb: TIMEOUT");
    $finish;
end

endmodule
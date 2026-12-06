`timescale 1ns / 1ps

module forwarding_unit_tb;

localparam [1 : 0] NONE  = 2'b00;
localparam [1 : 0] EXMEM = 2'b01;
localparam [1 : 0] MEMWB = 2'b10;

reg  [4 : 0] rs1, rs2, ex_rd, wb_rd;
reg          ex_w, wb_w;
wire [1 : 0] fa, fb;

forwarding_unit dut (
    .i_idex_rs1         (rs1    ),
    .i_idex_rs2         (rs2    ),
    .i_exmem_rd         (ex_rd  ),
    .i_exmem_reg_write  (ex_w   ),
    .i_memwb_rd         (wb_rd  ),
    .i_memwb_reg_write  (wb_w   ),
    .o_forward_a        (fa     ),
    .o_forward_b        (fb     )
);

integer errors = 0;
integer a, b, c, d, w;

// Referencia: se asigna de menor a mayor prioridad, la ultima asignacion gana
function [1 : 0] expected(input [4 : 0] rs, input [4 : 0] e_rd, input e_w,
                          input [4 : 0] w_rd, input w_w);
    begin
        expected = NONE;
        if (w_w && (w_rd != 0) && (w_rd == rs)) expected = MEMWB;
        if (e_w && (e_rd != 0) && (e_rd == rs)) expected = EXMEM;
    end
endfunction

task automatic set(input [4 : 0] i_rs1, input [4 : 0] i_rs2,
                   input [4 : 0] i_ex_rd, input i_ex_w,
                   input [4 : 0] i_wb_rd, input i_wb_w);
    begin
        rs1 = i_rs1; rs2 = i_rs2; ex_rd = i_ex_rd; ex_w = i_ex_w; wb_rd = i_wb_rd; wb_w = i_wb_w;
        #1;
    end
endtask

task automatic check(input [1 : 0] e_a, input [1 : 0] e_b, input string name);
    begin
        if (fa !== e_a || fb !== e_b) begin
            errors = errors + 1;
            $display("ERROR [%0s]: forward_a=%b forward_b=%b | esperado a=%b b=%b", name, fa, fb, e_a, e_b);
        end
    end
endtask

initial begin
    // ---------- casos dirigidos ----------
    set(1, 2, 5, 1, 6, 1);   check(NONE,  NONE,  "nada coincide");
    set(1, 2, 1, 1, 6, 1);   check(EXMEM, NONE,  "A desde EX/MEM");
    set(1, 2, 5, 1, 2, 1);   check(NONE,  MEMWB, "B desde MEM/WB");
    set(1, 2, 2, 1, 1, 1);   check(MEMWB, EXMEM, "A desde MEM/WB y B desde EX/MEM");
    set(1, 2, 1, 1, 1, 1);   check(EXMEM, NONE,  "prioridad de EX/MEM sobre MEM/WB");
    set(3, 3, 3, 1, 3, 1);   check(EXMEM, EXMEM, "rs1 = rs2, gana EX/MEM");
    set(3, 3, 5, 1, 3, 1);   check(MEMWB, MEMWB, "rs1 = rs2, solo MEM/WB");
    set(0, 0, 0, 1, 0, 1);   check(NONE,  NONE,  "x0 nunca se adelanta");
    set(1, 2, 1, 0, 1, 0);   check(NONE,  NONE,  "sin reg_write no se adelanta");
    set(1, 2, 1, 0, 1, 1);   check(MEMWB, NONE,  "EX/MEM sin reg_write cede a MEM/WB");
    set(31, 30, 31, 1, 30, 1); check(EXMEM, MEMWB, "registros altos");

    // ---------- prueba exhaustiva ----------
    for (a = 0; a < 8; a = a + 1)
        for (b = 0; b < 8; b = b + 1)
            for (c = 0; c < 8; c = c + 1)
                for (d = 0; d < 8; d = d + 1)
                    for (w = 0; w < 4; w = w + 1) begin
                        set(a, b, c, w[0], d, w[1]);
                        if (fa !== expected(a, c, w[0], d, w[1]) ||
                            fb !== expected(b, c, w[0], d, w[1])) begin
                            errors = errors + 1;
                            if (errors <= 10)
                                $display("ERROR exhaustivo: rs1=%0d rs2=%0d ex_rd=%0d ex_w=%b wb_rd=%0d wb_w=%b -> a=%b b=%b",
                                         a, b, c, w[0], d, w[1], fa, fb);
                        end
                    end

    // ---------- resultado ----------
    if (errors == 0) $display("forwarding_unit_tb: TEST PASSED");
    else             $display("forwarding_unit_tb: TEST FAILED - HUBO %0d ERRORES", errors);
    $finish;
end

// Corte de seguridad
initial begin
    #2000000;
    $display("forwarding_unit_tb: TIMEOUT");
    $finish;
end

endmodule
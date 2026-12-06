`timescale 1ns / 1ps

/* Testbench autoverificable de hazard_unit.
   Archivos a incluir en la simulacion: hazard_unit.v, hazard_unit_tb.sv.
   Termina con "TODO OK" o con la cantidad de errores y el detalle.

   1) Casos dirigidos (valores esperados escritos a mano).
   2) Exhaustivo de la parte combinacional, con y sin HALT retenido.
   3) Aleatorio secuencial (100.000 ciclos, con enable y reset al azar)
      contra un modelo de referencia. */

module hazard_unit_tb;

reg         clock    = 1'b0;
reg         clk_en   = 1'b1;
reg         rst_n    = 1'b0;
reg         enable   = 1'b1;
reg  [4:0]  id_rs1   = 0, id_rs2 = 0, idex_rd = 0;
reg         uses1    = 0, uses2 = 0, id_halt = 0;
reg         mem_read = 0, redirect = 0;
wire        if_stall, if_flush, id_bubble, id_flush;

hazard_unit dut (
    .clock              (clock      ),
    .i_rst_n            (rst_n      ),
    .i_enable           (enable     ),
    .i_id_rs1           (id_rs1     ),
    .i_id_rs2           (id_rs2     ),
    .i_id_uses_rs1      (uses1      ),
    .i_id_uses_rs2      (uses2      ),
    .i_id_halt          (id_halt    ),
    .i_idex_mem_read    (mem_read   ),
    .i_idex_rd          (idex_rd    ),
    .i_ex_redirect      (redirect   ),
    .o_if_stall         (if_stall   ),
    .o_if_flush         (if_flush   ),
    .o_id_bubble        (id_bubble  ),
    .o_id_flush         (id_flush   )
);

always #5 if (clk_en) clock = ~clock;

integer errors = 0;
integer k, s, n;

// ---------------- modelo de referencia ----------------
reg m_seen;
always @(posedge clock or negedge rst_n) begin
    if (!rst_n)                                m_seen <= 1'b0;
    else if (enable && id_halt && !redirect)   m_seen <= 1'b1;
end

// Devuelve {if_stall, if_flush, id_bubble, id_flush}
function automatic [3:0] expected(input mr, input [4:0] rd, input [4:0] r1, input [4:0] r2,
                                  input u1, input u2, input rdir, input hlt, input seen);
    reg lu, hh;
    begin
        lu = mr && (rd != 0) && ((u1 && (rd == r1)) || (u2 && (rd == r2)));
        hh = (hlt && !rdir) || seen;
        expected = {lu || hh, rdir || hh, lu, rdir};
    end
endfunction

// ---------------- tareas ----------------
task automatic drive(input mr, input [4:0] rd, input [4:0] r1, input [4:0] r2,
                     input u1, input u2, input rdir, input hlt);
    begin
        mem_read = mr; idex_rd = rd; id_rs1 = r1; id_rs2 = r2;
        uses1 = u1; uses2 = u2; redirect = rdir; id_halt = hlt;
        #1;
    end
endtask

task automatic tick;
    begin
        @(posedge clock);
        #1;
    end
endtask

task automatic expect4(input string name, input s_, input f_, input b_, input fl_);
    begin
        if ({if_stall, if_flush, id_bubble, id_flush} !== {s_, f_, b_, fl_}) begin
            errors = errors + 1;
            $display("ERROR [%0s]: stall=%b flush=%b bubble=%b id_flush=%b | esperado %b%b%b%b",
                     name, if_stall, if_flush, id_bubble, id_flush, s_, f_, b_, fl_);
        end
    end
endtask

task automatic check_model(input string name);
    reg [3:0] e;
    begin
        e = expected(mem_read, idex_rd, id_rs1, id_rs2, uses1, uses2, redirect, id_halt, m_seen);
        if ({if_stall, if_flush, id_bubble, id_flush} !== e) begin
            errors = errors + 1;
            if (errors <= 10)
                $display("ERROR [%0s]: mr=%b rd=%0d rs1=%0d rs2=%0d u1=%b u2=%b rdir=%b hlt=%b seen=%b | obtenido %b%b%b%b esperado %b",
                         name, mem_read, idex_rd, id_rs1, id_rs2, uses1, uses2, redirect, id_halt, m_seen,
                         if_stall, if_flush, id_bubble, id_flush, e);
        end
    end
endtask

task automatic do_reset;
    begin
        rst_n = 1'b0; #2; rst_n = 1'b1; #1;
    end
endtask

// ---------------- secuencia principal ----------------
initial begin
    // Reset inicial
    #12; rst_n = 1'b1;
    tick;

    // ---------- 1) dirigidos ----------
    //     mr rd r1 r2 u1 u2 rdir hlt
    drive(0, 0, 0, 0, 0, 0, 0, 0);     expect4("sin hazard",             0, 0, 0, 0);
    drive(1, 5, 5, 2, 1, 0, 0, 0);     expect4("load-use por rs1",       1, 0, 1, 0);
    drive(1, 5, 1, 5, 0, 1, 0, 0);     expect4("load-use por rs2",       1, 0, 1, 0);
    drive(1, 5, 5, 5, 0, 0, 0, 0);     expect4("rs no usado (lui/jal)",  0, 0, 0, 0);
    drive(1, 5, 5, 2, 0, 1, 0, 0);     expect4("coincide rs1 pero solo usa rs2", 0, 0, 0, 0);
    drive(1, 0, 0, 0, 1, 1, 0, 0);     expect4("load a x0 no frena",     0, 0, 0, 0);
    drive(0, 5, 5, 5, 1, 1, 0, 0);     expect4("no es load",             0, 0, 0, 0);
    drive(1, 5, 4, 3, 1, 1, 0, 0);     expect4("load sin coincidencia",  0, 0, 0, 0);
    drive(0, 0, 0, 0, 0, 0, 1, 0);     expect4("redirect",               0, 1, 0, 1);

    // HALT en ID: frena y descarta lo que viene; se retiene
    drive(0, 0, 0, 0, 0, 0, 0, 1);     expect4("HALT en ID",             1, 1, 0, 0);
    tick;
    drive(0, 0, 0, 0, 0, 0, 0, 0);     expect4("HALT retenido (+1)",     1, 1, 0, 0);
    tick; tick;                        expect4("HALT retenido (+3)",     1, 1, 0, 0);
    rst_n = 1'b0; #1; rst_n = 1'b1;    expect4("reset libera el HALT",   0, 0, 0, 0);

    // HALT con redirect en el mismo ciclo: no es valido, no se retiene
    drive(0, 0, 0, 0, 0, 0, 1, 1);     expect4("HALT + redirect",        0, 1, 0, 1);
    tick;
    drive(0, 0, 0, 0, 0, 0, 0, 0);     expect4("redirect cancelo HALT",  0, 0, 0, 0);

    // HALT con enable = 0: no se retiene
    enable = 1'b0;
    drive(0, 0, 0, 0, 0, 0, 0, 1);     expect4("HALT con enable=0",      1, 1, 0, 0);
    tick;
    enable = 1'b0;
    drive(0, 0, 0, 0, 0, 0, 0, 0);     expect4("enable=0 no retuvo HALT",0, 0, 0, 0);
    enable = 1'b1;

    // ---------- 2) exhaustivo combinacional ----------
    clk_en = 1'b0;                     // reloj frenado: el estado no cambia
    for (s = 0; s < 2; s = s + 1) begin
        clk_en = 1'b1;
        drive(0, 0, 0, 0, 0, 0, 0, 0);
        do_reset;
        if (s == 1) begin              // dejar el HALT retenido
            drive(0, 0, 0, 0, 0, 0, 0, 1);
            tick;
            drive(0, 0, 0, 0, 0, 0, 0, 0);
        end
        clk_en = 1'b0;
        for (k = 0; k < 2048; k = k + 1) begin
            drive(k[0], k[2:1], k[4:3], k[6:5], k[7], k[8], k[9], k[10]);
            check_model("exhaustivo");
        end
    end
    clk_en = 1'b1;
    drive(0, 0, 0, 0, 0, 0, 0, 0);
    do_reset;

    // ---------- 3) aleatorio secuencial ----------
    for (n = 0; n < 100000; n = n + 1) begin
        tick;
        rst_n  = ($urandom % 500) != 0;
        enable = ($urandom % 8) != 0;
        drive($urandom % 2, $urandom % 4, $urandom % 4, $urandom % 4,
              $urandom % 2, $urandom % 2, ($urandom % 8) == 0, ($urandom % 32) == 0);
        #2;
        check_model("aleatorio");
    end

    // ---------- resultado ----------
    if (errors == 0) $display("hazard_unit_tb: TEST PASSED");
    else             $display("hazard_unit_tb: TEST FAILED - HUBO %0d ERRORES", errors);
    $finish;
end

// Corte de seguridad
initial begin
    #100000000;
    $display("hazard_unit_tb: TIMEOUT");
    $finish;
end

endmodule
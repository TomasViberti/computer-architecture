`timescale 1ns / 1ps

module ex_stage_tb;

localparam [3 : 0] ALU_ADD = 4'b0000;
localparam [3 : 0] ALU_SUB = 4'b1000;

localparam [1 : 0] FWD_NONE  = 2'b00;
localparam [1 : 0] FWD_EXMEM = 2'b01;
localparam [1 : 0] FWD_MEMWB = 2'b10;

localparam [1 : 0] JUMP_JAL  = 2'b01;
localparam [1 : 0] JUMP_JALR = 2'b10;

reg           clock    = 1'b0;
reg           rst_n    = 1'b0;
reg           enable   = 1'b1;

reg  [31 : 0] pc, pc4, rs1_data, rs2_data, imm;
reg  [4 : 0]  rd;
reg  [2 : 0]  funct3;
reg           valid, err, rw, asrc, mr, mw, br, hlt;
reg  [3 : 0]  actrl;
reg  [1 : 0]  mtr, jmp;
reg  [1 : 0]  fwd_a, fwd_b;
reg  [31 : 0] fwd_ex, fwd_wb;

wire          redirect;
wire [31 : 0] redirect_pc;
wire [31 : 0] x_result, x_store, x_pc;
wire [4 : 0]  x_rd;
wire [2 : 0]  x_funct3;
wire          x_valid, x_err, x_rw, x_mr, x_mw, x_mtr, x_halt;

ex_stage dut (
    .clock                  (clock      ),
    .i_rst_n                (rst_n      ),
    .i_enable               (enable     ),
    .i_idex_pc              (pc         ),
    .i_idex_pc_plus4        (pc4        ),
    .i_idex_rs1_data        (rs1_data   ),
    .i_idex_rs2_data        (rs2_data   ),
    .i_idex_imm             (imm        ),
    .i_idex_rd              (rd         ),
    .i_idex_funct3          (funct3     ),
    .i_idex_valid           (valid      ),
    .i_idex_imem_err        (err        ),
    .i_idex_reg_write       (rw         ),
    .i_idex_alu_src         (asrc       ),
    .i_idex_alu_ctrl        (actrl      ),
    .i_idex_mem_read        (mr         ),
    .i_idex_mem_write       (mw         ),
    .i_idex_mem_to_reg      (mtr        ),
    .i_idex_branch          (br         ),
    .i_idex_jump            (jmp        ),
    .i_idex_halt            (hlt        ),
    .i_forward_a            (fwd_a      ),
    .i_forward_b            (fwd_b      ),
    .i_fwd_exmem_data       (fwd_ex     ),
    .i_fwd_memwb_data       (fwd_wb     ),
    .o_redirect             (redirect   ),
    .o_redirect_pc          (redirect_pc),
    .o_exmem_result         (x_result   ),
    .o_exmem_store_data     (x_store    ),
    .o_exmem_pc             (x_pc       ),
    .o_exmem_rd             (x_rd       ),
    .o_exmem_funct3         (x_funct3   ),
    .o_exmem_valid          (x_valid    ),
    .o_exmem_imem_err       (x_err      ),
    .o_exmem_reg_write      (x_rw       ),
    .o_exmem_mem_read       (x_mr       ),
    .o_exmem_mem_write      (x_mw       ),
    .o_exmem_mem_to_reg     (x_mtr      ),
    .o_exmem_halt           (x_halt     )
);

always #5 clock = ~clock;

integer errors = 0;

task step;
    begin
        @(posedge clock);
        #1;
    end
endtask

task automatic chk(input [31 : 0] got, input [31 : 0] exp, input string name);
    begin
        if (got !== exp) begin
            errors = errors + 1;
            $display("ERROR [%0s]: obtenido %h, esperado %h", name, got, exp);
        end
    end
endtask

// Entradas en reposo: una burbuja sin forwarding
task clear_in;
    begin
        pc = 0; pc4 = 0; rs1_data = 0; rs2_data = 0; imm = 0; rd = 0; funct3 = 0;
        valid = 0; err = 0; rw = 0; asrc = 0; mr = 0; mw = 0; br = 0; hlt = 0;
        actrl = ALU_ADD; mtr = 0; jmp = 0;
        fwd_a = FWD_NONE; fwd_b = FWD_NONE; fwd_ex = 0; fwd_wb = 0;
    end
endtask

task automatic expect_redirect(input e_red, input [31 : 0] e_pc, input string name);
    begin
        chk(redirect, e_red, {name, " redirect"});
        if (e_red) chk(redirect_pc, e_pc, {name, " destino"});
    end
endtask

initial begin
    // T1: estado de reset
    clear_in;
    repeat (2) step;
    chk(x_valid, 0, "T1 valid");
    chk(x_rw, 0, "T1 reg_write");
    chk(x_mw, 0, "T1 mem_write");
    chk(x_halt, 0, "T1 halt");
    rst_n = 1'b1;

    // T2: suma de dos registros
    clear_in; rs1_data = 10; rs2_data = 20; actrl = ALU_ADD; rd = 3; rw = 1; valid = 1;
    pc = 32'h20; pc4 = 32'h24; funct3 = 3'd0;
    step;
    chk(x_result, 30, "T2 result");
    chk(x_store, 20, "T2 store_data = rs2");
    chk(x_rd, 3, "T2 rd");
    chk(x_rw, 1, "T2 reg_write");
    chk(x_mtr, 0, "T2 mem_to_reg");
    chk(x_valid, 1, "T2 valid");
    chk(x_pc, 32'h20, "T2 pc");
    expect_redirect(0, 0, "T2");

    // T3: operando inmediato
    clear_in; rs1_data = 100; rs2_data = 999; imm = 5; asrc = 1; actrl = ALU_ADD; rw = 1; valid = 1;
    step;
    chk(x_result, 105, "T3 addi");

    // T4: forwarding
    clear_in; rs1_data = 1; rs2_data = 7; fwd_a = FWD_EXMEM; fwd_ex = 50; valid = 1;
    step;
    chk(x_result, 57, "T4a A desde EX/MEM");

    clear_in; rs1_data = 1; rs2_data = 7; fwd_b = FWD_MEMWB; fwd_wb = 100; valid = 1;
    step;
    chk(x_result, 101, "T4b B desde MEM/WB");

    clear_in; rs1_data = 1; rs2_data = 7; fwd_a = FWD_EXMEM; fwd_ex = 50;
    fwd_b = FWD_MEMWB; fwd_wb = 100; valid = 1;
    step;
    chk(x_result, 150, "T4c A desde EX/MEM y B desde MEM/WB");

    // store: el dato que se guarda es rs2 ya con forwarding
    clear_in; rs1_data = 32'h100; rs2_data = 0; imm = 8; asrc = 1; mw = 1; valid = 1;
    fwd_b = FWD_EXMEM; fwd_ex = 32'hABCD;
    step;
    chk(x_result, 32'h108, "T4d direccion del store");
    chk(x_store, 32'hABCD, "T4d store_data con forwarding");
    chk(x_mw, 1, "T4d mem_write");

    // con operando inmediato, el forwarding de B no afecta a la ALU
    clear_in; rs1_data = 10; rs2_data = 0; imm = 5; asrc = 1; valid = 1;
    fwd_b = FWD_EXMEM; fwd_ex = 999;
    step;
    chk(x_result, 15, "T4e alu_src ignora B");

    // T5: branches (ALU en resta)
    clear_in; actrl = ALU_SUB; br = 1; funct3 = 3'd0; rs1_data = 5; rs2_data = 5;
    imm = 32'h10; pc = 32'h40; pc4 = 32'h44; valid = 1;
    step;
    expect_redirect(1, 32'h50, "T5 beq tomado");
    chk(x_rw, 0, "T5 un branch no escribe registro");

    rs2_data = 6; step;
    expect_redirect(0, 0, "T5 beq no tomado");

    funct3 = 3'd1;                                   // bne
    step;
    expect_redirect(1, 32'h50, "T5 bne tomado");

    rs2_data = 5; step;
    expect_redirect(0, 0, "T5 bne no tomado");

    funct3 = 3'd0; rs1_data = 1; rs2_data = 5; fwd_a = FWD_EXMEM; fwd_ex = 5;
    step;
    expect_redirect(1, 32'h50, "T5 beq usa el operando adelantado");

    clear_in; actrl = ALU_SUB; br = 1; funct3 = 3'd1; rs1_data = 1; rs2_data = 0;
    imm = 32'hFFFFFFF8; pc = 32'h68; pc4 = 32'h6C; valid = 1;
    step;
    expect_redirect(1, 32'h60, "T5 salto hacia atras");

    // el branch compara los operandos, no depende de lo que haga la ALU
    clear_in; actrl = ALU_ADD; br = 1; funct3 = 3'd0; rs1_data = 5; rs2_data = 5;
    imm = 32'h10; pc = 32'h40; pc4 = 32'h44; valid = 1;
    step;
    expect_redirect(1, 32'h50, "T5 beq no depende de la ALU");

    // sin branch ni jump no hay salto, aunque la ALU de Zero = 1
    clear_in; actrl = ALU_SUB; rs1_data = 7; rs2_data = 7; valid = 1;
    step;
    expect_redirect(0, 0, "T5 sin branch no hay salto");

    // T6: jal
    clear_in; jmp = JUMP_JAL; mtr = 2'b10; rw = 1; rd = 23; imm = 12;
    pc = 32'h74; pc4 = 32'h78; valid = 1;
    step;
    expect_redirect(1, 32'h80, "T6 jal");
    chk(x_result, 32'h78, "T6 jal guarda PC + 4");
    chk(x_mtr, 0, "T6 jal mem_to_reg");
    chk(x_rd, 23, "T6 jal rd");

    // T7: jalr (destino = rs1 + imm con el bit 0 en cero)
    clear_in; jmp = JUMP_JALR; mtr = 2'b10; rw = 1; asrc = 1; rd = 26;
    rs1_data = 32'h95; imm = 0; pc = 32'h84; pc4 = 32'h88; valid = 1;
    step;
    expect_redirect(1, 32'h94, "T7 jalr");
    chk(x_result, 32'h88, "T7 jalr guarda PC + 4");

    fwd_a = FWD_EXMEM; fwd_ex = 32'h201; imm = 4;
    step;
    expect_redirect(1, 32'h204, "T7 jalr con forwarding");

    // T8: load (la ALU calcula la direccion)
    clear_in; mr = 1; mtr = 2'b01; rw = 1; asrc = 1; rs1_data = 32'h20; imm = 4;
    funct3 = 3'd2; rd = 15; valid = 1;
    step;
    chk(x_result, 32'h24, "T8 direccion del load");
    chk(x_mtr, 1, "T8 mem_to_reg");
    chk(x_mr, 1, "T8 mem_read");
    chk(x_funct3, 2, "T8 funct3");

    // T9: HALT y error de memoria de programa
    clear_in; hlt = 1; valid = 1; pc = 32'h9C; pc4 = 32'hA0;
    step;
    chk(x_halt, 1, "T9 halt");
    chk(x_pc, 32'h9C, "T9 pc del HALT");
    expect_redirect(0, 0, "T9");
    chk(x_rw, 0, "T9 halt sin escritura");

    err = 1;
    step;
    chk(x_err, 1, "T9 el error viaja");

    // T10: enable = 0 congela el EX/MEM
    clear_in; rs1_data = 1; rs2_data = 2; rd = 4; rw = 1; valid = 1;
    step;
    chk(x_result, 3, "T10 previo");
    enable = 1'b0;
    rs1_data = 100; rd = 9;
    step; step;
    chk(x_result, 3, "T10 enable=0 mantiene result");
    chk(x_rd, 4, "T10 enable=0 mantiene rd");
    enable = 1'b1;
    step;
    chk(x_result, 102, "T10 reanuda");
    chk(x_rd, 9, "T10 reanuda rd");

    // T11: reset asincronico (fuera de flanco)
    #2;
    rst_n = 1'b0;
    #1;
    chk(x_valid, 0, "T11 reset asincronico valid");
    chk(x_rw, 0, "T11 reset asincronico reg_write");

    // ---------- resultado ----------
    if (errors == 0) $display("ex_stage_tb: TODO OK");
    else             $display("ex_stage_tb: HUBO %0d ERRORES", errors);
    $finish;
end

// Corte de seguridad
initial begin
    #200000;
    $display("ex_stage_tb: TIMEOUT");
    $finish;
end

endmodule
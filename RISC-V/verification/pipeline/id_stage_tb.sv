`timescale 1ns / 1ps

module id_stage_tb;

// ---------------- instrucciones (de machine_code.txt) ----------------
localparam [31 : 0] I_ADD   = 32'h002081B3;   // add  x3, x1, x2
localparam [31 : 0] I_SUB   = 32'h40110233;   // sub  x4, x2, x1
localparam [31 : 0] I_ADDI  = 32'h00500093;   // addi x1, x0, 5
localparam [31 : 0] I_SRAI  = 32'h4024D513;   // srai x10, x9, 2
localparam [31 : 0] I_LW    = 32'h00002783;   // lw   x15, 0(x0)
localparam [31 : 0] I_SB    = 32'h001004A3;   // sb   x1, 9(x0)
localparam [31 : 0] I_BNE   = 32'hFE0A9CE3;   // bne  x21, x0, -8
localparam [31 : 0] I_LUI   = 32'h12345737;   // lui  x14, 0x12345
localparam [31 : 0] I_JAL   = 32'h00C00BEF;   // jal  x23, +12
localparam [31 : 0] I_JALR  = 32'h000C8D67;   // jalr x26, 0(x25)
localparam [31 : 0] I_HALT  = 32'h0000000B;
localparam [31 : 0] I_BLT   = 32'h00004463;   // ilegal: branch con funct3 = 100
localparam [31 : 0] I_MUL   = 32'h022081B3;   // ilegal: tipo R con funct7 = 0000001
localparam [31 : 0] I_UNK   = 32'hFFFFFFFF;   // ilegal: opcode desconocido

reg                    clock    = 1'b0;
reg                    rst_n    = 1'b0;
reg                    enable   = 1'b1;
reg                    bubble   = 1'b0;
reg                    flush    = 1'b0;
reg  [31 : 0]          ifid_pc  = 32'd0;
reg  [31 : 0]          ifid_pc4 = 32'd0;
reg  [31 : 0]          ifid_instr = 32'h00000013;
reg                    ifid_valid = 1'b0;
reg                    ifid_err   = 1'b0;
reg                    wb_we    = 1'b0;
reg  [4 : 0]           wb_rd    = 5'd0;
reg  [31 : 0]          wb_data  = 32'd0;
reg  [4 : 0]           dbg_addr = 5'd0;

wire [31 : 0] dbg_data;
wire [4 : 0]  id_rs1, id_rs2;
wire          id_uses1, id_uses2, id_halt;

wire [31 : 0] idex_pc, idex_pc4, idex_rs1_data, idex_rs2_data, idex_imm;
wire [4 : 0]  idex_rs1, idex_rs2, idex_rd;
wire [2 : 0]  idex_funct3;
wire          idex_valid, idex_err;
wire          idex_rw, idex_asrc, idex_mr, idex_mw, idex_br, idex_halt;
wire [3 : 0]  idex_actrl;
wire [1 : 0]  idex_mtr, idex_jmp;

id_stage dut (
    .clock              (clock          ),
    .i_rst_n            (rst_n          ),
    .i_enable           (enable         ),
    .i_bubble           (bubble         ),
    .i_flush            (flush          ),
    .i_ifid_pc          (ifid_pc        ),
    .i_ifid_pc_plus4    (ifid_pc4       ),
    .i_ifid_instr       (ifid_instr     ),
    .i_ifid_valid       (ifid_valid     ),
    .i_ifid_imem_err    (ifid_err       ),
    .i_wb_reg_write     (wb_we          ),
    .i_wb_rd            (wb_rd          ),
    .i_wb_data          (wb_data        ),
    .i_debug_reg_addr   (dbg_addr       ),
    .o_debug_reg_data   (dbg_data       ),
    .o_id_rs1           (id_rs1         ),
    .o_id_rs2           (id_rs2         ),
    .o_id_uses_rs1      (id_uses1       ),
    .o_id_uses_rs2      (id_uses2       ),
    .o_id_halt          (id_halt        ),
    .o_idex_pc          (idex_pc        ),
    .o_idex_pc_plus4    (idex_pc4       ),
    .o_idex_rs1_data    (idex_rs1_data  ),
    .o_idex_rs2_data    (idex_rs2_data  ),
    .o_idex_imm         (idex_imm       ),
    .o_idex_rs1         (idex_rs1       ),
    .o_idex_rs2         (idex_rs2       ),
    .o_idex_rd          (idex_rd        ),
    .o_idex_funct3      (idex_funct3    ),
    .o_idex_valid       (idex_valid     ),
    .o_idex_imem_err    (idex_err       ),
    .o_idex_reg_write   (idex_rw        ),
    .o_idex_alu_src     (idex_asrc      ),
    .o_idex_alu_ctrl    (idex_actrl     ),
    .o_idex_mem_read    (idex_mr        ),
    .o_idex_mem_write   (idex_mw        ),
    .o_idex_mem_to_reg  (idex_mtr       ),
    .o_idex_branch      (idex_br        ),
    .o_idex_jump        (idex_jmp       ),
    .o_idex_halt        (idex_halt      )
);

always #5 clock = ~clock;

integer errors = 0;
integer n;

// Valor de prueba del registro n (x0 vale 0)
function [31 : 0] rf(input integer k);
    begin
        if (k == 0) rf = 32'd0;
        else        rf = 32'hC0DE0000 + k;
    end
endfunction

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

// Presenta una instruccion en el IF/ID y avanza un ciclo (pc4 = pc + 4)
task automatic present(input [31 : 0] instr, input [31 : 0] pc, input valid, input err);
    begin
        ifid_instr = instr;
        ifid_pc    = pc;
        ifid_pc4   = pc + 32'd4;
        ifid_valid = valid;
        ifid_err   = err;
        step;
    end
endtask

task automatic expect_ctrl(input rw, input asrc, input [3 : 0] actrl, input mr, input mw,
                           input [1 : 0] mtr, input br, input [1 : 0] jmp, input hlt,
                           input string name);
    begin
        chk(idex_rw,    rw,    {name, " reg_write"});
        chk(idex_asrc,  asrc,  {name, " alu_src"});
        chk(idex_actrl, actrl, {name, " alu_ctrl"});
        chk(idex_mr,    mr,    {name, " mem_read"});
        chk(idex_mw,    mw,    {name, " mem_write"});
        chk(idex_mtr,   mtr,   {name, " mem_to_reg"});
        chk(idex_br,    br,    {name, " branch"});
        chk(idex_jmp,   jmp,   {name, " jump"});
        chk(idex_halt,  hlt,   {name, " halt"});
    end
endtask

task automatic expect_uses(input u1, input u2, input string name);
    begin
        chk(id_uses1, u1, {name, " uses_rs1"});
        chk(id_uses2, u2, {name, " uses_rs2"});
    end
endtask

task automatic expect_regs(input [4 : 0] r1, input [4 : 0] r2, input [4 : 0] rdn, input string name);
    begin
        chk(idex_rs1, r1,  {name, " rs1"});
        chk(idex_rs2, r2,  {name, " rs2"});
        chk(idex_rd,  rdn, {name, " rd"});
        chk(idex_rs1_data, rf(r1), {name, " rs1_data"});
        chk(idex_rs2_data, rf(r2), {name, " rs2_data"});
    end
endtask

initial begin
    // T1: estado de reset
    rst_n = 1'b0;
    repeat (2) step;
    chk(idex_valid, 0, "T1 valid");
    expect_ctrl(0, 0, 4'b0000, 0, 0, 2'b00, 0, 2'b00, 0, "T1 reset");

    // T2: se cargan x1..x31 por el puerto de escritura (como lo haria WB)
    rst_n = 1'b1;
    for (n = 1; n < 32; n = n + 1) begin
        wb_we = 1'b1; wb_rd = n; wb_data = rf(n);
        step;
    end
    wb_we = 1'b0;
    dbg_addr = 5'd7; #1;  chk(dbg_data, rf(7),  "T2 debug x7");
    dbg_addr = 5'd0; #1;  chk(dbg_data, 32'd0,  "T2 debug x0");

    // T3: tipo R
    present(I_ADD, 32'h20, 1'b1, 1'b0);
    expect_ctrl(1, 0, 4'b0000, 0, 0, 2'b00, 0, 2'b00, 0, "T3 add");
    expect_regs(5'd1, 5'd2, 5'd3, "T3 add");
    expect_uses(1, 1, "T3 add");
    chk(idex_valid, 1, "T3 valid");
    chk(idex_pc, 32'h20, "T3 pc");
    chk(idex_pc4, 32'h24, "T3 pc+4");
    chk(idex_funct3, 0, "T3 funct3");

    present(I_SUB, 32'h24, 1'b1, 1'b0);
    expect_ctrl(1, 0, 4'b1000, 0, 0, 2'b00, 0, 2'b00, 0, "T3 sub");
    expect_regs(5'd2, 5'd1, 5'd4, "T3 sub");
    expect_uses(1, 1, "T3 sub");

    // T4: tipo I aritmetico
    present(I_ADDI, 32'h28, 1'b1, 1'b0);
    expect_ctrl(1, 1, 4'b0000, 0, 0, 2'b00, 0, 2'b00, 0, "T4 addi");
    chk(idex_rs1, 0, "T4 addi rs1");
    chk(idex_rd, 1, "T4 addi rd");
    chk(idex_rs1_data, 32'd0, "T4 addi rs1_data (x0)");
    chk(idex_imm, 32'd5, "T4 addi imm");
    expect_uses(1, 0, "T4 addi");

    present(I_SRAI, 32'h2C, 1'b1, 1'b0);
    expect_ctrl(1, 1, 4'b1101, 0, 0, 2'b00, 0, 2'b00, 0, "T4 srai");
    chk(idex_rs1, 9, "T4 srai rs1");
    chk(idex_rd, 10, "T4 srai rd");
    chk(idex_rs1_data, rf(9), "T4 srai rs1_data");
    chk(idex_imm, 32'h00000402, "T4 srai imm");
    chk(idex_funct3, 3'd5, "T4 srai funct3");
    expect_uses(1, 0, "T4 srai");

    // T5: load y store
    present(I_LW, 32'h30, 1'b1, 1'b0);
    expect_ctrl(1, 1, 4'b0000, 1, 0, 2'b01, 0, 2'b00, 0, "T5 lw");
    chk(idex_rd, 15, "T5 lw rd");
    chk(idex_imm, 32'd0, "T5 lw imm");
    chk(idex_funct3, 3'd2, "T5 lw funct3");
    expect_uses(1, 0, "T5 lw");

    present(I_SB, 32'h34, 1'b1, 1'b0);
    expect_ctrl(0, 1, 4'b0000, 0, 1, 2'b00, 0, 2'b00, 0, "T5 sb");
    chk(idex_rs1, 0, "T5 sb rs1");
    chk(idex_rs2, 1, "T5 sb rs2");
    chk(idex_rs2_data, rf(1), "T5 sb rs2_data");
    chk(idex_imm, 32'd9, "T5 sb imm");
    chk(idex_funct3, 3'd0, "T5 sb funct3");
    expect_uses(1, 1, "T5 sb");

    // T6: branch, lui, jal, jalr
    present(I_BNE, 32'h68, 1'b1, 1'b0);
    expect_ctrl(0, 0, 4'b1000, 0, 0, 2'b00, 1, 2'b00, 0, "T6 bne");
    expect_regs(5'd21, 5'd0, idex_rd, "T6 bne");
    chk(idex_imm, 32'hFFFFFFF8, "T6 bne imm");
    chk(idex_funct3, 3'd1, "T6 bne funct3");
    expect_uses(1, 1, "T6 bne");

    present(I_LUI, 32'h34, 1'b1, 1'b0);
    expect_ctrl(1, 1, 4'b1111, 0, 0, 2'b00, 0, 2'b00, 0, "T6 lui");
    chk(idex_rd, 14, "T6 lui rd");
    chk(idex_imm, 32'h12345000, "T6 lui imm");
    expect_uses(0, 0, "T6 lui");

    present(I_JAL, 32'h74, 1'b1, 1'b0);
    expect_ctrl(1, 0, 4'b0000, 0, 0, 2'b10, 0, 2'b01, 0, "T6 jal");
    chk(idex_rd, 23, "T6 jal rd");
    chk(idex_imm, 32'd12, "T6 jal imm");
    chk(idex_pc4, 32'h78, "T6 jal pc+4");
    expect_uses(0, 0, "T6 jal");

    present(I_JALR, 32'h84, 1'b1, 1'b0);
    expect_ctrl(1, 1, 4'b0000, 0, 0, 2'b10, 0, 2'b10, 0, "T6 jalr");
    chk(idex_rs1, 25, "T6 jalr rs1");
    chk(idex_rs1_data, rf(25), "T6 jalr rs1_data");
    chk(idex_rd, 26, "T6 jalr rd");
    expect_uses(1, 0, "T6 jalr");

    // T7: instrucciones ilegales -> todo el control en 0, ninguna usa registros
    present(I_BLT, 32'h40, 1'b1, 1'b0);
    expect_ctrl(0, 0, 4'b0000, 0, 0, 2'b00, 0, 2'b00, 0, "T7 blt");
    expect_uses(0, 0, "T7 blt");
    present(I_MUL, 32'h44, 1'b1, 1'b0);
    expect_ctrl(0, 0, 4'b0000, 0, 0, 2'b00, 0, 2'b00, 0, "T7 mul");
    expect_uses(0, 0, "T7 mul");
    present(I_UNK, 32'h48, 1'b1, 1'b0);
    expect_ctrl(0, 0, 4'b0000, 0, 0, 2'b00, 0, 2'b00, 0, "T7 opcode desconocido");
    expect_uses(0, 0, "T7 opcode desconocido");
    chk(idex_valid, 1, "T7 las ilegales son instrucciones validas");

    // T8: HALT (con error de memoria de programa, y sin valid)
    present(I_HALT, 32'h9C, 1'b1, 1'b0);
    expect_ctrl(0, 0, 4'b0000, 0, 0, 2'b00, 0, 2'b00, 1, "T8 halt");
    expect_uses(0, 0, "T8 halt");
    chk(id_halt, 1, "T8 o_id_halt");
    chk(idex_err, 0, "T8 sin error");

    present(I_HALT, 32'h400, 1'b1, 1'b1);
    chk(idex_err, 1, "T8 el error viaja");
    chk(idex_halt, 1, "T8 halt con error");

    present(I_HALT, 32'h9C, 1'b0, 1'b0);
    chk(id_halt, 0, "T8 HALT sin valid no cuenta");
    chk(idex_halt, 0, "T8 idex_halt sin valid");
    chk(idex_valid, 0, "T8 valid = 0");

    // T9: write-through. WB escribe x1 en el mismo ciclo en que ID lo lee
    wb_we = 1'b1; wb_rd = 5'd1; wb_data = 32'hCAFEBABE;
    present(I_ADD, 32'h50, 1'b1, 1'b0);          // add x3, x1, x2
    wb_we = 1'b0;
    chk(idex_rs1_data, 32'hCAFEBABE, "T9 write-through rs1");
    chk(idex_rs2_data, rf(2), "T9 rs2 sin cambio");
    dbg_addr = 5'd1; #1; chk(dbg_data, 32'hCAFEBABE, "T9 x1 se escribio");
    // escribir x0 no se adelanta
    wb_we = 1'b1; wb_rd = 5'd0; wb_data = 32'hFFFFFFFF;
    present(I_ADDI, 32'h54, 1'b1, 1'b0);         // addi x1, x0, 5
    wb_we = 1'b0;
    chk(idex_rs1_data, 32'd0, "T9 x0 no se adelanta");

    // T10: i_bubble y i_flush meten una burbuja (y borran el error)
    present(I_ADD, 32'h58, 1'b1, 1'b0);
    chk(idex_rd, 3, "T10 previo");
    bubble = 1'b1;
    present(I_SUB, 32'h5C, 1'b1, 1'b0);
    bubble = 1'b0;
    chk(idex_valid, 0, "T10 bubble valid");
    expect_ctrl(0, 0, 4'b0000, 0, 0, 2'b00, 0, 2'b00, 0, "T10 bubble");
    chk(idex_rd, 0, "T10 bubble rd");

    flush = 1'b1;
    present(I_HALT, 32'h60, 1'b1, 1'b1);
    flush = 1'b0;
    chk(idex_valid, 0, "T10 flush valid");
    chk(idex_err, 0, "T10 flush borra el error");
    chk(idex_halt, 0, "T10 flush borra el halt");

    // T11: enable = 0 congela el ID/EX (incluso con flush)
    present(I_ADD, 32'h64, 1'b1, 1'b0);
    chk(idex_rd, 3, "T11 previo");
    enable = 1'b0; flush = 1'b1;
    present(I_SUB, 32'h68, 1'b1, 1'b0);
    chk(idex_rd, 3, "T11 enable=0 mantiene rd");
    chk(idex_actrl, 4'b0000, "T11 enable=0 mantiene alu_ctrl");
    chk(idex_valid, 1, "T11 enable=0 mantiene valid");
    enable = 1'b1; flush = 1'b0;
    present(I_SUB, 32'h68, 1'b1, 1'b0);
    chk(idex_rd, 4, "T11 reanuda");
    chk(idex_actrl, 4'b1000, "T11 reanuda alu_ctrl");

    // T12: enable = 0 bloquea la escritura del banco de registros
    enable = 1'b0;
    wb_we = 1'b1; wb_rd = 5'd9; wb_data = 32'h12345678;
    step;
    wb_we = 1'b0; enable = 1'b1;
    dbg_addr = 5'd9; #1; chk(dbg_data, rf(9), "T12 sin escritura con enable=0");

    // T13: reset asincronico (fuera de flanco)
    #2;
    rst_n = 1'b0;
    #1;
    chk(idex_valid, 0, "T13 reset asincronico valid");
    expect_ctrl(0, 0, 4'b0000, 0, 0, 2'b00, 0, 2'b00, 0, "T13 reset asincronico");

    // ---------- resultado ----------
    if (errors == 0) $display("id_stage_tb: TEST PASSED");
    else             $display("id_stage_tb: TEST FAILED - HUBO %0d ERRORES", errors);
    $finish;
end

// Corte de seguridad
initial begin
    #200000;
    $display("id_stage_tb: TIMEOUT");
    $finish;
end

endmodule
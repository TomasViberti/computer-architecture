/* Etapa ID (Instruction Decode)
----------------------------------------------------------------------
Contiene la unidad de control, el decodificador de la ALU, el generador
de inmediatos, el banco de registros y el registro de pipeline ID/EX.

Señales de control:
----------------------------------------------------------------------
| Señal      | Efecto
| i_enable   | 0 = congela el ID/EX. Gana sobre las demas.
| i_bubble   | 1 = entra una burbuja. La instruccion que esta en ID no se pierde: 
|            |     el IF/ID la mantiene (i_stall de if_stage) y se vuelve a decodificar en el ciclo siguiente.
| i_flush    | 1 = la instruccion que esta en ID se descarta (salto tomado).
----------------------------------------------------------------------
Prioridad en el registro ID/EX: reset > enable > (flush o bubble) > carga.

Importante: el frenado de la busqueda por HALT NO usa i_bubble. El HALT
tiene que pasar a EX para recorrer el pipeline hasta WB.

Salidas hacia la hazard_unit:
- o_id_rs1 / o_id_rs2: numeros de registro fuente.
- o_id_uses_rs1 / o_id_uses_rs2: 1 si la instruccion realmente usa ese
  registro (en lui, jal, HALT e ilegales esos bits no son registros, y asi
  no se genera un stall falso).
- o_id_halt: la instruccion en ID es un HALT valido.

Escritura (desde WB): i_wb_reg_write se bloquea con i_enable.
----------------------------------------------------------------------*/

module id_stage
(
    input  wire             clock               ,
    input  wire             i_rst_n             , 
    input  wire             i_enable            ,
    input  wire             i_bubble            ,
    input  wire             i_flush             ,

    // Registro IF/ID
    input  wire [31 : 0]    i_ifid_pc           ,
    input  wire [31 : 0]    i_ifid_pc_plus4     ,
    input  wire [31 : 0]    i_ifid_instr        ,
    input  wire             i_ifid_valid        ,
    input  wire             i_ifid_imem_err     ,

    // Escritura del banco de registros (desde WB)
    input  wire             i_wb_reg_write      ,
    input  wire [4 : 0]     i_wb_rd             ,
    input  wire [31 : 0]    i_wb_data           ,

    // Lectura de debug (Debug Unit)
    input  wire [4 : 0]     i_debug_reg_addr    ,
    output wire [31 : 0]    o_debug_reg_data    ,

    // Hacia la hazard_unit
    output wire [4 : 0]     o_id_rs1            ,
    output wire [4 : 0]     o_id_rs2            ,
    output wire             o_id_uses_rs1       ,
    output wire             o_id_uses_rs2       ,
    output wire             o_id_halt           ,

    // Registro ID/EX: datos
    output reg  [31 : 0]    o_idex_pc           ,
    output reg  [31 : 0]    o_idex_pc_plus4     ,
    output reg  [31 : 0]    o_idex_rs1_data     ,
    output reg  [31 : 0]    o_idex_rs2_data     ,
    output reg  [31 : 0]    o_idex_imm          ,
    output reg  [4 : 0]     o_idex_rs1          ,
    output reg  [4 : 0]     o_idex_rs2          ,
    output reg  [4 : 0]     o_idex_rd           ,
    output reg  [2 : 0]     o_idex_funct3       ,
    output reg              o_idex_valid        ,
    output reg              o_idex_imem_err     ,

    // Registro ID/EX: control
    output reg              o_idex_reg_write    ,
    output reg              o_idex_alu_src      ,
    output reg  [3 : 0]     o_idex_alu_ctrl     ,
    output reg              o_idex_mem_read     ,
    output reg              o_idex_mem_write    ,
    output reg  [1 : 0]     o_idex_mem_to_reg   ,
    output reg              o_idex_branch       ,
    output reg  [1 : 0]     o_idex_jump         ,
    output reg              o_idex_halt
);

localparam [2 : 0] ALUOP_R   = 3'b010;
localparam [2 : 0] ALUOP_I   = 3'b011;
localparam [1 : 0] JUMP_JALR = 2'b10;

// ---------------- CAMPOS DE LA INSTRUCCION ----------------

wire [6 : 0] opcode   = i_ifid_instr[6 : 0];
wire [4 : 0] rd       = i_ifid_instr[11 : 7];
wire [2 : 0] funct3   = i_ifid_instr[14 : 12];
wire [4 : 0] rs1      = i_ifid_instr[19 : 15];
wire [4 : 0] rs2      = i_ifid_instr[24 : 20];
wire         funct7_5 = i_ifid_instr[30];
wire [6 : 0] funct7   = i_ifid_instr[31 : 25];

// ---------------- CONTROL ----------------

wire         c_reg_write;
wire         c_alu_src;
wire [2 : 0] c_alu_op;
wire         c_mem_read;
wire         c_mem_write;
wire [1 : 0] c_mem_to_reg;
wire         c_branch;
wire [1 : 0] c_jump;
wire         c_halt;
wire [3 : 0] alu_ctrl;

control_unit u_control_unit (
    .i_opcode       (opcode         ),
    .i_funct3       (funct3         ),
    .i_funct7       (funct7         ),
    .o_reg_write    (c_reg_write    ),
    .o_alu_src      (c_alu_src      ),
    .o_alu_op       (c_alu_op       ),
    .o_mem_read     (c_mem_read     ),
    .o_mem_write    (c_mem_write    ),
    .o_mem_to_reg   (c_mem_to_reg   ),
    .o_branch       (c_branch       ),
    .o_jump         (c_jump         ),
    .o_halt         (c_halt         )
);

alu_control u_alu_control (
    .i_alu_op       (c_alu_op       ),
    .i_funct3       (funct3         ),
    .i_funct7_5     (funct7_5       ),
    .o_alu_ctrl     (alu_ctrl       )
);

// ---------------- INMEDIATO Y REGISTROS ----------------

wire [31 : 0] imm;
wire [31 : 0] rs1_data;
wire [31 : 0] rs2_data;

imm_gen u_imm_gen (
    .i_inst         (i_ifid_instr   ),
    .o_imm          (imm            )
);

regfile #(
    .WRITE_THROUGH  (1)
) u_regfile (
    .clock          (clock                      ),
    .i_reg_write    (i_wb_reg_write & i_enable  ),
    .i_debug_addr   (i_debug_reg_addr           ),
    .i_rs1          (rs1                        ),
    .i_rs2          (rs2                        ),
    .i_rd           (i_wb_rd                    ),
    .i_write_data   (i_wb_data                  ),
    .o_read_data1   (rs1_data                   ),
    .o_read_data2   (rs2_data                   ),
    .o_debug_data   (o_debug_reg_data           )
);

// ---------------- HACIA LA HAZARD UNIT ----------------

wire uses_rs1 = (c_alu_op == ALUOP_R) || (c_alu_op == ALUOP_I) ||
                c_mem_read || c_mem_write || c_branch || (c_jump == JUMP_JALR);
wire uses_rs2 = (c_alu_op == ALUOP_R) || c_mem_write || c_branch;

wire halt_valid = i_ifid_valid & c_halt;

assign o_id_rs1      = rs1;
assign o_id_rs2      = rs2;
assign o_id_uses_rs1 = uses_rs1;
assign o_id_uses_rs2 = uses_rs2;
assign o_id_halt     = halt_valid;

// ---------------- REGISTRO ID/EX ----------------

always @(posedge clock or negedge i_rst_n) begin
    if (!i_rst_n) begin
        o_idex_pc         <= 32'd0;
        o_idex_pc_plus4   <= 32'd0;
        o_idex_rs1_data   <= 32'd0;
        o_idex_rs2_data   <= 32'd0;
        o_idex_imm        <= 32'd0;
        o_idex_rs1        <= 5'd0;
        o_idex_rs2        <= 5'd0;
        o_idex_rd         <= 5'd0;
        o_idex_funct3     <= 3'd0;
        o_idex_valid      <= 1'b0;
        o_idex_imem_err   <= 1'b0;
        o_idex_reg_write  <= 1'b0;
        o_idex_alu_src    <= 1'b0;
        o_idex_alu_ctrl   <= 4'd0;
        o_idex_mem_read   <= 1'b0;
        o_idex_mem_write  <= 1'b0;
        o_idex_mem_to_reg <= 2'd0;
        o_idex_branch     <= 1'b0;
        o_idex_jump       <= 2'd0;
        o_idex_halt       <= 1'b0;
    end else if (i_enable) begin
        if (i_flush || i_bubble) begin
            o_idex_pc         <= 32'd0;
            o_idex_pc_plus4   <= 32'd0;
            o_idex_rs1_data   <= 32'd0;
            o_idex_rs2_data   <= 32'd0;
            o_idex_imm        <= 32'd0;
            o_idex_rs1        <= 5'd0;
            o_idex_rs2        <= 5'd0;
            o_idex_rd         <= 5'd0;
            o_idex_funct3     <= 3'd0;
            o_idex_valid      <= 1'b0;
            o_idex_imem_err   <= 1'b0;
            o_idex_reg_write  <= 1'b0;
            o_idex_alu_src    <= 1'b0;
            o_idex_alu_ctrl   <= 4'd0;
            o_idex_mem_read   <= 1'b0;
            o_idex_mem_write  <= 1'b0;
            o_idex_mem_to_reg <= 2'd0;
            o_idex_branch     <= 1'b0;
            o_idex_jump       <= 2'd0;
            o_idex_halt       <= 1'b0;
        end else begin
            o_idex_pc         <= i_ifid_pc;
            o_idex_pc_plus4   <= i_ifid_pc_plus4;
            o_idex_rs1_data   <= rs1_data;
            o_idex_rs2_data   <= rs2_data;
            o_idex_imm        <= imm;
            o_idex_rs1        <= rs1;
            o_idex_rs2        <= rs2;
            o_idex_rd         <= rd;
            o_idex_funct3     <= funct3;
            o_idex_valid      <= i_ifid_valid;
            o_idex_imem_err   <= i_ifid_imem_err;
            o_idex_reg_write  <= c_reg_write;
            o_idex_alu_src    <= c_alu_src;
            o_idex_alu_ctrl   <= alu_ctrl;
            o_idex_mem_read   <= c_mem_read;
            o_idex_mem_write  <= c_mem_write;
            o_idex_mem_to_reg <= c_mem_to_reg;
            o_idex_branch     <= c_branch;
            o_idex_jump       <= c_jump;
            o_idex_halt       <= halt_valid;
        end
    end
end

endmodule
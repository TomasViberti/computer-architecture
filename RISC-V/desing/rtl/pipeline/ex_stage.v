/* Etapa EX (Execute)
----------------------------------------------------------------------
Calcula con la ALU, decide si hay salto y guarda el resultado en EX/MEM.

- Forwarding: si el dato que necesita la instrucción todavía no está en el
  banco de registros, se lo "adelanta". i_forward_a / i_forward_b eligen de
  dónde sale cada operando:
      00 = lo leído en ID   01 = EX/MEM   10 = MEM/WB
- Salto: o_redirect = 1 si se toma un branch o hay jal / jalr, y
  o_redirect_pc es el destino. Con eso la hazard_unit descarta las dos
  instrucciones que se buscaron de más.
- EX/MEM guarda el resultado de la ALU (en jal / jalr, PC + 4) y marca con
  o_exmem_mem_to_reg si el dato a escribir viene de la memoria (load).
- i_enable = 0 congela EX/MEM. EX no recibe flush: la instrucción que está
  acá ya es del camino correcto.
----------------------------------------------------------------------*/

module ex_stage
(
    input  wire             clock                   ,
    input  wire             i_rst_n                 ,   // activo en bajo
    input  wire             i_enable                ,

    // Registro ID/EX
    input  wire [31 : 0]    i_idex_pc               ,
    input  wire [31 : 0]    i_idex_pc_plus4         ,
    input  wire [31 : 0]    i_idex_rs1_data         ,
    input  wire [31 : 0]    i_idex_rs2_data         ,
    input  wire [31 : 0]    i_idex_imm              ,
    input  wire [4 : 0]     i_idex_rd               ,
    input  wire [2 : 0]     i_idex_funct3           ,
    input  wire             i_idex_valid            ,
    input  wire             i_idex_imem_err         ,
    input  wire             i_idex_reg_write        ,
    input  wire             i_idex_alu_src          ,
    input  wire [3 : 0]     i_idex_alu_ctrl         ,
    input  wire             i_idex_mem_read         ,
    input  wire             i_idex_mem_write        ,
    input  wire [1 : 0]     i_idex_mem_to_reg       ,
    input  wire             i_idex_branch           ,
    input  wire [1 : 0]     i_idex_jump             ,
    input  wire             i_idex_halt             ,

    // Forwarding
    input  wire [1 : 0]     i_forward_a             ,
    input  wire [1 : 0]     i_forward_b             ,
    input  wire [31 : 0]    i_fwd_exmem_data        ,   // resultado que hay en EX/MEM
    input  wire [31 : 0]    i_fwd_memwb_data        ,   // dato que WB esta por escribir

    // Salto (hacia IF y la hazard_unit)
    output wire             o_redirect              ,
    output wire [31 : 0]    o_redirect_pc           ,

    // Registro EX/MEM
    output reg  [31 : 0]    o_exmem_result          ,
    output reg  [31 : 0]    o_exmem_store_data      ,
    output reg  [31 : 0]    o_exmem_pc              ,
    output reg  [4 : 0]     o_exmem_rd              ,
    output reg  [2 : 0]     o_exmem_funct3          ,
    output reg              o_exmem_valid           ,
    output reg              o_exmem_imem_err        ,
    output reg              o_exmem_reg_write       ,
    output reg              o_exmem_mem_read        ,
    output reg              o_exmem_mem_write       ,
    output reg              o_exmem_mem_to_reg      ,
    output reg              o_exmem_halt
);

localparam [1 : 0] FWD_EXMEM = 2'b01;
localparam [1 : 0] FWD_MEMWB = 2'b10;

localparam [1 : 0] MTR_MEM   = 2'b01;
localparam [1 : 0] MTR_PC4   = 2'b10;

localparam [1 : 0] JUMP_NONE = 2'b00;
localparam [1 : 0] JUMP_JALR = 2'b10;

// ---------------- OPERANDOS (con forwarding) ----------------

reg [31 : 0] operand_a;     // rs1
reg [31 : 0] operand_b;     // rs2 (tambien es el dato de los stores)

always @(*) begin
    case (i_forward_a)
        FWD_EXMEM: operand_a = i_fwd_exmem_data;
        FWD_MEMWB: operand_a = i_fwd_memwb_data;
        default:   operand_a = i_idex_rs1_data;
    endcase

    case (i_forward_b)
        FWD_EXMEM: operand_b = i_fwd_exmem_data;
        FWD_MEMWB: operand_b = i_fwd_memwb_data;
        default:   operand_b = i_idex_rs2_data;
    endcase
end

wire [31 : 0] alu_b = i_idex_alu_src ? i_idex_imm : operand_b;

// ---------------- ALU ----------------

wire [31 : 0] alu_result;
wire          alu_zero;

alu u_alu (
    .i_data_a       (operand_a          ),
    .i_data_b       (alu_b              ),
    .i_alu_ctrl     (i_idex_alu_ctrl    ),
    .o_alu_result   (alu_result         ),
    .o_zero         (alu_zero           )
);

// ---------------- SALTO ----------------

// beq salta si rs1 == rs2 y bne si son distintos (funct3[0] elige cual).
// Se comparan los operandos directo, sin pasar por la resta de la ALU
// (camino critico mas corto).
wire branch_eq   = (operand_a == operand_b);
wire branch_take = i_idex_branch && (i_idex_funct3[0] ? !branch_eq : branch_eq);

wire [31 : 0] pc_target = i_idex_pc + i_idex_imm;      // branches y jal

assign o_redirect    = branch_take || (i_idex_jump != JUMP_NONE);
assign o_redirect_pc = (i_idex_jump == JUMP_JALR) ? {alu_result[31 : 1], 1'b0} : pc_target;

// ---------------- RESULTADO ----------------

// En jal / jalr se guarda PC + 4 (direccion de retorno); la ALU ya no se necesita
wire [31 : 0] result = (i_idex_mem_to_reg == MTR_PC4) ? i_idex_pc_plus4 : alu_result;

// ---------------- REGISTRO EX/MEM ----------------

always @(posedge clock or negedge i_rst_n) begin
    if (!i_rst_n) begin
        o_exmem_result     <= 32'd0;
        o_exmem_store_data <= 32'd0;
        o_exmem_pc         <= 32'd0;
        o_exmem_rd         <= 5'd0;
        o_exmem_funct3     <= 3'd0;
        o_exmem_valid      <= 1'b0;
        o_exmem_imem_err   <= 1'b0;
        o_exmem_reg_write  <= 1'b0;
        o_exmem_mem_read   <= 1'b0;
        o_exmem_mem_write  <= 1'b0;
        o_exmem_mem_to_reg <= 1'b0;
        o_exmem_halt       <= 1'b0;
    end else if (i_enable) begin
        o_exmem_result     <= result;
        o_exmem_store_data <= operand_b;
        o_exmem_pc         <= i_idex_pc;
        o_exmem_rd         <= i_idex_rd;
        o_exmem_funct3     <= i_idex_funct3;
        o_exmem_valid      <= i_idex_valid;
        o_exmem_imem_err   <= i_idex_imem_err;
        o_exmem_reg_write  <= i_idex_reg_write;
        o_exmem_mem_read   <= i_idex_mem_read;
        o_exmem_mem_write  <= i_idex_mem_write;
        o_exmem_mem_to_reg <= (i_idex_mem_to_reg == MTR_MEM);
        o_exmem_halt       <= i_idex_halt;
    end
end

endmodule
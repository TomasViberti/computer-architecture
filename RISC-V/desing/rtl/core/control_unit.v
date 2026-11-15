/* Unidad de control principal
----------------------------------------------------------------------
Circuito combinacional: a partir del opcode, funct3 y funct7 de la
instruccion genera las señales de control del datapath.

HALT: instruccion de parada propia, opcode custom-0 (0001011), palabra
completa 0x0000000B. Se reconoce solo con el opcode. En esa instruccion
RegWrite, MemWrite, Branch y Jump valen 0; la logica del PC usa o_halt
para dejar de actualizarse.

Las señales que "no importan" (X) en una instruccion se fijan en 0.

Instrucciones ilegales
----------------------------------------------------------------------
Una instruccion es legal solo si es una de las que implementa el
procesador. Toda otra combinacion se ignora: RegWrite, MemRead,
MemWrite, Branch y Jump valen 0, asi que no escribe registros ni
memoria, no salta y el PC avanza a PC + 4 (se comporta como un nop).

Son ilegales:
- un opcode que no corresponde a ninguna instruccion,
- tipo R con funct7 distinto de 0000000, salvo funct7 = 0100000 con
  funct3 = 000 (sub) o 101 (sra),
- tipo I aritmetico: slli con funct7 distinto de 0000000, srli / srai
  con funct7 distinto de 0000000 / 0100000,
- cargas con funct3 distinto de 000 (lb), 001 (lh), 010 (lw),
  100 (lbu), 101 (lhu),
- stores con funct3 distinto de 000 (sb), 001 (sh), 010 (sw),
- branches con funct3 distinto de 000 (beq) y 001 (bne),
  (blt, bge, bltu y bgeu no estan implementados),
- jalr con funct3 distinto de 000.
lui y jal no tienen funct3 ni funct7 (esos bits son parte del
inmediato), asi que siempre son legales.
----------------------------------------------------------------------
| Instruccion | RegW | ALUsrc | ALUop | MemR | MemW | MemToReg | Branch | Jump
| tipo R      |  1   |   0    |  010  |  0   |  0   |   00     |   0    |  00
| tipo I arit |  1   |   1    |  011  |  0   |  0   |   00     |   0    |  00
| cargas      |  1   |   1    |  000  |  1   |  0   |   01     |   0    |  00
| stores      |  0   |   1    |  000  |  0   |  1   |   00     |   0    |  00
| branches    |  0   |   0    |  001  |  0   |  0   |   00     |   1    |  00
| lui         |  1   |   1    |  100  |  0   |  0   |   00     |   0    |  00
| jal         |  1   |   0    |  000  |  0   |  0   |   10     |   0    |  01
| jalr        |  1   |   1    |  000  |  0   |  0   |   10     |   0    |  10
| halt        |  0   |   0    |  000  |  0   |  0   |   00     |   0    |  00   (o_halt = 1)
| ilegal      |  0   |   0    |  000  |  0   |  0   |   00     |   0    |  00   (nop)
----------------------------------------------------------------------*/

module control_unit
(
    input  wire [6 : 0] i_opcode        ,
    input  wire [2 : 0] i_funct3        ,
    input  wire [6 : 0] i_funct7        ,
    output wire         o_reg_write     ,
    output wire         o_alu_src       ,
    output wire [2 : 0] o_alu_op        ,
    output wire         o_mem_read      ,
    output wire         o_mem_write     ,
    output wire [1 : 0] o_mem_to_reg    ,
    output wire         o_branch        ,
    output wire [1 : 0] o_jump          ,
    output wire         o_halt
);

// Opcodes
localparam OPCODE_R      = 7'b0110011;
localparam OPCODE_I_ARIT = 7'b0010011;
localparam OPCODE_LOAD   = 7'b0000011;
localparam OPCODE_STORE  = 7'b0100011;
localparam OPCODE_BRANCH = 7'b1100011;
localparam OPCODE_LUI    = 7'b0110111;
localparam OPCODE_JAL    = 7'b1101111;
localparam OPCODE_JALR   = 7'b1100111;
localparam OPCODE_HALT   = 7'b0001011;

// funct3
localparam F3_ADD_SUB = 3'b000;
localparam F3_SLL     = 3'b001;
localparam F3_SR      = 3'b101;
localparam F3_LB      = 3'b000;
localparam F3_LH      = 3'b001;
localparam F3_LW      = 3'b010;
localparam F3_LBU     = 3'b100;
localparam F3_LHU     = 3'b101;
localparam F3_SB      = 3'b000;
localparam F3_SH      = 3'b001;
localparam F3_SW      = 3'b010;
localparam F3_BEQ     = 3'b000;
localparam F3_BNE     = 3'b001;
localparam F3_JALR    = 3'b000;

// funct7
localparam F7_BASE = 7'b0000000;   // add, srl, srli, slli, etc.
localparam F7_ALT  = 7'b0100000;   // sub, sra, srai

// ALUop
localparam ALUOP_ADD    = 3'b000;
localparam ALUOP_SUB    = 3'b001;
localparam ALUOP_R      = 3'b010;
localparam ALUOP_I      = 3'b011;
localparam ALUOP_PASS_B = 3'b100;

// Jump
localparam JUMP_NONE = 2'b00;
localparam JUMP_JAL  = 2'b01;
localparam JUMP_JALR = 2'b10;

// MemToReg
localparam MTR_ALU = 2'b00;
localparam MTR_MEM = 2'b01;
localparam MTR_PC4 = 2'b10;

reg         reg_write;
reg         alu_src;
reg [2 : 0] alu_op;
reg         mem_read;
reg         mem_write;
reg [1 : 0] mem_to_reg;
reg         branch;
reg [1 : 0] jump;
reg         halt;
reg         legal;      // 1 = la instruccion es una de las implementadas

always @(*) begin
    reg_write  = 1'b0;
    alu_src    = 1'b0;
    alu_op     = ALUOP_ADD;
    mem_read   = 1'b0;
    mem_write  = 1'b0;
    mem_to_reg = MTR_ALU;
    branch     = 1'b0;
    jump       = JUMP_NONE;
    halt       = 1'b0;
    legal      = 1'b0;

    case (i_opcode)
        OPCODE_R: begin
            reg_write = 1'b1;
            alu_op    = ALUOP_R;
            legal     = (i_funct7 == F7_BASE) ||
                        ((i_funct7 == F7_ALT) && ((i_funct3 == F3_ADD_SUB) || (i_funct3 == F3_SR)));
        end
        OPCODE_I_ARIT: begin
            reg_write = 1'b1;
            alu_src   = 1'b1;
            alu_op    = ALUOP_I;
            // Solo los desplazamientos usan funct7 (en el inmediato de los demas no importa)
            if (i_funct3 == F3_SLL)
                legal = (i_funct7 == F7_BASE);
            else if (i_funct3 == F3_SR)
                legal = (i_funct7 == F7_BASE) || (i_funct7 == F7_ALT);
            else
                legal = 1'b1;
        end
        OPCODE_LOAD: begin
            reg_write  = 1'b1;
            alu_src    = 1'b1;
            mem_read   = 1'b1;
            mem_to_reg = MTR_MEM;
            legal      = (i_funct3 == F3_LB)  || (i_funct3 == F3_LH) || (i_funct3 == F3_LW) ||
                         (i_funct3 == F3_LBU) || (i_funct3 == F3_LHU);
        end
        OPCODE_STORE: begin
            alu_src   = 1'b1;
            mem_write = 1'b1;
            legal     = (i_funct3 == F3_SB) || (i_funct3 == F3_SH) || (i_funct3 == F3_SW);
        end
        OPCODE_BRANCH: begin
            alu_op  = ALUOP_SUB;
            branch  = 1'b1;
            legal   = (i_funct3 == F3_BEQ) || (i_funct3 == F3_BNE);
        end
        OPCODE_LUI: begin
            reg_write = 1'b1;
            alu_src   = 1'b1;
            alu_op    = ALUOP_PASS_B;
            legal     = 1'b1;
        end
        OPCODE_JAL: begin
            reg_write  = 1'b1;
            mem_to_reg = MTR_PC4;
            jump       = JUMP_JAL;
            legal      = 1'b1;
        end
        OPCODE_JALR: begin
            reg_write  = 1'b1;
            alu_src    = 1'b1;
            mem_to_reg = MTR_PC4;
            jump       = JUMP_JALR;
            legal      = (i_funct3 == F3_JALR);
        end
        OPCODE_HALT: begin
            halt  = 1'b1;
            legal = 1'b1;
        end
        default: begin
            // opcode desconocido: legal queda en 0
        end
    endcase

    // Instruccion ilegal: se ignora (nop). Todas las señales con efecto en 0.
    if (!legal) begin
        reg_write  = 1'b0;
        alu_src    = 1'b0;
        alu_op     = ALUOP_ADD;
        mem_read   = 1'b0;
        mem_write  = 1'b0;
        mem_to_reg = MTR_ALU;
        branch     = 1'b0;
        jump       = JUMP_NONE;
        halt       = 1'b0;
    end
end

assign o_reg_write  = reg_write;
assign o_alu_src    = alu_src;
assign o_alu_op     = alu_op;
assign o_mem_read   = mem_read;
assign o_mem_write  = mem_write;
assign o_mem_to_reg = mem_to_reg;
assign o_branch     = branch;
assign o_jump       = jump;
assign o_halt       = halt;

endmodule
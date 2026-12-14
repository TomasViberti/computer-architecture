/* Etapa IF (Instruction Fetch)
----------------------------------------------------------------------
Busca la instrucción. Contiene el PC, la memoria de programa, el sumador
PC + 4 y el registro IF/ID.

El próximo PC es PC + 4, o i_redirect_pc si EX informa un salto.

Señales de control (las genera la hazard_unit y la etapa EX)
- i_enable:   0 = congela el PC y IF/ID. Gana sobre las demás.
- i_stall:    1 = el PC y IF/ID mantienen su valor (load-use o HALT).
- i_flush:    1 = IF/ID pasa a ser una burbuja (se descarta lo que se buscó).
- i_redirect: 1 = el próximo PC es i_redirect_pc (branch tomado, jal o jalr).
              Gana sobre i_stall: un salto siempre se acepta.
Prioridad en IF/ID: reset > i_enable > i_flush > i_stall > carga normal.

Burbuja: un nop (addi x0, x0, 0) con valid = 0. Las etapas siguientes la
tratan como cualquier instrucción; valid solo sirve para contar
instrucciones y para no informar errores de instrucciones descartadas.

PC fuera de la memoria: instr_mem devuelve HALT y marca el error. El error
viaja con su instrucción (o_ifid_imem_err) y solo se informa si esa
instrucción llega a WB.

Otras señales
- o_fetch_pc: PC que se está buscando en este ciclo (solo para debug).
- i_halted: permite escribir la memoria de programa. Lo calcula el módulo
  pipeline: vale 1 con el procesador detenido.
----------------------------------------------------------------------*/

module if_stage
#(
    parameter IMEM_DEPTH     = 256                  ,   // palabras de programa
    parameter IMEM_ADDR_BITS = $clog2(IMEM_DEPTH)       // no modificar
)
(
    input  wire                          clock               ,
    input  wire                          i_rst_n             ,   // activo en bajo
    input  wire                          i_enable            ,
    input  wire                          i_stall             ,
    input  wire                          i_flush             ,
    input  wire                          i_redirect          ,
    input  wire [31 : 0]                 i_redirect_pc       ,

    // Carga de programa (Debug Unit)
    input  wire                          i_halted            ,
    input  wire                          i_imem_write_enable ,
    input  wire [IMEM_ADDR_BITS - 1 : 0] i_imem_write_addr   ,
    input  wire [31 : 0]                 i_imem_write_data   ,

    // Registro IF/ID
    output reg  [31 : 0]                 o_ifid_pc           ,
    output reg  [31 : 0]                 o_ifid_pc_plus4     ,
    output reg  [31 : 0]                 o_ifid_instr        ,
    output reg                           o_ifid_valid        ,
    output reg                           o_ifid_imem_err     ,

    // PC que se esta buscando (para debug)
    output wire [31 : 0]                 o_fetch_pc
);

localparam [31 : 0] NOP = 32'h00000013;     // addi x0, x0, 0

// ---------------- PC ----------------

wire [31 : 0] pc_current;
(* keep = "true" *) wire [31 : 0] pc_plus4 = pc_current + 32'd4;
wire [31 : 0] pc_next  = i_redirect ? i_redirect_pc : pc_plus4;

assign o_fetch_pc = pc_current;

// El PC avanza si esta habilitado y no hay stall; un salto siempre se acepta
wire          pc_en    = i_enable & (i_redirect | ~i_stall);

pc u_pc (
    .clock          (clock      ),
    .i_rst_n        (i_rst_n    ),
    .i_enable       (pc_en      ),
    .i_next_pc      (pc_next    ),
    .o_current_pc   (pc_current )
);

// ---------------- MEMORIA DE PROGRAMA ----------------

wire [31 : 0] instr;
wire          imem_err;

instr_mem #(
    .DEPTH          (IMEM_DEPTH )
) u_instr_mem (
    .clock          (clock               ),
    .i_halted       (i_halted            ),
    .i_write_enable (i_imem_write_enable ),
    .i_write_addr   (i_imem_write_addr   ),
    .i_write_data   (i_imem_write_data   ),
    .i_pc           (pc_current          ),
    .o_instr        (instr               ),
    .o_addr_error   (imem_err            )
);

// ---------------- REGISTRO IF/ID ----------------

always @(posedge clock or negedge i_rst_n) begin
    if (!i_rst_n) begin
        o_ifid_pc       <= 32'd0;
        o_ifid_pc_plus4 <= 32'd0;
        o_ifid_instr    <= NOP;
        o_ifid_valid    <= 1'b0;
        o_ifid_imem_err <= 1'b0;
    end else if (i_enable) begin
        if (i_flush) begin
            o_ifid_pc       <= 32'd0;
            o_ifid_pc_plus4 <= 32'd0;
            o_ifid_instr    <= NOP;
            o_ifid_valid    <= 1'b0;
            o_ifid_imem_err <= 1'b0;
        end else if (!i_stall) begin
            o_ifid_pc       <= pc_current;
            o_ifid_pc_plus4 <= pc_plus4;
            o_ifid_instr    <= instr;
            o_ifid_valid    <= 1'b1;
            o_ifid_imem_err <= imem_err;
        end
    end
end

endmodule
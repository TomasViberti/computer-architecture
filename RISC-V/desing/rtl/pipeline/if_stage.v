/* Etapa IF (Instruction Fetch)
----------------------------------------------------------------------
Contiene el PC, la memoria de programa, el sumador PC + 4 y el registro
de pipeline IF/ID (el registro de salida de la etapa).

    PC -> instr_mem -> | IF/ID |
     ^                    pc, pc+4, instr, valid, imem_err
     |
    mux: i_redirect ? i_redirect_pc : PC + 4

Señales de control (las genera la hazard_unit y la etapa EX):
----------------------------------------------------------------------
| Señal         | Efecto
| i_enable      | 0 = congela TODO (PC e IF/ID). Gana sobre las demas.
| i_stall       | 1 = el PC y el IF/ID mantienen su valor (stall por load-use,
|               |     o frenado de la busqueda por HALT).
| i_flush       | 1 = el IF/ID pasa a ser una burbuja (se descarta lo que
|               |     se esta buscando).
| i_redirect    | 1 = el proximo PC es i_redirect_pc (salto tomado, jal, jalr).
|               |     Gana sobre i_stall: el PC siempre acepta el salto.
----------------------------------------------------------------------
Prioridad en el registro IF/ID: reset > enable > flush > stall > carga.

Burbuja: instruccion NOP (addi x0, x0, 0) con valid = 0. Es un nop real,
asi las etapas siguientes no necesitan tratarla distinto; valid sirve solo
para contar instrucciones retiradas y para los errores.

Direccion fuera de rango: instr_mem devuelve HALT y activa el error. El
error viaja en o_ifid_imem_err junto con su instruccion, y solo cuenta si
esa instruccion llega a WB (una busqueda descartada no genera error).

o_fetch_pc: PC que se esta buscando en este ciclo (solo para debug).

i_halted: habilita la escritura de la memoria de programa. Lo calcula el
modulo pipeline: 1 cuando el procesador esta detenido (enable = 0 o fin).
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

// keep: PC + 4 se calcula aparte y el mux de i_redirect queda despues del
// sumador (si no, la sintesis lo mete antes y alarga el camino critico)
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
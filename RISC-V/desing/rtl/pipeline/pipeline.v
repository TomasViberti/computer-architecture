/* Pipeline RISC-V (RV32I) de 5 etapas
----------------------------------------------------------------------
Este módulo solo conecta las etapas. Cada una tiene su propio registro de
salida.

Salidas de estado
- o_halt:   sube cuando el HALT llega a WB y queda en 1 hasta el reset.
- o_pc:     PC de la instrucción que está en WB; al llegar el HALT, el PC del
            HALT.
- o_retire: pulso por cada instrucción que sale del pipeline (sin el HALT).
- o_imem_addr_error / o_dmem_addr_error: errores de memoria. Salen de WB, así
  que solo cuentan si la instrucción llega hasta ahí.

Lectura de debug (para la Debug Unit)
- i_debug_latch_sel / i_debug_latch_word: eligen el latch (0 = IF/ID,
  1 = ID/EX, 2 = EX/MEM, 3 = MEM/WB) y la palabra dentro de él.
- o_debug_latch_data: esa palabra. Es combinacional: no cambia el estado.
----------------------------------------------------------------------*/

module pipeline
#(
    parameter IMEM_DEPTH     = 256                  ,   // palabras de programa
    parameter DMEM_DEPTH     = 256                  ,   // palabras de datos
    parameter DMEM_ADDR_BITS = $clog2(DMEM_DEPTH)   ,   // no modificar
    parameter IMEM_ADDR_BITS = $clog2(IMEM_DEPTH)       // no modificar
)
(
    input  wire                          clock               ,
    input  wire                          i_rst_n             ,   // activo en bajo
    input  wire                          i_enable            ,   // 1 = el procesador ejecuta

    // Carga de programa (Debug Unit)
    input  wire                          i_imem_write_enable ,
    input  wire [IMEM_ADDR_BITS - 1 : 0] i_imem_write_addr   ,   // indice de palabra
    input  wire [31 : 0]                 i_imem_write_data   ,

    // Estado para observar / depurar
    output wire [31 : 0]                 o_pc                ,
    output wire                          o_halt              ,
    output wire                          o_retire            ,
    output wire                          o_imem_addr_error   ,
    output wire                          o_dmem_addr_error   ,

    // Lectura de debug (Debug Unit)
    input  wire [4 : 0]                  i_debug_reg_addr    ,
    output wire [31 : 0]                 o_debug_reg_data    ,
    input  wire [DMEM_ADDR_BITS - 1 : 0] i_debug_mem_addr    ,
    output wire [31 : 0]                 o_debug_mem_data   ,
    input  wire [1 : 0]                  i_debug_latch_sel  ,   // 0 IF/ID, 1 ID/EX, 2 EX/MEM, 3 MEM/WB
    input  wire [2 : 0]                  i_debug_latch_word ,   // palabra dentro del latch
    output reg  [31 : 0]                 o_debug_latch_data
);

// ---------------------------------------------------------------------
// Señales entre etapas
// ---------------------------------------------------------------------

// IF/ID
wire [31 : 0]   ifid_pc, ifid_pc_plus4, ifid_instr;
wire            ifid_valid, ifid_imem_err;
wire [31 : 0]   fetch_pc;

// ID hacia la hazard_unit
wire [4 : 0]    id_rs1, id_rs2;
wire            id_uses_rs1, id_uses_rs2, id_halt;

// ID/EX
wire [31 : 0]   idex_pc, idex_pc_plus4, idex_rs1_data, idex_rs2_data, idex_imm;
wire [4 : 0]    idex_rs1, idex_rs2, idex_rd;
wire [2 : 0]    idex_funct3;
wire            idex_valid, idex_imem_err;
wire            idex_reg_write, idex_alu_src, idex_mem_read, idex_mem_write;
wire [3 : 0]    idex_alu_ctrl;
wire [1 : 0]    idex_mem_to_reg, idex_jump;
wire            idex_branch, idex_halt;

// EX
wire            redirect;
wire [31 : 0]   redirect_pc;
wire [1 : 0]    forward_a, forward_b;

// EX/MEM
wire [31 : 0]   exmem_result, exmem_store_data, exmem_pc;
wire [4 : 0]    exmem_rd;
wire [2 : 0]    exmem_funct3;
wire            exmem_valid, exmem_imem_err, exmem_reg_write;
wire            exmem_mem_read, exmem_mem_write, exmem_mem_to_reg, exmem_halt;

// MEM/WB
wire [31 : 0]   memwb_result, memwb_mem_data, memwb_pc;
wire [4 : 0]    memwb_rd;
wire            memwb_valid, memwb_imem_err, memwb_dmem_err;
wire            memwb_reg_write, memwb_mem_to_reg, memwb_halt;

// WB
wire            wb_reg_write, wb_retire, wb_halt, wb_imem_err, wb_dmem_err;
wire [4 : 0]    wb_rd;
wire [31 : 0]   wb_data, wb_halt_pc;

// hazard_unit
wire            if_stall, if_flush, id_bubble, id_flush;

// La memoria de programa solo se escribe con el procesador detenido
wire            halted = ~i_enable | wb_halt;

// ---------------------------------------------------------------------
// Etapas
// ---------------------------------------------------------------------

if_stage #(
    .IMEM_DEPTH             (IMEM_DEPTH         )
) u_if (
    .clock                  (clock              ),
    .i_rst_n                (i_rst_n            ),
    .i_enable               (i_enable           ),
    .i_stall                (if_stall           ),
    .i_flush                (if_flush           ),
    .i_redirect             (redirect           ),
    .i_redirect_pc          (redirect_pc        ),
    .i_halted               (halted             ),
    .i_imem_write_enable    (i_imem_write_enable),
    .i_imem_write_addr      (i_imem_write_addr  ),
    .i_imem_write_data      (i_imem_write_data  ),
    .o_ifid_pc              (ifid_pc            ),
    .o_ifid_pc_plus4        (ifid_pc_plus4      ),
    .o_ifid_instr           (ifid_instr         ),
    .o_ifid_valid           (ifid_valid         ),
    .o_ifid_imem_err        (ifid_imem_err      ),
    .o_fetch_pc             (fetch_pc           )
);

id_stage u_id (
    .clock                  (clock              ),
    .i_rst_n                (i_rst_n            ),
    .i_enable               (i_enable           ),
    .i_bubble               (id_bubble          ),
    .i_flush                (id_flush           ),
    .i_ifid_pc              (ifid_pc            ),
    .i_ifid_pc_plus4        (ifid_pc_plus4      ),
    .i_ifid_instr           (ifid_instr         ),
    .i_ifid_valid           (ifid_valid         ),
    .i_ifid_imem_err        (ifid_imem_err      ),
    .i_wb_reg_write         (wb_reg_write       ),
    .i_wb_rd                (wb_rd              ),
    .i_wb_data              (wb_data            ),
    .i_debug_reg_addr       (i_debug_reg_addr   ),
    .o_debug_reg_data       (o_debug_reg_data   ),
    .o_id_rs1               (id_rs1             ),
    .o_id_rs2               (id_rs2             ),
    .o_id_uses_rs1          (id_uses_rs1        ),
    .o_id_uses_rs2          (id_uses_rs2        ),
    .o_id_halt              (id_halt            ),
    .o_idex_pc              (idex_pc            ),
    .o_idex_pc_plus4        (idex_pc_plus4      ),
    .o_idex_rs1_data        (idex_rs1_data      ),
    .o_idex_rs2_data        (idex_rs2_data      ),
    .o_idex_imm             (idex_imm           ),
    .o_idex_rs1             (idex_rs1           ),
    .o_idex_rs2             (idex_rs2           ),
    .o_idex_rd              (idex_rd            ),
    .o_idex_funct3          (idex_funct3        ),
    .o_idex_valid           (idex_valid         ),
    .o_idex_imem_err        (idex_imem_err      ),
    .o_idex_reg_write       (idex_reg_write     ),
    .o_idex_alu_src         (idex_alu_src       ),
    .o_idex_alu_ctrl        (idex_alu_ctrl      ),
    .o_idex_mem_read        (idex_mem_read      ),
    .o_idex_mem_write       (idex_mem_write     ),
    .o_idex_mem_to_reg      (idex_mem_to_reg    ),
    .o_idex_branch          (idex_branch        ),
    .o_idex_jump            (idex_jump          ),
    .o_idex_halt            (idex_halt          )
);

ex_stage u_ex (
    .clock                  (clock              ),
    .i_rst_n                (i_rst_n            ),
    .i_enable               (i_enable           ),
    .i_idex_pc              (idex_pc            ),
    .i_idex_pc_plus4        (idex_pc_plus4      ),
    .i_idex_rs1_data        (idex_rs1_data      ),
    .i_idex_rs2_data        (idex_rs2_data      ),
    .i_idex_imm             (idex_imm           ),
    .i_idex_rd              (idex_rd            ),
    .i_idex_funct3          (idex_funct3        ),
    .i_idex_valid           (idex_valid         ),
    .i_idex_imem_err        (idex_imem_err      ),
    .i_idex_reg_write       (idex_reg_write     ),
    .i_idex_alu_src         (idex_alu_src       ),
    .i_idex_alu_ctrl        (idex_alu_ctrl      ),
    .i_idex_mem_read        (idex_mem_read      ),
    .i_idex_mem_write       (idex_mem_write     ),
    .i_idex_mem_to_reg      (idex_mem_to_reg    ),
    .i_idex_branch          (idex_branch        ),
    .i_idex_jump            (idex_jump          ),
    .i_idex_halt            (idex_halt          ),
    .i_forward_a            (forward_a          ),
    .i_forward_b            (forward_b          ),
    .i_fwd_exmem_data       (exmem_result       ),
    .i_fwd_memwb_data       (wb_data            ),
    .o_redirect             (redirect           ),
    .o_redirect_pc          (redirect_pc        ),
    .o_exmem_result         (exmem_result       ),
    .o_exmem_store_data     (exmem_store_data   ),
    .o_exmem_pc             (exmem_pc           ),
    .o_exmem_rd             (exmem_rd           ),
    .o_exmem_funct3         (exmem_funct3       ),
    .o_exmem_valid          (exmem_valid        ),
    .o_exmem_imem_err       (exmem_imem_err     ),
    .o_exmem_reg_write      (exmem_reg_write    ),
    .o_exmem_mem_read       (exmem_mem_read     ),
    .o_exmem_mem_write      (exmem_mem_write    ),
    .o_exmem_mem_to_reg     (exmem_mem_to_reg   ),
    .o_exmem_halt           (exmem_halt         )
);

mem_stage #(
    .DMEM_DEPTH             (DMEM_DEPTH         )
) u_mem (
    .clock                  (clock              ),
    .i_rst_n                (i_rst_n            ),
    .i_enable               (i_enable           ),
    .i_exmem_result         (exmem_result       ),
    .i_exmem_store_data     (exmem_store_data   ),
    .i_exmem_pc             (exmem_pc           ),
    .i_exmem_rd             (exmem_rd           ),
    .i_exmem_funct3         (exmem_funct3       ),
    .i_exmem_valid          (exmem_valid        ),
    .i_exmem_imem_err       (exmem_imem_err     ),
    .i_exmem_reg_write      (exmem_reg_write    ),
    .i_exmem_mem_read       (exmem_mem_read     ),
    .i_exmem_mem_write      (exmem_mem_write    ),
    .i_exmem_mem_to_reg     (exmem_mem_to_reg   ),
    .i_exmem_halt           (exmem_halt         ),
    .i_debug_mem_addr       (i_debug_mem_addr   ),
    .o_debug_mem_data       (o_debug_mem_data   ),
    .o_memwb_result         (memwb_result       ),
    .o_memwb_mem_data       (memwb_mem_data     ),
    .o_memwb_pc             (memwb_pc           ),
    .o_memwb_rd             (memwb_rd           ),
    .o_memwb_valid          (memwb_valid        ),
    .o_memwb_imem_err       (memwb_imem_err     ),
    .o_memwb_dmem_err       (memwb_dmem_err     ),
    .o_memwb_reg_write      (memwb_reg_write    ),
    .o_memwb_mem_to_reg     (memwb_mem_to_reg   ),
    .o_memwb_halt           (memwb_halt         )
);

wb_stage u_wb (
    .clock                  (clock              ),
    .i_rst_n                (i_rst_n            ),
    .i_enable               (i_enable           ),
    .i_memwb_result         (memwb_result       ),
    .i_memwb_mem_data       (memwb_mem_data     ),
    .i_memwb_pc             (memwb_pc           ),
    .i_memwb_rd             (memwb_rd           ),
    .i_memwb_valid          (memwb_valid        ),
    .i_memwb_imem_err       (memwb_imem_err     ),
    .i_memwb_dmem_err       (memwb_dmem_err     ),
    .i_memwb_reg_write      (memwb_reg_write    ),
    .i_memwb_mem_to_reg     (memwb_mem_to_reg   ),
    .i_memwb_halt           (memwb_halt         ),
    .o_wb_reg_write         (wb_reg_write       ),
    .o_wb_rd                (wb_rd              ),
    .o_wb_data              (wb_data            ),
    .o_wb_retire            (wb_retire          ),
    .o_wb_halt              (wb_halt            ),
    .o_wb_halt_pc           (wb_halt_pc         ),
    .o_wb_imem_err          (wb_imem_err        ),
    .o_wb_dmem_err          (wb_dmem_err        )
);

// ---------------------------------------------------------------------
// Unidades de riesgos
// ---------------------------------------------------------------------

forwarding_unit u_fwd (
    .i_idex_rs1             (idex_rs1           ),
    .i_idex_rs2             (idex_rs2           ),
    .i_exmem_rd             (exmem_rd           ),
    .i_exmem_reg_write      (exmem_reg_write    ),
    .i_memwb_rd             (memwb_rd           ),
    .i_memwb_reg_write      (memwb_reg_write    ),
    .o_forward_a            (forward_a          ),
    .o_forward_b            (forward_b          )
);

hazard_unit u_hazard (
    .clock                  (clock              ),
    .i_rst_n                (i_rst_n            ),
    .i_enable               (i_enable           ),
    .i_id_rs1               (id_rs1             ),
    .i_id_rs2               (id_rs2             ),
    .i_id_uses_rs1          (id_uses_rs1        ),
    .i_id_uses_rs2          (id_uses_rs2        ),
    .i_id_halt              (id_halt            ),
    .i_idex_mem_read        (idex_mem_read      ),
    .i_idex_rd              (idex_rd            ),
    .i_ex_redirect          (redirect           ),
    .o_if_stall             (if_stall           ),
    .o_if_flush             (if_flush           ),
    .o_id_bubble            (id_bubble          ),
    .o_id_flush             (id_flush           )
);

// ---------------------------------------------------------------------
// Lectura de los latches (debug). Las palabras que no existen valen 0.
// ---------------------------------------------------------------------

always @(*) begin
    o_debug_latch_data = 32'd0;
    case (i_debug_latch_sel)
        2'd0: case (i_debug_latch_word)                                  // IF/ID
            3'd0: o_debug_latch_data = ifid_pc;
            3'd1: o_debug_latch_data = ifid_instr;
            3'd2: o_debug_latch_data = {30'd0, ifid_imem_err, ifid_valid};
            3'd3: o_debug_latch_data = fetch_pc;                         // PC que se esta buscando
            default: ;
        endcase
        2'd1: case (i_debug_latch_word)                                  // ID/EX
            3'd0: o_debug_latch_data = idex_pc;
            3'd1: o_debug_latch_data = idex_rs1_data;
            3'd2: o_debug_latch_data = idex_rs2_data;
            3'd3: o_debug_latch_data = idex_imm;
            3'd4: o_debug_latch_data = {14'd0, idex_funct3, idex_rd, idex_rs2, idex_rs1};
            3'd5: o_debug_latch_data = {16'd0, idex_imem_err, idex_valid, idex_halt, idex_jump,
                                        idex_branch, idex_mem_to_reg, idex_mem_write, idex_mem_read,
                                        idex_alu_ctrl, idex_alu_src, idex_reg_write};
            default: ;
        endcase
        2'd2: case (i_debug_latch_word)                                  // EX/MEM
            3'd0: o_debug_latch_data = exmem_result;
            3'd1: o_debug_latch_data = exmem_store_data;
            3'd2: o_debug_latch_data = exmem_pc;
            3'd3: o_debug_latch_data = {17'd0, exmem_halt, exmem_mem_to_reg, exmem_mem_write,
                                        exmem_mem_read, exmem_reg_write, exmem_imem_err,
                                        exmem_valid, exmem_funct3, exmem_rd};
            default: ;
        endcase
        default: case (i_debug_latch_word)                               // MEM/WB
            3'd0: o_debug_latch_data = memwb_result;
            3'd1: o_debug_latch_data = memwb_mem_data;
            3'd2: o_debug_latch_data = memwb_pc;
            3'd3: o_debug_latch_data = {21'd0, memwb_halt, memwb_mem_to_reg, memwb_reg_write,
                                        memwb_dmem_err, memwb_imem_err, memwb_valid, memwb_rd};
            default: ;
        endcase
    endcase
end

// ---------------------------------------------------------------------
// Salidas
// ---------------------------------------------------------------------

assign o_pc              = wb_halt_pc;
assign o_halt            = wb_halt;
assign o_retire          = wb_retire;
assign o_imem_addr_error = wb_imem_err;
assign o_dmem_addr_error = wb_dmem_err;

endmodule
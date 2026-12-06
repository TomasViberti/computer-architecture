/* Etapa WB
----------------------------------------------------------------------
Ultima etapa: elige el dato a escribir en el banco de registros y
entrega al exterior el estado de la instruccion que se retira.

  - o_wb_data: dato de memoria (load) o resultado de ALU / PC+4.
    Va al regfile (ID) y al forwarding de EX.
  - o_wb_halt sube cuando el HALT llega a WB (pipeline vaciado) y queda
    en 1 hasta el reset. o_wb_halt_pc es el PC de ese HALT.
  - o_wb_retire: la instruccion de WB sale del pipeline en este flanco.
    No cuenta el HALT ni las burbujas; sirve para el contador de la
    Debug Unit.
  - Los errores de imem/dmem solo se informan si la instruccion es
    valida, es decir, si realmente llego a WB.
----------------------------------------------------------------------*/

module wb_stage
(
    input  wire             clock               ,
    input  wire             i_rst_n             ,   // activo en bajo
    input  wire             i_enable            ,

    // Registro MEM/WB
    input  wire [31 : 0]    i_memwb_result      ,
    input  wire [31 : 0]    i_memwb_mem_data    ,
    input  wire [31 : 0]    i_memwb_pc          ,
    input  wire [4 : 0]     i_memwb_rd          ,
    input  wire             i_memwb_valid       ,
    input  wire             i_memwb_imem_err    ,
    input  wire             i_memwb_dmem_err    ,
    input  wire             i_memwb_reg_write   ,
    input  wire             i_memwb_mem_to_reg  ,
    input  wire             i_memwb_halt        ,

    // Write back (hacia id_stage y forwarding)
    output wire             o_wb_reg_write      ,
    output wire [4 : 0]     o_wb_rd             ,
    output wire [31 : 0]    o_wb_data           ,

    // Estado hacia el top / Debug Unit
    output wire             o_wb_retire         ,
    output wire             o_wb_halt           ,
    output wire [31 : 0]    o_wb_halt_pc        ,
    output wire             o_wb_imem_err       ,
    output wire             o_wb_dmem_err
);

// ---------------------------------------------------------------------
// Write back
// ---------------------------------------------------------------------
assign o_wb_reg_write = i_memwb_reg_write;
assign o_wb_rd        = i_memwb_rd;
assign o_wb_data      = i_memwb_mem_to_reg ? i_memwb_mem_data : i_memwb_result;

// ---------------------------------------------------------------------
// HALT: se detecta en WB y se retiene (despues del HALT solo hay burbujas)
// ---------------------------------------------------------------------
wire halt_now = i_memwb_valid && i_memwb_halt;

reg          halted;
reg [31 : 0] halt_pc;

always @(posedge clock or negedge i_rst_n) begin
    if (!i_rst_n) begin
        halted  <= 1'b0;
        halt_pc <= 32'd0;
    end else if (i_enable && halt_now && !halted) begin
        halted  <= 1'b1;
        halt_pc <= i_memwb_pc;
    end
end

assign o_wb_halt    = halt_now || halted;
assign o_wb_halt_pc = halted ? halt_pc : i_memwb_pc;

// ---------------------------------------------------------------------
// Retiro y errores
// ---------------------------------------------------------------------
assign o_wb_retire   = i_enable && i_memwb_valid && !i_memwb_halt;
assign o_wb_imem_err = i_memwb_valid && i_memwb_imem_err;
assign o_wb_dmem_err = i_memwb_valid && i_memwb_dmem_err;

endmodule
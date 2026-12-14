/* Unidad de riesgos (hazards)
----------------------------------------------------------------------
Genera las señales que frenan (stall) o descartan (flush) instrucciones
en el pipeline. Hay tres casos:

- Load-use: la instrucción de EX es un load y la de ID necesita su
  resultado. Se frena un ciclo: IF e IF/ID se quedan como están y
  ID/EX recibe una burbuja.
- Salto: EX informa que cambia el PC (branch tomado, jal o jalr). Se
  descartan las dos instrucciones que se buscaron de más: IF/ID e ID/EX.
- HALT: cuando el HALT está en ID se deja de buscar instrucciones. Esto
  se mantiene hasta el reset del procesador.
  Excepción: si en ese mismo ciclo EX informa un salto, el HALT era de un
  camino equivocado y se descarta.
----------------------------------------------------------------------*/

module hazard_unit
(
    input  wire             clock               ,
    input  wire             i_rst_n             ,
    input  wire             i_enable            ,

    // Instruccion en ID
    input  wire [4 : 0]     i_id_rs1            ,
    input  wire [4 : 0]     i_id_rs2            ,
    input  wire             i_id_uses_rs1       ,
    input  wire             i_id_uses_rs2       ,
    input  wire             i_id_halt           ,   // HALT valido en ID

    // Instruccion en EX (ID/EX)
    input  wire             i_idex_mem_read     ,
    input  wire [4 : 0]     i_idex_rd           ,
    input  wire             i_ex_redirect       ,

    // Hacia if_stage
    output wire             o_if_stall          ,
    output wire             o_if_flush          ,
    // Hacia id_stage
    output wire             o_id_bubble         ,   // burbuja por load-use
    output wire             o_id_flush              // descarta ID/EX por redirect
);

// ---------------------------------------------------------------------
// Load-use: el load en EX escribe un registro que la instruccion en ID lee
// ---------------------------------------------------------------------
wire load_use = i_idex_mem_read && (i_idex_rd != 5'd0) &&
                ((i_id_uses_rs1 && (i_idex_rd == i_id_rs1)) ||
                 (i_id_uses_rs2 && (i_idex_rd == i_id_rs2)));

// ---------------------------------------------------------------------
// HALT: se retiene cuando pasa por ID y se libera solo con reset
// ---------------------------------------------------------------------
reg halt_seen;

always @(posedge clock or negedge i_rst_n) begin
    if (!i_rst_n)
        halt_seen <= 1'b0;
    else if (i_enable && i_id_halt && !i_ex_redirect)
        halt_seen <= 1'b1;
end

wire halt_hold = (i_id_halt && !i_ex_redirect) || halt_seen;

// ---------------------------------------------------------------------
// Salidas
// ---------------------------------------------------------------------
assign o_if_stall  = load_use || halt_hold;
assign o_if_flush  = i_ex_redirect || halt_hold;
assign o_id_bubble = load_use;
assign o_id_flush  = i_ex_redirect;

endmodule
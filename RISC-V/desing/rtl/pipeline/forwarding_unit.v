/* Unidad de forwarding
----------------------------------------------------------------------
Combinacional. Para cada operando de la ALU (rs1 y rs2 de la instrucción
que está en EX) elige de dónde sale el dato:

    00 = lo leído en ID (registro ID/EX)
    01 = el resultado que está en EX/MEM (la instrucción de justo antes)
    10 = el dato que WB está por escribir (dos instrucciones antes)

Solo se adelanta si esa instrucción escribe un registro (reg_write = 1), el
registro no es x0 y es el mismo que lee la instrucción de EX.
Si coinciden las dos, gana EX/MEM porque es el resultado más reciente.
----------------------------------------------------------------------*/

module forwarding_unit
(
    // Registros fuente de la instruccion en EX (ID/EX)
    input  wire [4 : 0]     i_idex_rs1          ,
    input  wire [4 : 0]     i_idex_rs2          ,

    // Instruccion en MEM (EX/MEM)
    input  wire [4 : 0]     i_exmem_rd          ,
    input  wire             i_exmem_reg_write   ,

    // Instruccion en WB (MEM/WB)
    input  wire [4 : 0]     i_memwb_rd          ,
    input  wire             i_memwb_reg_write   ,

    output reg  [1 : 0]     o_forward_a         ,
    output reg  [1 : 0]     o_forward_b
);

localparam [1 : 0] FWD_NONE  = 2'b00;
localparam [1 : 0] FWD_EXMEM = 2'b01;
localparam [1 : 0] FWD_MEMWB = 2'b10;

// La instruccion escribe un registro que no es x0
wire exmem_writes = i_exmem_reg_write && (i_exmem_rd != 5'd0);
wire memwb_writes = i_memwb_reg_write && (i_memwb_rd != 5'd0);

always @(*) begin
    if (exmem_writes && (i_exmem_rd == i_idex_rs1))
        o_forward_a = FWD_EXMEM;
    else if (memwb_writes && (i_memwb_rd == i_idex_rs1))
        o_forward_a = FWD_MEMWB;
    else
        o_forward_a = FWD_NONE;

    if (exmem_writes && (i_exmem_rd == i_idex_rs2))
        o_forward_b = FWD_EXMEM;
    else if (memwb_writes && (i_memwb_rd == i_idex_rs2))
        o_forward_b = FWD_MEMWB;
    else
        o_forward_b = FWD_NONE;
end

endmodule
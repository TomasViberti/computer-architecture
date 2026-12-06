/* Banco de registros (RV32I)
----------------------------------------------------------------------
32 registros de 32 bits (x0 a x31).

- 2 lecturas combinacionales: las salidas siguen a i_rs1 e i_rs2 sin
  esperar el clock.
- 1 escritura sincronica: el dato se guarda en el flanco de subida del
  clock, solo si i_reg_write vale 1.
- x0 vale siempre 0: escribirlo no tiene efecto y leerlo devuelve 0.

WRITE_THROUGH:
- 0: igual que siempre. Si se lee un registro en el mismo
  ciclo en que se escribe, la lectura devuelve el valor viejo.
- 1: si se lee el registro que se esta escribiendo en ese ciclo, la
  lectura devuelve el dato que se esta escribiendo (i_write_data).
----------------------------------------------------------------------*/

module regfile
#(
    parameter NB_DATA       = 32 ,
    parameter NB_ADDR       = 5  ,
    parameter WRITE_THROUGH = 0
)
(
    input  wire                     clock           ,
    input  wire                     i_reg_write     ,
    input  wire [NB_ADDR - 1 : 0]   i_debug_addr    ,
    input  wire [NB_ADDR - 1 : 0]   i_rs1           ,
    input  wire [NB_ADDR - 1 : 0]   i_rs2           ,
    input  wire [NB_ADDR - 1 : 0]   i_rd            ,
    input  wire [NB_DATA - 1 : 0]   i_write_data    ,
    output wire [NB_DATA - 1 : 0]   o_read_data1    ,
    output wire [NB_DATA - 1 : 0]   o_read_data2    ,
    output wire [NB_DATA - 1 : 0]   o_debug_data
);

localparam NB_REGS = 2 ** NB_ADDR;

reg [NB_DATA - 1 : 0] regs [0 : NB_REGS - 1];

integer i;
initial begin
    for (i = 0; i < NB_REGS; i = i + 1)
        regs[i] = {NB_DATA{1'b0}};
end

// Se escribe solo si i_reg_write vale 1 y el destino no es x0
wire write_en = i_reg_write && (i_rd != {NB_ADDR{1'b0}});

// Escritura sincronica. Nunca se escribe x0.
always @(posedge clock) begin
    if (write_en)
        regs[i_rd] <= i_write_data;
end

// Write-through: la lectura toma el dato que se esta escribiendo en este ciclo
wire bypass1 = (WRITE_THROUGH != 0) && write_en && (i_rd == i_rs1);
wire bypass2 = (WRITE_THROUGH != 0) && write_en && (i_rd == i_rs2);

// Lecturas combinacionales. x0 siempre devuelve 0.
assign o_read_data1 = (i_rs1 == {NB_ADDR{1'b0}}) ? {NB_DATA{1'b0}} :
                      bypass1                    ? i_write_data     : regs[i_rs1];
assign o_read_data2 = (i_rs2 == {NB_ADDR{1'b0}}) ? {NB_DATA{1'b0}} :
                      bypass2                    ? i_write_data     : regs[i_rs2];

// Lectura de debug (Debug Unit).
assign o_debug_data = (i_debug_addr == {NB_ADDR{1'b0}}) ? {NB_DATA{1'b0}} : regs[i_debug_addr];

endmodule
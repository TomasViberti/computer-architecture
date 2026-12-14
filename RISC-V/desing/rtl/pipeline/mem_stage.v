/* Etapa MEM (acceso a memoria)
----------------------------------------------------------------------
Lee o escribe la memoria de datos (data_mem) y guarda el resultado en
MEM/WB. La dirección es el result que viene de EX/MEM.

- La lectura es combinacional y la escritura sincrónica.
- La escritura solo ocurre con i_enable = 1, para que una instrucción
  detenida en el paso a paso no repita su efecto.
- Un acceso fuera de rango no se realiza y se marca en o_memwb_dmem_err,
  que viaja con su instrucción hasta WB.
- i_enable = 0 congela MEM/WB.
----------------------------------------------------------------------*/

module mem_stage #(
    parameter DMEM_DEPTH     = 256                      ,
    parameter DMEM_ADDR_BITS = $clog2(DMEM_DEPTH)           // no modificar
)(
    input  wire                         clock                   ,
    input  wire                         i_rst_n                 ,   // activo en bajo
    input  wire                         i_enable                ,

    // Registro EX/MEM
    input  wire [31 : 0]                i_exmem_result          ,
    input  wire [31 : 0]                i_exmem_store_data      ,
    input  wire [31 : 0]                i_exmem_pc              ,
    input  wire [4 : 0]                 i_exmem_rd              ,
    input  wire [2 : 0]                 i_exmem_funct3          ,
    input  wire                         i_exmem_valid           ,
    input  wire                         i_exmem_imem_err        ,
    input  wire                         i_exmem_reg_write       ,
    input  wire                         i_exmem_mem_read        ,
    input  wire                         i_exmem_mem_write       ,
    input  wire                         i_exmem_mem_to_reg      ,
    input  wire                         i_exmem_halt            ,

    // Debug Unit
    input  wire [DMEM_ADDR_BITS - 1 : 0] i_debug_mem_addr       ,
    output wire [31 : 0]                o_debug_mem_data        ,

    // Registro MEM/WB
    output reg  [31 : 0]                o_memwb_result          ,   // ALU o PC+4
    output reg  [31 : 0]                o_memwb_mem_data        ,   // dato leido (load)
    output reg  [31 : 0]                o_memwb_pc              ,
    output reg  [4 : 0]                 o_memwb_rd              ,
    output reg                          o_memwb_valid           ,
    output reg                          o_memwb_imem_err        ,
    output reg                          o_memwb_dmem_err        ,
    output reg                          o_memwb_reg_write       ,
    output reg                          o_memwb_mem_to_reg      ,
    output reg                          o_memwb_halt
);

wire [31 : 0] mem_rdata;
wire          mem_addr_err;

data_mem #(
    .DEPTH          (DMEM_DEPTH         )
) data_mem_inst (
    .clock          (clock                                  ),
    .i_addr         (i_exmem_result                         ),
    .i_wdata        (i_exmem_store_data                     ),
    .i_memread      (i_exmem_mem_read                       ),
    .i_memwrite     (i_exmem_mem_write && i_enable          ),
    .i_funct3       (i_exmem_funct3                         ),
    .i_debug_addr   (i_debug_mem_addr                       ),
    .o_rdata        (mem_rdata                              ),
    .o_addr_error   (mem_addr_err                           ),
    .o_debug_data   (o_debug_mem_data                       )
);

always @(posedge clock or negedge i_rst_n) begin
    if (!i_rst_n) begin
        o_memwb_result     <= 32'd0;
        o_memwb_mem_data   <= 32'd0;
        o_memwb_pc         <= 32'd0;
        o_memwb_rd         <= 5'd0;
        o_memwb_valid      <= 1'b0;
        o_memwb_imem_err   <= 1'b0;
        o_memwb_dmem_err   <= 1'b0;
        o_memwb_reg_write  <= 1'b0;
        o_memwb_mem_to_reg <= 1'b0;
        o_memwb_halt       <= 1'b0;
    end else if (i_enable) begin
        o_memwb_result     <= i_exmem_result;
        o_memwb_mem_data   <= mem_rdata;
        o_memwb_pc         <= i_exmem_pc;
        o_memwb_rd         <= i_exmem_rd;
        o_memwb_valid      <= i_exmem_valid;
        o_memwb_imem_err   <= i_exmem_imem_err;
        o_memwb_dmem_err   <= mem_addr_err;
        o_memwb_reg_write  <= i_exmem_reg_write;
        o_memwb_mem_to_reg <= i_exmem_mem_to_reg;
        o_memwb_halt       <= i_exmem_halt;
    end
end

endmodule
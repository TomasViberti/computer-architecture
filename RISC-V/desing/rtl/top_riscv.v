module top_riscv
#(
    parameter CLK_FREQ   = 100_000_000  ,   // Hz, clock de la placa
    parameter BAUD_RATE  = 115200       ,
    parameter IMEM_DEPTH = 256          ,   // palabras de programa
    parameter DMEM_DEPTH = 256          ,   // palabras de datos
    parameter TIMEOUT_MS = 100              // silencio maximo dentro de un comando
)
(
    input  wire         clock       ,   // 100 MHz de la placa
    input  wire         i_rst_n     ,   // switch, activo en bajo: 1 = funciona, 0 = reset
    input  wire         i_uart_rx   ,   // RsRx: de la PC a la FPGA
    output wire         o_uart_tx   ,   // RsTx: de la FPGA a la PC
    output wire [2 : 0] o_led
);

localparam IMEM_ADDR_BITS = $clog2(IMEM_DEPTH);
localparam DMEM_ADDR_BITS = $clog2(DMEM_DEPTH);

// ---------------- reset ----------------
// Se activa en cuanto el switch baja a 0 y se suelta sincronizado con el clock.
// Al configurarse la FPGA arranca en reset aunque el switch ya este en 1 (valor inicial 00).
(* ASYNC_REG = "TRUE" *) reg [1 : 0] rst_sync = 2'b00;   // arranca en reset (valor inicial de la FPGA)
always @(posedge clock or negedge i_rst_n) begin
    if (!i_rst_n) rst_sync <= 2'b00;
    else          rst_sync <= {rst_sync[0], 1'b1};
end
wire rst_n = rst_sync[1];

// ---------------- UART ----------------
wire         tick;
wire [7 : 0] rx_data;
wire         rx_valid;
wire [7 : 0] tx_data;
wire         tx_start;
wire         tx_busy;

baud_rate_gen #(
    .CLK_FREQ  (CLK_FREQ ),
    .BAUD_RATE (BAUD_RATE)
) u_baud (
    .clock   (clock ),
    .i_rst_n (rst_n ),
    .o_tick  (tick  )
);

uart_rx u_rx (
    .clock   (clock     ),
    .i_rst_n (rst_n     ),
    .i_tick  (tick      ),
    .i_rx    (i_uart_rx ),
    .o_data  (rx_data   ),
    .o_valid (rx_valid  )
);

uart_tx u_tx (
    .clock      (clock     ),
    .i_rst_n    (rst_n     ),
    .i_tick     (tick      ),
    .i_tx_start (tx_start  ),
    .i_data     (tx_data   ),
    .o_tx       (o_uart_tx ),
    .o_tx_done  (          ),
    .o_tx_busy  (tx_busy   )
);

// ---------------- Debug Unit <-> pipeline ----------------
wire                        cpu_rst_n;
wire                        cpu_enable;
wire                        cpu_halt;
wire                        cpu_retire;
wire [31 : 0]               cpu_pc;
wire                        imem_err;
wire                        dmem_err;
wire                        imem_we;
wire [IMEM_ADDR_BITS-1 : 0] imem_waddr;
wire [31 : 0]               imem_wdata;
wire [4 : 0]                dbg_reg_addr;
wire [31 : 0]               dbg_reg_data;
wire [DMEM_ADDR_BITS-1 : 0] dbg_mem_addr;
wire [31 : 0]               dbg_mem_data;
wire [1 : 0]                dbg_latch_sel;
wire [2 : 0]                dbg_latch_word;
wire [31 : 0]               dbg_latch_data;

debug_unit #(
    .IMEM_DEPTH (IMEM_DEPTH),
    .DMEM_DEPTH (DMEM_DEPTH),
    .CLK_FREQ   (CLK_FREQ  ),
    .TIMEOUT_MS (TIMEOUT_MS)
) u_debug (
    .clock            (clock          ),
    .i_rst_n          (rst_n          ),
    // UART
    .i_rx_data        (rx_data        ),
    .i_rx_valid       (rx_valid       ),
    .i_tx_busy        (tx_busy        ),
    .o_tx_data        (tx_data        ),
    .o_tx_start       (tx_start       ),
    // procesador
    .o_cpu_rst_n      (cpu_rst_n      ),
    .o_cpu_enable     (cpu_enable     ),
    .i_cpu_halt       (cpu_halt       ),
    .i_cpu_retire     (cpu_retire     ),
    .i_cpu_pc         (cpu_pc         ),
    .i_imem_err       (imem_err       ),
    .i_dmem_err       (dmem_err       ),
    // carga de programa
    .o_imem_we        (imem_we        ),
    .o_imem_waddr     (imem_waddr     ),
    .o_imem_wdata     (imem_wdata     ),
    // lectura de debug
    .o_dbg_reg_addr   (dbg_reg_addr   ),
    .i_dbg_reg_data   (dbg_reg_data   ),
    .o_dbg_mem_addr   (dbg_mem_addr   ),
    .i_dbg_mem_data   (dbg_mem_data   ),
    .o_dbg_latch_sel  (dbg_latch_sel  ),
    .o_dbg_latch_word (dbg_latch_word ),
    .i_dbg_latch_data (dbg_latch_data )
);

pipeline #(
    .IMEM_DEPTH (IMEM_DEPTH),
    .DMEM_DEPTH (DMEM_DEPTH)
) u_cpu (
    .clock               (clock          ),
    .i_rst_n             (cpu_rst_n      ),
    .i_enable            (cpu_enable     ),
    .i_imem_write_enable (imem_we        ),
    .i_imem_write_addr   (imem_waddr     ),
    .i_imem_write_data   (imem_wdata     ),
    .o_pc                (cpu_pc         ),
    .o_halt              (cpu_halt       ),
    .o_retire            (cpu_retire     ),
    .o_imem_addr_error   (imem_err       ),
    .o_dmem_addr_error   (dmem_err       ),
    .i_debug_reg_addr    (dbg_reg_addr   ),
    .o_debug_reg_data    (dbg_reg_data   ),
    .i_debug_mem_addr    (dbg_mem_addr   ),
    .o_debug_mem_data    (dbg_mem_data   ),
    .i_debug_latch_sel   (dbg_latch_sel  ),
    .i_debug_latch_word  (dbg_latch_word ),
    .o_debug_latch_data  (dbg_latch_data )
);

// ---------------- LEDs ----------------
assign o_led[0] = rst_n;
assign o_led[1] = cpu_rst_n;
assign o_led[2] = cpu_enable;

endmodule
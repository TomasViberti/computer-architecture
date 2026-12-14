`timescale 1ns / 1ps

// Testbench del top con el pipeline para comparar un programa con el modelo en Python.
// El modelo de la PC carga RUTA_PROGRAMA por UART (LOAD), lo ejecuta (RUN), recibe el estado final
// y escribe RUTA_ESTADO y RUTA_RELOJ con el mismo formato que pipeline_from_file_tb. El que juzga
// es el modelo (riscv_model.py): este testbench solo comprueba que el protocolo se complete.
// Sirve tambien para run_random:  --tb top_fpga_pipeline_from_file_tb
//
// Poner en RUTA_PROGRAMA, RUTA_ESTADO y RUTA_RELOJ rutas absolutas con barras normales (/).
// La UART va a 115200 baud: cada programa son unos 170 ms simulados.

module top_riscv_from_file_tb;

localparam BAUD       = 115200;
localparam real BIT_NS = 1.0e9 / BAUD;
localparam IMEM_DEPTH = 256;
localparam DMEM_DEPTH = 256;

localparam OFF_PC    = 2;
localparam OFF_RET   = 6;
localparam OFF_CLK   = 10;
localparam OFF_REG   = 14;
localparam OFF_NW    = OFF_REG + 128 + 4 * 18;       // despues de los latches
localparam OFF_MEM   = OFF_NW + 2;
localparam LEN_FINAL = OFF_MEM + 4 * DMEM_DEPTH;

localparam RUTA_PROGRAMA = "C:/Users/GastonCapdevila/Documents/UNC/ARQdC/computer-architecture/RISC-V/scripts/outputs/machine_code.txt";
localparam RUTA_ESTADO   = "C:/Users/GastonCapdevila/Documents/UNC/ARQdC/computer-architecture/RISC-V/scripts/outputs/rtl_state.txt";
localparam RUTA_RELOJ    = "C:/Users/GastonCapdevila/Documents/UNC/ARQdC/computer-architecture/RISC-V/scripts/outputs/rtl_clocks.txt";

reg         i_clk = 1'b0;
reg         i_rst_n = 1'b1;             // el switch arranca en 1
reg         i_uart_rx = 1'b1;           // PC -> FPGA
wire        o_uart_tx;                  // FPGA -> PC
wire [2:0]  o_led;

always #5 i_clk = ~i_clk;               // 100 MHz

top_riscv #(
    .IMEM_DEPTH (IMEM_DEPTH),
    .DMEM_DEPTH (DMEM_DEPTH)
) dut (
    .clock     (i_clk     ),
    .i_rst_n   (i_rst_n   ),
    .i_uart_rx (i_uart_rx ),
    .o_uart_tx (o_uart_tx ),
    .o_led     (o_led     )
);

// ---------------- modelo de la PC ----------------
task send_byte(input [7:0] b);
    integer i;
    begin
        i_uart_rx = 1'b0; #(BIT_NS);
        for (i = 0; i < 8; i = i + 1) begin i_uart_rx = b[i]; #(BIT_NS); end
        i_uart_rx = 1'b1; #(BIT_NS);
    end
endtask

task send_word(input [31:0] w);
    begin send_byte(w[7:0]); send_byte(w[15:8]); send_byte(w[23:16]); send_byte(w[31:24]); end
endtask

reg [7:0] rxq [0:4095];
integer   q_wr = 0, q_rd = 0;
reg [7:0] rcv;
integer   ri;
always @(negedge o_uart_tx) begin : pc_rx
    #(BIT_NS * 1.5);
    for (ri = 0; ri < 8; ri = ri + 1) begin rcv[ri] = o_uart_tx; #(BIT_NS); end
    rxq[q_wr % 4096] = rcv;
    q_wr = q_wr + 1;
end

task recv_byte(output [7:0] b, output ok, input integer timeout_us);
    integer t;
    begin
        t = 0;
        while (q_rd == q_wr && t < timeout_us * 5) begin #200; t = t + 1; end
        if (q_rd != q_wr) begin b = rxq[q_rd % 4096]; q_rd = q_rd + 1; ok = 1'b1; end
        else              begin b = 8'h00; ok = 1'b0; end
    end
endtask

// ---------------- programa y estado ----------------
reg [31:0] prog [0:IMEM_DEPTH-1];
integer    n_words;
reg [7:0]  pkt [0:LEN_FINAL-1];

function [31:0] w32(input integer off);
    w32 = {pkt[off + 3], pkt[off + 2], pkt[off + 1], pkt[off]};
endfunction

task leer_programa;
    integer fd, r, n, idx;
    reg [31:0]      palabra;
    reg [8*256-1:0] linea;
    begin
        n_words = 0;
        fd = $fopen(RUTA_PROGRAMA, "r");
        if (fd == 0) begin $display("ERROR: no se pudo abrir %0s", RUTA_PROGRAMA); $finish; end
        r = $fgets(linea, fd);
        while (r != 0) begin
            n = $sscanf(linea, "prog[%d] = 32'h%h;", idx, palabra);
            if (n == 2 && idx >= 0 && idx < IMEM_DEPTH) begin
                prog[idx] = palabra;
                if (idx + 1 > n_words) n_words = idx + 1;
            end
            r = $fgets(linea, fd);
        end
        $fclose(fd);
        if (n_words == 0) begin $display("ERROR: no hay ninguna linea prog[n] = 32'h...; en %0s", RUTA_PROGRAMA); $finish; end
        $display("Programa leido de %0s: %0d palabras", RUTA_PROGRAMA, n_words);
    end
endtask

task escribir_estado;
    integer fd, i, nw;
    reg [31:0] w;
    begin
        fd = $fopen(RUTA_ESTADO, "w");
        if (fd == 0) begin $display("ERROR: no se pudo abrir %0s para escribir", RUTA_ESTADO); $finish; end
        $fdisplay(fd, "PC=%08h", w32(OFF_PC));
        $fdisplay(fd, "CICLOS=%0d", w32(OFF_RET));
        $fdisplay(fd, "HALT=%0d", pkt[1][0]);
        $fdisplay(fd, "ERROR_IMEM=%0d", pkt[1][1]);
        $fdisplay(fd, "ERROR_DMEM=%0d", pkt[1][2]);
        for (i = 0; i < 32; i = i + 1) $fdisplay(fd, "x%0d=%08h", i, w32(OFF_REG + 4 * i));
        nw = {pkt[OFF_NW + 1], pkt[OFF_NW]};
        for (i = 0; i < nw; i = i + 1) begin
            w = w32(OFF_MEM + 4 * i);
            if (w != 32'h0) $fdisplay(fd, "MEM[0x%08h]=%08h", i * 4, w);
        end
        $fclose(fd);
        fd = $fopen(RUTA_RELOJ, "w");
        if (fd == 0) begin $display("ERROR: no se pudo abrir %0s para escribir", RUTA_RELOJ); $finish; end
        $fdisplay(fd, "CICLOS_RELOJ=%0d", w32(OFF_CLK));
        $fclose(fd);
    end
endtask

// ---------------- prueba ----------------
integer i;
reg [7:0] b; reg ok;
reg fallo;

initial begin
    fallo = 1'b0;
    // la Debug Unit sale de reset sola; se espera a que el sistema este fuera de reset
    while (o_led[0] !== 1'b1) #1000;
    #(1000.0);

    leer_programa;

    // LOAD
    send_byte(8'h01); send_byte(n_words[7:0]); send_byte(n_words[15:8]);
    for (i = 0; i < n_words; i = i + 1) send_word(prog[i]);
    recv_byte(b, ok, 20000);
    if (!ok || b !== 8'h00) begin
        $display("ERROR: respuesta al LOAD = %h (hubo respuesta = %0d), se esperaba 00", b, ok);
        fallo = 1'b1;
    end

    // RUN
    if (!fallo) begin
        send_byte(8'h02);
        recv_byte(b, ok, 20000);
        if (!ok || b !== 8'h00) begin
            $display("ERROR: respuesta al RUN = %h (hubo respuesta = %0d), se esperaba 00", b, ok);
            fallo = 1'b1;
        end
    end

    // Paquete 10
    if (!fallo) begin
        for (i = 0; i < LEN_FINAL && !fallo; i = i + 1) begin
            recv_byte(b, ok, 300000);
            if (!ok) begin
                $display("ERROR: el paquete de estado se corto en el byte %0d de %0d", i, LEN_FINAL);
                fallo = 1'b1;
            end else pkt[i] = b;
        end
    end
    if (!fallo && pkt[0] !== 8'h10) begin
        $display("ERROR: el tipo del paquete es %h, se esperaba 10", pkt[0]);
        fallo = 1'b1;
    end

    if (!fallo) begin
        escribir_estado;
        $display("top_fpga_pipeline_from_file_tb: estado escrito. PC final = %h, CICLOS = %0d, CICLOS_RELOJ = %0d",
                 w32(OFF_PC), w32(OFF_RET), w32(OFF_CLK));
    end else
        $display("top_fpga_pipeline_from_file_tb: FALLO, no se escribio el estado");
    $finish;
end

// Seguro contra cuelgues: 1 s simulado (el retardo tiene que entrar en 32 bits con signo)
initial begin #1_000_000_000; $display("top_fpga_pipeline_from_file_tb: TIMEOUT"); $finish; end

endmodule
`timescale 1ns / 1ps

// Testbench funcional del top con el pipeline, visto desde los pines de la placa.
// El modelo de la PC maneja el clock de 100 MHz, el switch de reset (1 = funciona, 0 = reset)
// y la linea serie a 115200 baud. Hace:
//   1. Programa que nunca termina (jal x0, 0): se carga, se ejecuta, no llega ninguna respuesta;
//      se baja y se sube el switch y se comprueba que el procesador se detiene.
//   2. Comando desconocido: la Debug Unit responde 01 y descarta lo que sigue hasta que haya silencio.
//   3. Programa corto de 5 instrucciones (con forwarding y un load-use), con resultados que se
//      conocen de antemano:   RUN -> paquete 10, MEM -> paquete 12, y RUN otra vez sin LOAD.
//   4. El mismo programa paso a paso (STEP): 10 pasos, la sesion termina sola cuando llega el HALT.
//      Se comprueba el estado final contra el del RUN, los contadores en cada paso y los latches
//      de los primeros pasos.
// Al final imprime un resumen con todos los errores.
// La comparacion de un programa grande contra el modelo la hace top_fpga_pipeline_from_file_tb.
// La simulacion completa son unos 0.4 s simulados: en xsim puede tardar un par de minutos.

module top_riscv_tb;

localparam BAUD       = 115200;
localparam real BIT_NS = 1.0e9 / BAUD;
localparam IMEM_DEPTH = 256;
localparam DMEM_DEPTH = 256;
localparam TIMEOUT_MS = 2;      // silencio que la Debug Unit espera tras un error (el real es 100 ms)

// Posiciones en los paquetes 10 y 11
localparam NLAT      = 18;
localparam OFF_PC    = 2;
localparam OFF_RET   = 6;
localparam OFF_CLK   = 10;
localparam OFF_REG   = 14;
localparam OFF_LAT   = OFF_REG + 128;
localparam LEN_STEP  = OFF_LAT + 4 * NLAT;                  // 214: paquete 11
localparam OFF_NW    = LEN_STEP;
localparam OFF_MEM   = OFF_NW + 2;
localparam LEN_FINAL = OFF_MEM + 4 * DMEM_DEPTH;            // paquete 10
localparam LEN_MEM   = 1 + 2 + 4 * DMEM_DEPTH;              // paquete 12

// Programa corto: x1 = 5, x2 = 12, MEM[0] = 12, x3 = 12, x4 = 17 (1 load-use, sin saltos)
localparam [31:0] P0 = 32'h00500093;    // addi x1, x0, 5
localparam [31:0] P1 = 32'h00708113;    // addi x2, x1, 7
localparam [31:0] P2 = 32'h00202023;    // sw   x2, 0(x0)
localparam [31:0] P3 = 32'h00002183;    // lw   x3, 0(x0)
localparam [31:0] P4 = 32'h00118233;    // add  x4, x3, x1
localparam [31:0] P5 = 32'h0000000B;    // HALT
localparam integer SHORT_RET   = 5;     // instrucciones retiradas
localparam integer SHORT_CLK   = 10;    // N + 4 + L = 5 + 4 + 1
localparam [31:0]  SHORT_PC    = 32'h14;

reg         i_clk = 1'b0;
reg         i_rst_n = 1'b1;             // el switch arranca en 1
reg         i_uart_rx = 1'b1;           // PC -> FPGA
wire        o_uart_tx;                  // FPGA -> PC
wire [2:0]  o_led;

always #5 i_clk = ~i_clk;               // 100 MHz

top_riscv #(
    .IMEM_DEPTH (IMEM_DEPTH),
    .DMEM_DEPTH (DMEM_DEPTH),
    .TIMEOUT_MS (TIMEOUT_MS)
) dut (
    .clock     (i_clk     ),
    .i_rst_n   (i_rst_n   ),
    .i_uart_rx (i_uart_rx ),
    .o_uart_tx (o_uart_tx ),
    .o_led     (o_led     )
);

// ---------------- registro de errores ----------------
integer errors = 0;
reg [8*160-1:0] errlog [0:31];
reg [8*160-1:0] tmp;

task registrar(input [8*160-1:0] msg);
    begin
        if (errors < 32) errlog[errors] = msg;
        errors = errors + 1;
        $display("ERROR %0d (t = %0t): %0s", errors, $time, msg);
    end
endtask

task check(input cond, input [8*160-1:0] msg);
    begin if (!cond) registrar(msg); end
endtask

task check32(input [31:0] got, input [31:0] exp, input [8*80-1:0] msg);
    begin
        if (got !== exp) begin
            $sformat(tmp, "%0s: obtenido %h, esperado %h", msg, got, exp);
            registrar(tmp);
        end
    end
endtask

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

task expect_ok(input [8*60-1:0] msg);
    reg [7:0] b; reg ok;
    begin
        recv_byte(b, ok, 20000);
        if (!ok || b !== 8'h00) begin
            $sformat(tmp, "%0s: respuesta %h (hubo respuesta = %0d), se esperaba 00", msg, b, ok);
            registrar(tmp);
        end
    end
endtask

task expect_byte(input [7:0] exp, input [8*60-1:0] msg);
    reg [7:0] b; reg ok;
    begin
        recv_byte(b, ok, 20000);
        if (!ok || b !== exp) begin
            $sformat(tmp, "%0s: respuesta %h (hubo respuesta = %0d), se esperaba %h", msg, b, ok, exp);
            registrar(tmp);
        end
    end
endtask

// Espera (hasta 1 ms) a que el sistema salga de reset
task esperar_fuera_de_reset(input [8*60-1:0] msg);
    integer t;
    begin
        t = 0;
        while (o_led[0] !== 1'b1 && t < 1000) begin #1000; t = t + 1; end
        if (o_led[0] !== 1'b1) begin
            $sformat(tmp, "%0s: el sistema no sale de reset (led = %b)", msg, o_led);
            registrar(tmp);
        end
    end
endtask

// ---------------- paquetes ----------------
reg [7:0] pkt [0:2047];
reg [31:0] mem_a [0:DMEM_DEPTH-1];      // memoria de datos recibida en el paquete 10 del programa corto
reg [31:0] reg_a [0:31];                // registros recibidos en ese mismo paquete

function [31:0] w32(input integer off);
    w32 = {pkt[off + 3], pkt[off + 2], pkt[off + 1], pkt[off]};
endfunction

task recv_packet(input integer n, output ok);
    integer i;
    reg [7:0] b; reg k;
    begin
        ok = 1'b1;
        for (i = 0; i < n; i = i + 1) begin
            recv_byte(b, k, 300000);
            if (!k) begin
                $sformat(tmp, "el paquete se corto en el byte %0d de %0d", i, n);
                registrar(tmp);
                ok = 1'b0;
                i = n;
            end else pkt[i] = b;
        end
    end
endtask

reg [31:0] prog [0:IMEM_DEPTH-1];
integer    n_words;

task enviar_load;
    integer i;
    begin
        send_byte(8'h01); send_byte(n_words[7:0]); send_byte(n_words[15:8]);
        for (i = 0; i < n_words; i = i + 1) send_word(prog[i]);
    end
endtask

task programa_corto;
    begin
        prog[0] = P0; prog[1] = P1; prog[2] = P2; prog[3] = P3; prog[4] = P4; prog[5] = P5;
        n_words = 6;
    end
endtask

// Comprueba los registros y la cabecera de un paquete 10 / 11 del programa corto, ya recibido
task check_corto(input [7:0] tipo, input [7:0] flags, input [31:0] pc, input integer ret,
                 input integer clk, input [8*60-1:0] msg);
    begin
        check32(pkt[0],        tipo,  {msg, " tipo"});
        check32(pkt[1],        flags, {msg, " flags"});
        check32(w32(OFF_PC),   pc,    {msg, " PC"});
        check32(w32(OFF_RET),  ret,   {msg, " CICLOS"});
        check32(w32(OFF_CLK),  clk,   {msg, " CICLOS_RELOJ"});
    end
endtask

task check_regs_cortos(input [8*60-1:0] msg);
    integer i;
    begin
        for (i = 0; i < 32; i = i + 1) begin
            case (i)
                1:       check32(w32(OFF_REG + 4 * i), 32'd5,  {msg, " x1"});
                2:       check32(w32(OFF_REG + 4 * i), 32'd12, {msg, " x2"});
                3:       check32(w32(OFF_REG + 4 * i), 32'd12, {msg, " x3"});
                4:       check32(w32(OFF_REG + 4 * i), 32'd17, {msg, " x4"});
                default: ;       // el resto no se comprueba: los registros no se borran entre programas
            endcase
        end
        check32(w32(OFF_REG), 32'd0, {msg, " x0"});
    end
endtask

// ---------------- reglas que se vigilan siempre ----------------
// La Debug Unit manda el reset y el enable; el procesador no se habilita durante un LOAD.
integer wiring_err = 0;
always @(posedge i_clk) begin
    if (dut.u_cpu.i_rst_n !== dut.u_debug.o_cpu_rst_n || dut.u_cpu.i_enable !== dut.u_debug.o_cpu_enable) wiring_err = wiring_err + 1;
end

// ---------------- prueba ----------------
integer k, i;
integer ret_prev;
reg paquete_ok;
reg [31:0] lat_w;

initial begin
    $timeformat(-6, 3, " us", 0);

    esperar_fuera_de_reset("al arrancar");
    #(1000.0);
    check(o_uart_tx === 1'b1, "tx tiene que estar en reposo (1)");

    // ---- 1. programa que no termina + reset por switch ----
    n_words = 1; prog[0] = 32'h0000_006F;                    // jal x0, 0
    enviar_load;
    expect_ok("OK de LOAD (bucle)");
    send_byte(8'h02);
    expect_ok("OK de RUN (bucle)");
    #(3_000_000.0);                                          // 3 ms
    check(o_led[2] === 1'b1, "el procesador tendria que seguir ejecutando el bucle");
    check(q_rd == q_wr,      "no tendria que llegar nada: el programa no termina");
    i_rst_n = 1'b0; #(1000.0);
    check(o_led[0] === 1'b0, "con el switch en 0 el sistema tiene que estar en reset");
    i_rst_n = 1'b1;
    esperar_fuera_de_reset("despues del reset por switch");
    #(500.0);
    check(o_led[2] === 1'b0 && o_led[1] === 1'b0, "despues del reset el procesador tiene que estar detenido y en reset");
    $display("Reset por switch: el programa que no termina se corto");

    // ---- 2. comando desconocido ----
    send_byte(8'h7F);
    expect_byte(8'h01, "comando desconocido");
    send_byte(8'h01); send_byte(8'h02); send_byte(8'h03);         // basura que la Debug Unit tiene que descartar
    #(3.0 * TIMEOUT_MS * 1_000_000.0);                            // silencio: la Debug Unit vuelve a atender
    check(q_rd == q_wr, "no tendria que llegar nada mas tras el comando desconocido");
    $display("Comando desconocido: respondio 01 y se resincronizo");

    // ---- 3. programa corto con RUN, MEM y RUN otra vez ----
    $display("\n----- Programa corto: RUN -----");
    programa_corto;
    enviar_load;
    expect_ok("OK de LOAD (corto)");
    send_byte(8'h02);
    expect_ok("OK de RUN (corto)");
    recv_packet(LEN_FINAL, paquete_ok);
    if (paquete_ok) begin
        check_corto(8'h10, 8'h01, SHORT_PC, SHORT_RET, SHORT_CLK, "RUN corto:");
        check_regs_cortos("RUN corto:");
        check32({pkt[OFF_NW + 1], pkt[OFF_NW]}, DMEM_DEPTH, "RUN corto: cantidad de palabras");
        check32(w32(OFF_MEM), 32'd12, "RUN corto: MEM[0]");
        // el HALT esta en MEM/WB (palabra 3 del latch 3 = indice 17, bit 10)
        // En el RUN la Debug Unit corta el enable un ciclo despues de que el HALT llega a WB:
        // el HALT ya salio de MEM/WB y el pipeline queda vacio (valid = bit 5 de la palabra 3 de MEM/WB)
        lat_w = w32(OFF_LAT + 4 * 17);
        check(lat_w[5] === 1'b0, "RUN corto: el pipeline tiene que quedar vacio (MEM/WB sin instruccion valida)");
        for (i = 0; i < 32; i = i + 1) reg_a[i] = w32(OFF_REG + 4 * i);
        for (i = 0; i < DMEM_DEPTH; i = i + 1) mem_a[i] = w32(OFF_MEM + 4 * i);
    end
    #(2000.0);
    check(o_led[1] === 1'b0 && o_led[2] === 1'b0, "despues del RUN el procesador tiene que quedar detenido y en reset");

    send_byte(8'h04);
    recv_packet(LEN_MEM, paquete_ok);
    if (paquete_ok) begin
        check32(pkt[0], 32'h12, "MEM: tipo");
        check32({pkt[2], pkt[1]}, DMEM_DEPTH, "MEM: cantidad de palabras");
        for (i = 0; i < DMEM_DEPTH; i = i + 1)
            if (w32(3 + 4 * i) !== mem_a[i]) begin
                $sformat(tmp, "MEM: palabra %0d = %h, el RUN mando %h", i, w32(3 + 4 * i), mem_a[i]);
                registrar(tmp);
            end
    end
    #(300_000.0);
    check(q_rd == q_wr, "bytes de mas despues de MEM");

    // RUN otra vez, sin LOAD: arranca de PC = 0 y da el mismo resultado
    send_byte(8'h02);
    expect_ok("OK del segundo RUN");
    recv_packet(LEN_FINAL, paquete_ok);
    if (paquete_ok) begin
        check_corto(8'h10, 8'h01, SHORT_PC, SHORT_RET, SHORT_CLK, "RUN repetido:");
        for (i = 0; i < 32; i = i + 1)
            if (w32(OFF_REG + 4 * i) !== reg_a[i]) begin
                $sformat(tmp, "RUN repetido: x%0d = %h, el primer RUN mando %h", i, w32(OFF_REG + 4 * i), reg_a[i]);
                registrar(tmp);
            end
        check32(w32(OFF_MEM), 32'd12, "RUN repetido: MEM[0]");
    end
    #(300_000.0);
    check(q_rd == q_wr, "bytes de mas despues del segundo RUN");

    // ---- 4. programa corto paso a paso ----
    $display("\n----- Programa corto: STEP -----");
    ret_prev = 0;
    for (k = 1; k <= SHORT_CLK; k = k + 1) begin
        send_byte(8'h03);
        recv_packet(LEN_STEP, paquete_ok);
        if (paquete_ok) begin
            check32(pkt[0], 32'h11, "STEP: tipo");
            check32(pkt[1], (k == SHORT_CLK) ? 32'h01 : 32'h00, "STEP: flags (HALT solo en el ultimo)");
            check32(w32(OFF_CLK), k, "STEP: CICLOS_RELOJ");
            check(w32(OFF_RET) >= ret_prev && w32(OFF_RET) <= SHORT_RET, "STEP: CICLOS no decrece y no pasa del total");
            ret_prev = w32(OFF_RET);
            if (k == SHORT_CLK) begin   // en el paso en que el HALT llega a WB, esta en MEM/WB
                lat_w = w32(OFF_LAT + 4 * 17);
                check(lat_w[10] === 1'b1 && lat_w[5] === 1'b1, "STEP final: el HALT tiene que estar (valido) en el latch MEM/WB");
                check32(w32(OFF_LAT + 4 * 16), SHORT_PC, "STEP final: pc del HALT en MEM/WB");
            end
            if (k == 1) begin       // IF/ID tras el primer ciclo: la instruccion 0, valida, y el PC ya apunta a la 1
                check32(w32(OFF_LAT + 4 * 0), 32'd0, "STEP 1: IF/ID pc");
                check32(w32(OFF_LAT + 4 * 1), P0,    "STEP 1: IF/ID instr");
                check32(w32(OFF_LAT + 4 * 2) & 32'h3, 32'h1, "STEP 1: IF/ID valid y sin error");
                check32(w32(OFF_LAT + 4 * 3), 32'd4, "STEP 1: PC de fetch");
            end
            if (k == 2) begin
                check32(w32(OFF_LAT + 4 * 0), 32'd4, "STEP 2: IF/ID pc");
                check32(w32(OFF_LAT + 4 * 1), P1,    "STEP 2: IF/ID instr");
                check32(w32(OFF_LAT + 4 * 4), 32'd0, "STEP 2: ID/EX pc de la instr 0");
                check32(w32(OFF_LAT + 4 * 7), 32'd5, "STEP 2: ID/EX imm de la instr 0 (addi x1, x0, 5)");
            end
        end
        #(2000.0);
        check(o_led[2] === 1'b0, "STEP: enable tiene que volver a 0");
        if (k < SHORT_CLK) check(o_led[1] === 1'b1, "STEP: la sesion tiene que seguir entre pasos");
        else               check(o_led[1] === 1'b0, "STEP: la sesion tiene que terminar en el HALT");
        check(q_rd == q_wr, "STEP: bytes de mas despues del paquete");
    end
    // Estado final del paso a paso = estado del RUN
    check32(pkt[1], 32'h01, "STEP final: flags");
    check32(w32(OFF_PC),  SHORT_PC,  "STEP final: PC");
    check32(w32(OFF_RET), SHORT_RET, "STEP final: CICLOS");
    check32(w32(OFF_CLK), SHORT_CLK, "STEP final: CICLOS_RELOJ");
    for (i = 0; i < 32; i = i + 1)
        if (w32(OFF_REG + 4 * i) !== reg_a[i]) begin
            $sformat(tmp, "STEP final: x%0d = %h, el RUN mando %h", i, w32(OFF_REG + 4 * i), reg_a[i]);
            registrar(tmp);
        end

    #(300_000.0);
    check(q_rd == q_wr,       "la FPGA mando bytes de mas al final");
    check(o_led[2] === 1'b0,  "al terminar, el procesador tiene que quedar detenido");
    check(wiring_err == 0,    "el reset y el enable del procesador no vienen de la Debug Unit");

    // ---- resumen ----
    $display("\n========== RESUMEN ==========");
    if (errors == 0) $display("OK: top_fpga_pipeline completo (0 errores)");
    else begin
        $display("HUBO %0d ERRORES:", errors);
        for (k = 0; k < errors && k < 32; k = k + 1) $display("  %0d) %0s", k + 1, errlog[k]);
    end
    $finish;
end

// Seguro contra cuelgues: 2 s simulados (el retardo tiene que entrar en 32 bits con signo)
initial begin #2_000_000_000; $display("TIMEOUT GLOBAL DEL TESTBENCH"); $finish; end

endmodule
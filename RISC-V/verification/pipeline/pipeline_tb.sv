`timescale 1ns / 1ps

// Testbench del pipeline (sin Debug Unit ni UART), version que LEE el programa desde un archivo.
// Lee las lineas  prog[n] = 32'h...;  de machine_code.txt (el que genera el ensamblador), lo carga
// por el puerto de escritura de la memoria de instrucciones, lo ejecuta hasta el HALT y escribe:
//   RUTA_ESTADO : estado final (mismo formato que el del monociclo)
//   RUTA_RELOJ  : ciclos de reloj que tardo (CICLOS_RELOJ=n)
//
// Con un programa nuevo no hay que tocar este archivo:
//   1) python assembler.py                    -> machine_code.txt
//   2) en Vivado: Restart (el archivo se vuelve a leer al empezar)
//   3) python monocycle_model.py              (compara el estado y los ciclos de reloj)
//
// Solo hay que ajustar RUTA_PROGRAMA, RUTA_ESTADO y RUTA_RELOJ una vez (rutas absolutas con /).
//
// CICLOS = instrucciones retiradas (pulsos de o_retire, sin el HALT): debe dar lo mismo que el
// modelo. CICLOS_RELOJ = ciclos de reloj con i_enable = 1 hasta que sube o_halt.
//
// Archivos a incluir en la simulacion: todo pipeline/ (pipeline.v y sus modulos), pc.v,
// instr_mem.v, control_unit.v, alu_control.v, imm_gen.v, alu.v, regfile.v (el de core/, con
// WRITE_THROUGH) y data_mem.v.

module pipeline_from_file_tb;   // nombre distinto al de los otros testbenches para que no choquen

localparam PROG_LEN   = 256;   // palabras que se cargan; lo que no se pega queda en HALT
localparam DMEM_DEPTH = 256;   // palabras de la memoria de datos (igual que el pipeline)
localparam MAX_CYCLES = 2000;  // ciclos de reloj maximos (el pipeline necesita mas que el monociclo)

localparam RUTA_PROGRAMA = "C:/Users/GastonCapdevila/Documents/UNC/ARQdC/computer-architecture/RISC-V/scripts/outputs/machine_code.txt";
localparam RUTA_ESTADO = "C:/Users/GastonCapdevila/Documents/UNC/ARQdC/computer-architecture/RISC-V/scripts/outputs/rtl_state.txt";
localparam RUTA_RELOJ  = "C:/Users/GastonCapdevila/Documents/UNC/ARQdC/computer-architecture/RISC-V/scripts/outputs/rtl_clocks.txt";

reg         clock = 1'b0;
always #5 clock = ~clock;

reg         rst_n = 1'b0, enable = 1'b0;
reg         we = 1'b0;
reg  [7:0]  waddr = 0;
reg  [31:0] wdata = 0;

wire [31:0] pc, dbg_reg, dbg_mem;
wire        halt, retire, imem_err, dmem_err;

integer k, cycles;
integer exec_cycles  = 0;      // instrucciones retiradas
integer clock_cycles = 0;      // ciclos de reloj hasta el HALT
reg imem_err_seen = 1'b0, dmem_err_seen = 1'b0;
reg [31:0] prog [0:PROG_LEN-1];

pipeline dut (
    .clock(clock),
    .i_rst_n(rst_n),
    .i_enable(enable),
    .i_imem_write_enable(we),
    .i_imem_write_addr(waddr),
    .i_imem_write_data(wdata),
    .o_pc(pc),
    .o_halt(halt),
    .o_retire(retire),
    .o_imem_addr_error(imem_err),
    .o_dmem_addr_error(dmem_err),
    .i_debug_reg_addr(5'd0),
    .o_debug_reg_data(dbg_reg),
    .i_debug_mem_addr(8'd0),
    .o_debug_mem_data(dbg_mem)
);

// Lectura de registros y memoria de datos desde adentro del pipeline
function [31:0] reg_val;
    input [4:0] r;
    reg_val = (r == 0) ? 32'b0 : dut.u_id.u_regfile.regs[r];
endfunction

function [31:0] mem_word;
    input integer idx;
    mem_word = {dut.u_mem.data_mem_inst.mem_b3[idx], dut.u_mem.data_mem_inst.mem_b2[idx],
                dut.u_mem.data_mem_inst.mem_b1[idx], dut.u_mem.data_mem_inst.mem_b0[idx]};
endfunction

task write_word;
    input [7:0]  a;
    input [31:0] d;
    begin
        @(negedge clock);
        waddr = a; wdata = d; we = 1'b1;
        @(posedge clock);
        #1 we = 1'b0;
    end
endtask

// Escribe el estado final y los ciclos de reloj
task escribir_estado;
    integer fd, i;
    reg [31:0] w;
    begin
        fd = $fopen(RUTA_ESTADO, "w");
        if (fd == 0) $display("ERROR: no se pudo abrir %0s para escribir el estado", RUTA_ESTADO);
        else begin
            $fdisplay(fd, "PC=%08h", pc);
            $fdisplay(fd, "CICLOS=%0d", exec_cycles);
            $fdisplay(fd, "HALT=%0d", halt);
            $fdisplay(fd, "ERROR_IMEM=%0d", imem_err_seen);
            $fdisplay(fd, "ERROR_DMEM=%0d", dmem_err_seen);
            for (i = 0; i < 32; i = i + 1) $fdisplay(fd, "x%0d=%08h", i, reg_val(i));
            for (i = 0; i < DMEM_DEPTH; i = i + 1) begin
                w = mem_word(i);
                if (w != 32'h0) $fdisplay(fd, "MEM[0x%08h]=%08h", i * 4, w);
            end
            $fclose(fd);
            $display("Estado final escrito en %0s", RUTA_ESTADO);
        end
        fd = $fopen(RUTA_RELOJ, "w");
        if (fd == 0) $display("ERROR: no se pudo abrir %0s para escribir los ciclos de reloj", RUTA_RELOJ);
        else begin
            $fdisplay(fd, "CICLOS_RELOJ=%0d", clock_cycles);
            $fclose(fd);
            $display("Ciclos de reloj escritos en %0s", RUTA_RELOJ);
        end
    end
endtask

// Lee de RUTA_PROGRAMA las lineas  prog[n] = 32'hXXXXXXXX;  (las demas lineas, como los
// comentarios, se ignoran). Lo que no aparece en el archivo queda en HALT.
task cargar_programa;
    integer fd, r, n, idx, cargadas;
    reg [31:0]      palabra;
    reg [8*256-1:0] linea;
    begin
        cargadas = 0;
        fd = $fopen(RUTA_PROGRAMA, "r");
        if (fd == 0) begin
            $display("ERROR: no se pudo abrir %0s (revisa RUTA_PROGRAMA)", RUTA_PROGRAMA);
            $finish;
        end
        r = $fgets(linea, fd);
        while (r != 0) begin
            n = $sscanf(linea, "prog[%d] = 32'h%h;", idx, palabra);
            if (n == 2) begin
                if (idx >= 0 && idx < PROG_LEN) begin
                    prog[idx] = palabra;
                    cargadas = cargadas + 1;
                end else
                    $display("ATENCION: prog[%0d] esta fuera de la memoria de programa, se ignora", idx);
            end
            r = $fgets(linea, fd);
        end
        $fclose(fd);
        if (cargadas == 0) begin
            $display("ERROR: no hay ninguna linea  prog[n] = 32'h...;  en %0s", RUTA_PROGRAMA);
            $finish;
        end
        $display("Programa leido de %0s: %0d palabras", RUTA_PROGRAMA, cargadas);
    end
endtask

// Monitor: una linea por instruccion retirada (PC de la instruccion que sale de WB)
always @(posedge clock)
    if (rst_n && retire)
        $display("  [retiro] PC = %h", dut.memwb_pc);

// Cuenta instrucciones retiradas y ciclos de reloj, y recuerda si alguna señal de error se activo
// (las señales de error son combinacionales)
always @(posedge clock) begin
    if (rst_n && retire)                exec_cycles  <= exec_cycles + 1;
    if (rst_n && enable && !halt)       clock_cycles <= clock_cycles + 1;
    if (imem_err)                       imem_err_seen <= 1'b1;
    if (enable && dmem_err)             dmem_err_seen <= 1'b1;
end

initial begin
    // ---------------- PROGRAMA (se lee de RUTA_PROGRAMA) ----------------
    for (k = 0; k < PROG_LEN; k = k + 1) prog[k] = 32'h0000000B;   // lo que no esta en el archivo queda en HALT
    cargar_programa;

    // ---------------- CARGA (procesador detenido) ----------------
    #50;
    for (k = 0; k < PROG_LEN; k = k + 1) write_word(k[7:0], prog[k]);

    // ---------------- EJECUCION ----------------
    @(negedge clock); rst_n = 1'b1;
    @(negedge clock); enable = 1'b1;
    cycles = 0;
    while (!halt && cycles < MAX_CYCLES) begin
        @(posedge clock); #1;
        cycles = cycles + 1;
    end

    // Dos ciclos mas detenido (para que se registren las señales de error) y se escribe el estado
    @(negedge clock); enable = 1'b0;
    repeat (2) @(posedge clock);
    #1;
    if (halt) $display("HALT alcanzado: %0d instrucciones retiradas, %0d ciclos de reloj (PC = %h)",
                       exec_cycles, clock_cycles, pc);
    else      $display("ATENCION: no llego al HALT en %0d ciclos", MAX_CYCLES);
    escribir_estado;
    $finish;
end

endmodule
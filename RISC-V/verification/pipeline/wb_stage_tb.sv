`timescale 1ns / 1ps

/* Testbench autoverificable de wb_stage.
   Archivos a incluir en la simulacion: wb_stage.v, wb_stage_tb.sv.
   Termina con "TODO OK" o con la cantidad de errores y el detalle.

   1) Casos dirigidos con valores absolutos (mux, burbuja, errores, HALT
      retenido, HALT descartado, enable = 0, reset).
   2) Aleatorio (50.000 ciclos, con enable y reset al azar) contra un
      modelo de referencia. */

module wb_stage_tb;

reg         clock = 1'b0;
reg         rst_n = 1'b0;
reg         enable = 1'b1;

reg  [31:0] m_result = 0, m_data = 0, m_pc = 0;
reg  [4:0]  m_rd = 0;
reg         m_valid = 0, m_ierr = 0, m_derr = 0, m_rw = 0, m_m2r = 0, m_halt = 0;

wire        w_rw, w_retire, w_halt, w_ierr, w_derr;
wire [4:0]  w_rd;
wire [31:0] w_data, w_halt_pc;

wb_stage dut (
    .clock              (clock      ),
    .i_rst_n            (rst_n      ),
    .i_enable           (enable     ),
    .i_memwb_result     (m_result   ),
    .i_memwb_mem_data   (m_data     ),
    .i_memwb_pc         (m_pc       ),
    .i_memwb_rd         (m_rd       ),
    .i_memwb_valid      (m_valid    ),
    .i_memwb_imem_err   (m_ierr     ),
    .i_memwb_dmem_err   (m_derr     ),
    .i_memwb_reg_write  (m_rw       ),
    .i_memwb_mem_to_reg (m_m2r      ),
    .i_memwb_halt       (m_halt     ),
    .o_wb_reg_write     (w_rw       ),
    .o_wb_rd            (w_rd       ),
    .o_wb_data          (w_data     ),
    .o_wb_retire        (w_retire   ),
    .o_wb_halt          (w_halt     ),
    .o_wb_halt_pc       (w_halt_pc  ),
    .o_wb_imem_err      (w_ierr     ),
    .o_wb_dmem_err      (w_derr     )
);

always #5 clock = ~clock;

integer errors = 0;
integer n;

// ---------------- modelo de referencia ----------------
reg        r_halted;
reg [31:0] r_halt_pc;

always @(posedge clock or negedge rst_n) begin
    if (!rst_n) begin
        r_halted  <= 1'b0;
        r_halt_pc <= 32'd0;
    end else if (enable && m_valid && m_halt && !r_halted) begin
        r_halted  <= 1'b1;
        r_halt_pc <= m_pc;
    end
end

task automatic check_model(input string name);
    reg        e_halt;
    reg [31:0] e_pc, e_data;
    begin
        e_halt = r_halted || (m_valid && m_halt);
        e_pc   = r_halted ? r_halt_pc : m_pc;
        e_data = m_m2r ? m_data : m_result;
        if (w_rw !== m_rw || w_rd !== m_rd || w_data !== e_data ||
            w_retire !== (enable && m_valid && !m_halt) ||
            w_halt !== e_halt || w_halt_pc !== e_pc ||
            w_ierr !== (m_valid && m_ierr) || w_derr !== (m_valid && m_derr)) begin
            errors = errors + 1;
            if (errors <= 10)
                $display("ERROR [%0s] t=%0t: rw=%b rd=%0d data=%h retire=%b halt=%b halt_pc=%h ierr=%b derr=%b | entradas v=%b h=%b m2r=%b en=%b",
                         name, $time, w_rw, w_rd, w_data, w_retire, w_halt, w_halt_pc, w_ierr, w_derr,
                         m_valid, m_halt, m_m2r, enable);
        end
    end
endtask

task automatic expect32(input string name, input [31:0] got, input [31:0] exp);
    begin
        if (got !== exp) begin
            errors = errors + 1;
            $display("ERROR [%0s]: obtenido %h, esperado %h", name, got, exp);
        end
    end
endtask

task automatic drive(input [31:0] result, input [31:0] data, input [31:0] pc, input [4:0] rd,
                     input valid, input ierr, input derr, input rw, input m2r, input halt);
    begin
        m_result = result; m_data = data; m_pc = pc; m_rd = rd;
        m_valid = valid; m_ierr = ierr; m_derr = derr; m_rw = rw; m_m2r = m2r; m_halt = halt;
        #1;
    end
endtask

task automatic tick;
    begin
        @(posedge clock); #1;
    end
endtask

// ---------------- secuencia principal ----------------
initial begin
    #12; rst_n = 1'b1;
    tick;

    // ---------- 1) dirigidos ----------
    //     result    data      pc     rd  v ie de rw m2r h
    drive(32'h11,   32'h22,   32'h10, 5,  1, 0, 0, 1, 0,  0);   // ALU
    expect32("ALU: dato",    w_data, 32'h11);
    expect32("ALU: rd",      {27'd0, w_rd}, 32'd5);
    expect32("ALU: reg_write", {31'd0, w_rw}, 32'd1);
    expect32("ALU: retire",  {31'd0, w_retire}, 32'd1);
    expect32("ALU: halt",    {31'd0, w_halt}, 32'd0);

    drive(32'h11,   32'h22,   32'h14, 6,  1, 0, 0, 1, 1,  0);   // load
    expect32("load: dato de memoria", w_data, 32'h22);

    drive(32'h11,   32'h22,   32'h18, 0,  1, 0, 0, 0, 0,  0);   // store
    expect32("store: sin reg_write", {31'd0, w_rw}, 32'd0);
    expect32("store: retire",        {31'd0, w_retire}, 32'd1);

    drive(32'h0,    32'h0,    32'h1C, 0,  0, 1, 1, 0, 0,  0);   // burbuja con errores
    expect32("burbuja: sin retire",    {31'd0, w_retire}, 32'd0);
    expect32("burbuja: sin imem_err",  {31'd0, w_ierr}, 32'd0);
    expect32("burbuja: sin dmem_err",  {31'd0, w_derr}, 32'd0);

    drive(32'h0,    32'h0,    32'h20, 0,  1, 1, 0, 0, 0,  0);   // error de imem valido
    expect32("imem_err valido", {31'd0, w_ierr}, 32'd1);
    expect32("dmem_err = 0",    {31'd0, w_derr}, 32'd0);
    drive(32'h0,    32'h0,    32'h24, 0,  1, 0, 1, 0, 0,  0);   // error de dmem valido
    expect32("dmem_err valido", {31'd0, w_derr}, 32'd1);

    // HALT en WB: sube en el mismo ciclo, no se cuenta y se retiene
    drive(32'h0,    32'h0,    32'h40, 0,  1, 0, 0, 0, 0,  1);
    expect32("HALT: o_halt",   {31'd0, w_halt}, 32'd1);
    expect32("HALT: pc",       w_halt_pc, 32'h40);
    expect32("HALT: sin retire", {31'd0, w_retire}, 32'd0);
    tick;                                                       // se latchea en el flanco
    drive(32'h0,    32'h0,    32'h44, 0,  0, 0, 0, 0, 0,  0);   // detras del HALT: burbuja
    expect32("HALT retenido",  {31'd0, w_halt}, 32'd1);
    expect32("HALT: pc retenido", w_halt_pc, 32'h40);
    expect32("burbuja tras HALT sin retire", {31'd0, w_retire}, 32'd0);
    tick; tick;
    expect32("HALT sigue retenido", {31'd0, w_halt}, 32'd1);
    expect32("HALT pc sigue",       w_halt_pc, 32'h40);

    // reset libera el HALT
    rst_n = 1'b0; #1; rst_n = 1'b1; #1;
    expect32("reset libera HALT", {31'd0, w_halt}, 32'd0);

    // HALT descartado (valid = 0): no cuenta como HALT
    drive(32'h0,    32'h0,    32'h50, 0,  0, 0, 0, 0, 0,  1);
    expect32("HALT invalido", {31'd0, w_halt}, 32'd0);
    tick;
    drive(32'h0,    32'h0,    32'h54, 0,  0, 0, 0, 0, 0,  0);
    expect32("HALT invalido no se retiene", {31'd0, w_halt}, 32'd0);

    // enable = 0: el HALT se ve pero no se latchea ni se cuenta
    enable = 1'b0;
    drive(32'h0,    32'h0,    32'h60, 0,  1, 0, 0, 0, 0,  1);
    expect32("enable=0: HALT visible", {31'd0, w_halt}, 32'd1);
    tick;
    drive(32'h0,    32'h0,    32'h64, 0,  0, 0, 0, 0, 0,  0);
    expect32("enable=0: HALT no latcheado", {31'd0, w_halt}, 32'd0);
    drive(32'h1,    32'h2,    32'h68, 3,  1, 0, 0, 1, 0,  0);
    expect32("enable=0: sin retire", {31'd0, w_retire}, 32'd0);
    enable = 1'b1; #1;
    expect32("enable=1: retire", {31'd0, w_retire}, 32'd1);

    // ---------- 2) aleatorio ----------
    for (n = 0; n < 50000; n = n + 1) begin
        tick;
        rst_n  = ($urandom % 300) != 0;
        enable = ($urandom % 8) != 0;
        drive($urandom, $urandom, $urandom, $urandom % 32,
              ($urandom % 4) != 0, $urandom % 2, $urandom % 2, $urandom % 2, $urandom % 2,
              ($urandom % 20) == 0);
        #2;
        check_model("aleatorio");
    end

    // ---------- resultado ----------
    if (errors == 0) $display("wb_stage_tb: TEST PASSED");
    else             $display("wb_stage_tb: TEST FAILED - HUBO %0d ERRORES", errors);
    $finish;
end

// Corte de seguridad
initial begin
    #50000000;
    $display("wb_stage_tb: TIMEOUT");
    $finish;
end

endmodule
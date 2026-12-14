/* ----------------------------------------------------------------------
   Debug Unit (protocolo v1, para el pipeline)

   Recibe comandos de la PC por UART, carga el programa, ejecuta el procesador
   (continuo o paso a paso) y le manda a la PC el estado.

   Protocolo
   ---------------------
   Reglas: todo mensaje empieza con un byte que dice que es; los numeros de varios
   bytes van con el byte MENOS significativo primero; todo comando recibe una respuesta.

   PC -> FPGA:
     01 LOAD  seguido de N (2 bytes) y de N palabras de 4 bytes. Carga desde la
              direccion 0 y rellena el resto de la memoria de programa con HALT.
              Valido: 1 <= N <= IMEM_DEPTH. Cancela una sesion de paso a paso.
     02 RUN   Reinicia el procesador (PC = 0) y lo deja ejecutar hasta el HALT.
              Cancela una sesion de paso a paso.
     03 STEP  Ejecuta UN ciclo de reloj. El primer STEP de una sesion arranca en PC = 0.
              La sesion termina cuando el HALT llega a WB.
     04 MEM   Manda la memoria de datos.
     Ningun comando vacia los registros ni la memoria de datos.

   FPGA -> PC:
     00  OK (respuesta a LOAD y a RUN)
     01  comando desconocido
     02  parametro invalido (N = 0 o N mayor que IMEM_DEPTH)
     10  estado final. Se manda solo, al llegar el HALT (despues del OK de RUN).
     11  estado de un paso (respuesta a STEP).
     12  memoria de datos (respuesta a MEM).

   Paquetes 10 y 11, en este orden (el 11 termina en los latches):
       1 byte    tipo
       1 byte    banderas: bit 0 = el HALT llego a WB, bit 1 = ERROR_IMEM, bit 2 = ERROR_DMEM
       4 bytes   PC (de la instruccion en WB; en el HALT, el PC del HALT)
       4 bytes   CICLOS: instrucciones retiradas (sin el HALT)
       4 bytes   CICLOS_RELOJ: ciclos de reloj con el procesador habilitado
     128 bytes   registros x0 a x31
      72 bytes   latches (NLAT palabras): IF/ID, ID/EX, EX/MEM y MEM/WB (formato en pipeline.v)
       2 bytes   (solo el 10) cantidad de palabras de memoria de datos
       4*N bytes (solo el 10) memoria de datos, palabra 0 primero
   Paquete 12: tipo, 2 bytes con la cantidad de palabras y la memoria de datos.

   Orden al llegar el HALT: se congela el procesador (enable = 0), se manda el estado
   y recien al terminar se lo resetea. Entre pasos queda congelado, fuera de reset.

   Mientras corre un RUN la Debug Unit no atiende comandos. Si el programa no
   termina nunca, se corta con el reset de la placa.

   Errores: despues de un error se descarta todo lo que llegue hasta que la linea
   queda TIMEOUT_MS en silencio. Si en medio de un LOAD dejan de llegar bytes durante
   TIMEOUT_MS, el comando se abandona (sin respuesta).
---------------------------------------------------------------------- */

module debug_unit
#(
    parameter IMEM_DEPTH     = 256                  ,   // palabras de programa
    parameter DMEM_DEPTH     = 256                  ,   // palabras de datos
    parameter CLK_FREQ       = 50_000_000           ,   // Hz
    parameter TIMEOUT_MS     = 100                  ,   // silencio maximo dentro de un comando
    parameter IMEM_ADDR_BITS = $clog2(IMEM_DEPTH)   ,   // no modificar
    parameter DMEM_ADDR_BITS = $clog2(DMEM_DEPTH)       // no modificar
)
(
    input  wire                          clock          ,
    input  wire                          i_rst_n        ,

    // UART
    input  wire [7 : 0]                  i_rx_data      ,
    input  wire                          i_rx_valid     ,
    input  wire                          i_tx_busy      ,
    output reg  [7 : 0]                  o_tx_data      ,
    output reg                           o_tx_start     ,

    // Procesador
    output wire                          o_cpu_rst_n    ,   // reset del procesador (activo en bajo)
    output wire                          o_cpu_enable   ,   // 1 = el procesador ejecuta
    input  wire                          i_cpu_halt     ,
    input  wire                          i_cpu_retire   ,   // pulso por instruccion retirada
    input  wire [31 : 0]                 i_cpu_pc       ,
    input  wire                          i_imem_err     ,
    input  wire                          i_dmem_err     ,

    // Carga de programa
    output reg                           o_imem_we      ,
    output wire [IMEM_ADDR_BITS - 1 : 0] o_imem_waddr   ,
    output wire [31 : 0]                 o_imem_wdata   ,

    // Lectura de debug
    output wire [4 : 0]                  o_dbg_reg_addr ,
    input  wire [31 : 0]                 i_dbg_reg_data ,
    output wire [DMEM_ADDR_BITS - 1 : 0] o_dbg_mem_addr ,
    input  wire [31 : 0]                 i_dbg_mem_data ,
    output wire [1 : 0]                  o_dbg_latch_sel  ,
    output wire [2 : 0]                  o_dbg_latch_word ,
    input  wire [31 : 0]                 i_dbg_latch_data
);

// ---------------- comandos y respuestas ----------------
localparam [7 : 0] CMD_LOAD        = 8'h01;
localparam [7 : 0] CMD_RUN         = 8'h02;
localparam [7 : 0] CMD_STEP        = 8'h03;
localparam [7 : 0] CMD_MEM         = 8'h04;
localparam [7 : 0] REPLY_OK        = 8'h00;
localparam [7 : 0] REPLY_ERR_CMD   = 8'h01;
localparam [7 : 0] REPLY_ERR_PARAM = 8'h02;
localparam [7 : 0] PKT_FINAL       = 8'h10;
localparam [7 : 0] PKT_STEP        = 8'h11;
localparam [7 : 0] PKT_MEM         = 8'h12;

localparam [31 : 0] HALT_WORD = 32'h0000000B;

// ---------------- estados ----------------
localparam [3 : 0] IDLE        = 4'd0;
localparam [3 : 0] LOAD_NLO    = 4'd1;
localparam [3 : 0] LOAD_NHI    = 4'd2;
localparam [3 : 0] LOAD_BYTE   = 4'd3;
localparam [3 : 0] LOAD_WRITE  = 4'd4;
localparam [3 : 0] LOAD_FILL   = 4'd5;
localparam [3 : 0] REPLY       = 4'd6;
localparam [3 : 0] DRAIN       = 4'd7;
localparam [3 : 0] RUN_START   = 4'd8;
localparam [3 : 0] RUN_EXEC    = 4'd9;
localparam [3 : 0] STEP_START  = 4'd10;
localparam [3 : 0] STEP_GO     = 4'd11;
localparam [3 : 0] STEP_RUN    = 4'd12;
localparam [3 : 0] STEP_SETTLE = 4'd13;
localparam [3 : 0] DUMP_LOAD   = 4'd14;
localparam [3 : 0] DUMP_SEND   = 4'd15;

// Que hacer despues de mandar la respuesta
localparam [1 : 0] AFTER_IDLE  = 2'd0;
localparam [1 : 0] AFTER_DRAIN = 2'd1;
localparam [1 : 0] AFTER_RUN   = 2'd2;

// Tipo de paquete que se esta mandando
localparam [1 : 0] P_FINAL = 2'd0;
localparam [1 : 0] P_STEP  = 2'd1;
localparam [1 : 0] P_MEM   = 2'd2;

// Campos de los paquetes, en el orden en que se mandan
localparam [3 : 0] F_TYPE  = 4'd0;
localparam [3 : 0] F_FLAGS = 4'd1;
localparam [3 : 0] F_PC    = 4'd2;
localparam [3 : 0] F_RET   = 4'd3;
localparam [3 : 0] F_CLK   = 4'd4;
localparam [3 : 0] F_REG   = 4'd5;
localparam [3 : 0] F_LAT   = 4'd6;
localparam [3 : 0] F_NW    = 4'd7;
localparam [3 : 0] F_MEM   = 4'd8;

localparam [15 : 0] NWORDS = DMEM_DEPTH;
localparam [15 : 0] NLAT   = 16'd18;        // palabras de latches: IF/ID 4, ID/EX 6, EX/MEM 4, MEM/WB 4

localparam TIMEOUT_CYCLES = (CLK_FREQ / 1000) * TIMEOUT_MS;
localparam NB_TMO         = $clog2(TIMEOUT_CYCLES + 1);

reg [3 : 0]          state_reg   , state_next   ;
reg [15 : 0]         count_reg   , count_next   ;   // LOAD: palabras a cargar (N)
reg [15 : 0]         widx_reg    , widx_next    ;   // LOAD: palabra que se esta escribiendo
reg [1 : 0]          bidx_reg    , bidx_next    ;   // LOAD: byte dentro de la palabra
reg [31 : 0]         word_reg    , word_next    ;   // LOAD: palabra que se esta armando
reg [7 : 0]          reply_reg   , reply_next   ;
reg [1 : 0]          after_reg   , after_next   ;   // que hacer despues de responder
reg [NB_TMO - 1 : 0] tmo_reg     , tmo_next     ;   // ciclos sin recibir bytes
reg                  cpu_rst_reg , cpu_rst_next ;   // 1 = procesador fuera de reset (sesion activa)
reg                  enable_reg  , enable_next  ;
reg [31 : 0]         ret_reg     , ret_next     ;   // CICLOS: instrucciones retiradas
reg [31 : 0]         clk_reg     , clk_next     ;   // CICLOS_RELOJ
reg                  eimem_reg   , eimem_next   ;   // ERROR_IMEM capturado
reg                  edmem_reg   , edmem_next   ;   // ERROR_DMEM capturado
reg                  halt_reg    , halt_next    ;   // el HALT llego a WB
reg [31 : 0]         pc_reg      , pc_next      ;
reg [1 : 0]          pkt_reg     , pkt_next     ;   // paquete que se esta mandando
reg [3 : 0]          field_reg   , field_next   ;   // DUMP: campo que se esta mandando
reg [15 : 0]         didx_reg    , didx_next    ;   // DUMP: indice dentro del campo (registro, latch o palabra)
reg [31 : 0]         out_reg     , out_next     ;   // DUMP: valor que se esta mandando
reg [2 : 0]          nb_reg      , nb_next      ;   // DUMP: bytes que faltan de ese valor

// N completo, cuando llega su byte alto
wire [15 : 0] n_new = {i_rx_data, count_reg[7 : 0]};

// Estados en los que la Debug Unit espera bytes de la PC (ahi corre el contador de silencio)
wire waiting = (state_reg == LOAD_NLO)  || (state_reg == LOAD_NHI) ||
               (state_reg == LOAD_BYTE) || (state_reg == LOAD_WRITE) ||
               (state_reg == DRAIN);

wire timeout_hit = waiting && (tmo_reg == TIMEOUT_CYCLES - 1) && !i_rx_valid;

// Ultimo valor del paquete que se esta mandando
wire last_value = ((field_reg == F_MEM) && (didx_reg == DMEM_DEPTH - 1)) ||
                  ((pkt_reg == P_STEP) && (field_reg == F_LAT) && (didx_reg == NLAT - 1));

// Indice de palabra de latch (0 a NLAT-1) -> {latch, palabra}
function [4 : 0] lat_map;
    input [15 : 0] i;
    reg   [15 : 0] t;
    begin
        if (i < 16'd4)       begin t = i;            lat_map = {2'd0, t[2 : 0]}; end   // IF/ID
        else if (i < 16'd10) begin t = i - 16'd4;    lat_map = {2'd1, t[2 : 0]}; end   // ID/EX
        else if (i < 16'd14) begin t = i - 16'd10;   lat_map = {2'd2, t[2 : 0]}; end   // EX/MEM
        else                 begin t = i - 16'd14;   lat_map = {2'd3, t[2 : 0]}; end   // MEM/WB
    end
endfunction

wire [4 : 0] lat_idx = lat_map(didx_reg);

always @(posedge clock) begin
    if (!i_rst_n) begin
        state_reg   <= IDLE;
        count_reg   <= 16'd0;
        widx_reg    <= 16'd0;
        bidx_reg    <= 2'd0;
        word_reg    <= 32'd0;
        reply_reg   <= REPLY_OK;
        after_reg   <= AFTER_IDLE;
        tmo_reg     <= {NB_TMO{1'b0}};
        cpu_rst_reg <= 1'b0;
        enable_reg  <= 1'b0;
        ret_reg     <= 32'd0;
        clk_reg     <= 32'd0;
        eimem_reg   <= 1'b0;
        edmem_reg   <= 1'b0;
        halt_reg    <= 1'b0;
        pc_reg      <= 32'd0;
        pkt_reg     <= P_FINAL;
        field_reg   <= F_TYPE;
        didx_reg    <= 16'd0;
        out_reg     <= 32'd0;
        nb_reg      <= 3'd0;
    end else begin
        state_reg   <= state_next;
        count_reg   <= count_next;
        widx_reg    <= widx_next;
        bidx_reg    <= bidx_next;
        word_reg    <= word_next;
        reply_reg   <= reply_next;
        after_reg   <= after_next;
        tmo_reg     <= tmo_next;
        cpu_rst_reg <= cpu_rst_next;
        enable_reg  <= enable_next;
        ret_reg     <= ret_next;
        clk_reg     <= clk_next;
        eimem_reg   <= eimem_next;
        edmem_reg   <= edmem_next;
        halt_reg    <= halt_next;
        pc_reg      <= pc_next;
        pkt_reg     <= pkt_next;
        field_reg   <= field_next;
        didx_reg    <= didx_next;
        out_reg     <= out_next;
        nb_reg      <= nb_next;
    end
end

always @(*) begin
    state_next   = state_reg;
    count_next   = count_reg;
    widx_next    = widx_reg;
    bidx_next    = bidx_reg;
    word_next    = word_reg;
    reply_next   = reply_reg;
    after_next   = after_reg;
    tmo_next     = tmo_reg;
    cpu_rst_next = cpu_rst_reg;
    enable_next  = enable_reg;
    ret_next     = ret_reg;
    clk_next     = clk_reg;
    eimem_next   = eimem_reg;
    edmem_next   = edmem_reg;
    halt_next    = halt_reg;
    pc_next      = pc_reg;
    pkt_next     = pkt_reg;
    field_next   = field_reg;
    didx_next    = didx_reg;
    out_next     = out_reg;
    nb_next      = nb_reg;
    o_tx_data    = (state_reg == DUMP_SEND) ? out_reg[7 : 0] : reply_reg;
    o_tx_start   = 1'b0;
    o_imem_we    = 1'b0;

    // Contador de silencio: vuelve a cero con cada byte recibido y
    // solo corre mientras se esperan bytes de la PC.
    if (i_rx_valid || !waiting)
        tmo_next = {NB_TMO{1'b0}};
    else if (tmo_reg != TIMEOUT_CYCLES - 1)
        tmo_next = tmo_reg + 1'b1;

    case (state_reg)
        // ------------------------------------------------ comandos
        IDLE: begin
            if (i_rx_valid) begin
                case (i_rx_data)
                    CMD_LOAD: begin
                        cpu_rst_next = 1'b0;            // cancela una sesion de paso a paso
                        enable_next  = 1'b0;
                        state_next   = LOAD_NLO;
                    end
                    CMD_RUN: begin
                        cpu_rst_next = 1'b0;            // reinicia el procesador
                        enable_next  = 1'b0;
                        reply_next   = REPLY_OK;
                        after_next   = AFTER_RUN;
                        state_next   = REPLY;
                    end
                    CMD_STEP: begin
                        state_next = cpu_rst_reg ? STEP_GO : STEP_START;
                    end
                    CMD_MEM: begin
                        pkt_next   = P_MEM;
                        field_next = F_TYPE;
                        didx_next  = 16'd0;
                        state_next = DUMP_LOAD;
                    end
                    default: begin
                        reply_next = REPLY_ERR_CMD;
                        after_next = AFTER_DRAIN;
                        state_next = REPLY;
                    end
                endcase
            end
        end

        // ------------------------------------------------ LOAD
        LOAD_NLO: begin
            if (i_rx_valid) begin
                count_next[7 : 0] = i_rx_data;
                state_next        = LOAD_NHI;
            end
        end

        LOAD_NHI: begin
            if (i_rx_valid) begin
                count_next[15 : 8] = i_rx_data;
                if (n_new == 16'd0 || n_new > IMEM_DEPTH) begin
                    reply_next = REPLY_ERR_PARAM;
                    after_next = AFTER_DRAIN;
                    state_next = REPLY;
                end else begin
                    widx_next  = 16'd0;
                    bidx_next  = 2'd0;
                    state_next = LOAD_BYTE;
                end
            end
        end

        LOAD_BYTE: begin
            if (i_rx_valid) begin
                // El primer byte es el menos significativo: entra por la izquierda
                // y, tras 4 bytes, queda en los bits [7:0].
                word_next = {i_rx_data, word_reg[31 : 8]};
                if (bidx_reg == 2'd3) begin
                    bidx_next  = 2'd0;
                    state_next = LOAD_WRITE;
                end else begin
                    bidx_next = bidx_reg + 1'b1;
                end
            end
        end

        LOAD_WRITE: begin
            o_imem_we = 1'b1;
            widx_next = widx_reg + 1'b1;
            if (widx_reg == count_reg - 1'b1) begin
                if (count_reg == IMEM_DEPTH) begin
                    reply_next = REPLY_OK;
                    after_next = AFTER_IDLE;
                    state_next = REPLY;
                end else begin
                    state_next = LOAD_FILL;             // rellena el resto con HALT
                end
            end else begin
                state_next = LOAD_BYTE;
            end
        end

        LOAD_FILL: begin
            o_imem_we = 1'b1;                           // escribe HALT en widx_reg
            if (widx_reg == IMEM_DEPTH - 1) begin
                reply_next = REPLY_OK;
                after_next = AFTER_IDLE;
                state_next = REPLY;
            end else begin
                widx_next = widx_reg + 1'b1;
            end
        end

        // ------------------------------------------------ respuesta
        REPLY: begin
            if (!i_tx_busy) begin
                o_tx_start = 1'b1;
                case (after_reg)
                    AFTER_DRAIN: state_next = DRAIN;
                    AFTER_RUN:   state_next = RUN_START;
                    default:     state_next = IDLE;
                endcase
            end
        end

        DRAIN: begin
            // No hace nada: descarta los bytes. El silencio lo detecta timeout_hit.
        end

        // ------------------------------------------------ RUN
        RUN_START: begin
            cpu_rst_next = 1'b1;            // suelta el reset: el PC queda en 0
            enable_next  = 1'b0;
            ret_next     = 32'd0;
            clk_next     = 32'd0;
            eimem_next   = 1'b0;
            edmem_next   = 1'b0;
            halt_next    = 1'b0;
            state_next   = RUN_EXEC;
        end

        RUN_EXEC: begin
            enable_next = 1'b1;
            if (i_imem_err)                   eimem_next = 1'b1;
            if (enable_reg && i_dmem_err)     edmem_next = 1'b1;
            if (i_cpu_retire)                 ret_next   = ret_reg + 1'b1;
            if (enable_reg && !i_cpu_halt)    clk_next   = clk_reg + 1'b1;
            if (i_cpu_halt) begin
                // El programa termino: se congela el procesador (sigue fuera de reset
                // para poder leer los latches) y se empieza a mandar el estado.
                pc_next     = i_cpu_pc;
                halt_next   = 1'b1;
                enable_next = 1'b0;
                pkt_next    = P_FINAL;
                field_next  = F_TYPE;
                didx_next   = 16'd0;
                state_next  = DUMP_LOAD;
            end
        end

        // ------------------------------------------------ STEP
        STEP_START: begin
            cpu_rst_next = 1'b1;            // nueva sesion: suelta el reset, PC = 0
            enable_next  = 1'b0;
            ret_next     = 32'd0;
            clk_next     = 32'd0;
            eimem_next   = 1'b0;
            edmem_next   = 1'b0;
            halt_next    = 1'b0;
            state_next   = STEP_GO;
        end

        STEP_GO: begin
            enable_next = 1'b1;             // enable_reg = 1 durante un solo ciclo
            state_next  = STEP_RUN;
        end

        STEP_RUN: begin
            // En este ciclo enable_reg = 1: el procesador avanza en el proximo flanco
            if (i_imem_err)     eimem_next = 1'b1;
            if (i_dmem_err)     edmem_next = 1'b1;
            if (i_cpu_retire)   ret_next   = ret_reg + 1'b1;
            if (!i_cpu_halt)    clk_next   = clk_reg + 1'b1;
            enable_next = 1'b0;
            state_next  = STEP_SETTLE;
        end

        STEP_SETTLE: begin
            // El procesador ya avanzo y esta congelado: se toma la foto
            if (i_imem_err) eimem_next = 1'b1;
            pc_next    = i_cpu_pc;
            halt_next  = i_cpu_halt;
            pkt_next   = P_STEP;
            field_next = F_TYPE;
            didx_next  = 16'd0;
            state_next = DUMP_LOAD;
        end

        // ------------------------------------------------ paquetes hacia la PC
        DUMP_LOAD: begin
            case (field_reg)
                F_TYPE:  begin
                    out_next = {24'd0, (pkt_reg == P_FINAL) ? PKT_FINAL :
                                       (pkt_reg == P_STEP)  ? PKT_STEP  : PKT_MEM};
                    nb_next  = 3'd1;
                end
                F_FLAGS: begin out_next = {29'd0, edmem_reg, eimem_reg, halt_reg};   nb_next = 3'd1; end
                F_PC:    begin out_next = pc_reg;                                    nb_next = 3'd4; end
                F_RET:   begin out_next = ret_reg;                                   nb_next = 3'd4; end
                F_CLK:   begin out_next = clk_reg;                                   nb_next = 3'd4; end
                F_REG:   begin out_next = i_dbg_reg_data;                            nb_next = 3'd4; end
                F_LAT:   begin out_next = i_dbg_latch_data;                          nb_next = 3'd4; end
                F_NW:    begin out_next = {16'd0, NWORDS};                           nb_next = 3'd2; end
                default: begin out_next = i_dbg_mem_data;                            nb_next = 3'd4; end
            endcase
            state_next = DUMP_SEND;
        end

        DUMP_SEND: begin
            if (!i_tx_busy) begin
                o_tx_start = 1'b1;                          // manda out_reg[7:0]
                out_next   = {8'd0, out_reg[31 : 8]};
                if (nb_reg != 3'd1) begin
                    nb_next = nb_reg - 1'b1;
                end else begin
                    if (last_value) begin
                        state_next = IDLE;
                        // Termino el paquete: el estado final y el ultimo paso de una sesion
                        // (el HALT ya llego) dejan al procesador en reset
                        if (pkt_reg == P_FINAL || (pkt_reg == P_STEP && halt_reg))
                            cpu_rst_next = 1'b0;
                    end else begin
                        state_next = DUMP_LOAD;
                    end
                    // Siguiente campo o indice
                    case (field_reg)
                        F_TYPE:  field_next = (pkt_reg == P_MEM) ? F_NW : F_FLAGS;
                        F_FLAGS: field_next = F_PC;
                        F_PC:    field_next = F_RET;
                        F_RET:   field_next = F_CLK;
                        F_CLK:   begin field_next = F_REG; didx_next = 16'd0; end
                        F_REG: begin
                            if (didx_reg == 16'd31) begin field_next = F_LAT; didx_next = 16'd0; end
                            else didx_next = didx_reg + 1'b1;
                        end
                        F_LAT: begin
                            if (didx_reg == NLAT - 1) begin field_next = F_NW; didx_next = 16'd0; end
                            else didx_next = didx_reg + 1'b1;
                        end
                        F_NW:    begin field_next = F_MEM; didx_next = 16'd0; end
                        default: didx_next = didx_reg + 1'b1;
                    endcase
                end
            end
        end

        default: state_next = IDLE;
    endcase

    // Silencio demasiado largo en medio de un comando (o despues de un error)
    if (timeout_hit) begin
        state_next = IDLE;
        after_next = AFTER_IDLE;
    end
end

assign o_imem_waddr     = widx_reg[IMEM_ADDR_BITS - 1 : 0];
assign o_imem_wdata     = (state_reg == LOAD_FILL) ? HALT_WORD : word_reg;
assign o_cpu_rst_n      = cpu_rst_reg;
assign o_cpu_enable     = enable_reg;
assign o_dbg_reg_addr   = didx_reg[4 : 0];
assign o_dbg_mem_addr   = didx_reg[DMEM_ADDR_BITS - 1 : 0];
assign o_dbg_latch_sel  = lat_idx[4 : 3];
assign o_dbg_latch_word = lat_idx[2 : 0];

endmodule
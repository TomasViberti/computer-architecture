## ---------------------------------------------------------------------
## Constraints para sintetizar el pipeline SOLO (sin top ni UART)
##
## Uso: en Vivado, Settings > Synthesis > More Options, escribir:
##          -mode out_of_context
##      Top module: pipeline
##      Part: xc7a35tcpg236-1 (Basys 3)
##
## ---------------------------------------------------------------------

create_clock -period 10.000 -name clk [get_ports clock]

set_input_delay  -clock clk 2.000 [get_ports -filter {DIRECTION == IN && NAME != "clock"}]
set_output_delay -clock clk 0.000 [get_ports -filter {DIRECTION == OUT}]

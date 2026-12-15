# Traza del pipeline: RTL contra el simulador de Python

El simulador del software (`software/riscv_debugger/pipeline_sim.py`) replica el pipeline ciclo a ciclo.
Esta carpeta comprueba que los latches que muestra son los mismos que da el RTL.

1. En Vivado, simular `pipeline_trace_tb.sv` (módulo `pipeline_trace_tb`) con los archivos de
   `desing/rtl/core` y `desing/rtl/pipeline`. Antes de simular, ajustar `RUTA_PROGRAMA` (el
   `machine_code.txt` a probar) y `RUTA_TRAZA` (donde escribe `rtl_trace.txt`). Se puede correr con el
   mismo `machine_code.txt` que los otros testbenches.
2. Correr:

```bash
python check_trace.py                                   # usa scripts/machine_code.txt y scripts/rtl_trace.txt
python check_trace.py otro_machine_code.txt otra_traza.txt
```

Compara, después de cada flanco de reloj, las 18 palabras de latch, el PC de salida y la señal de HALT.
Termina con `IGUALES` o con las primeras diferencias.

El testbench da un flanco por vez (`enable = 1` durante un solo flanco, como el STEP de la Debug Unit) y
lee las palabras con el mismo puerto de lectura de latches que usa la Debug Unit.

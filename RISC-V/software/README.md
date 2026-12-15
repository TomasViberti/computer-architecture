# Software de PC: CLI, TUI y GUI para la Debug Unit

Tres interfaces para programar el procesador por UART, ejecutarlo y ver su estado (registros,
memoria de datos y latches). Las tres usan el mismo núcleo, así que hacen lo mismo y responden igual.

| Interfaz | Para qué sirve | Arranque |
|---|---|---|
| **CLI** (`cli.py`) | Comandos sueltos para scripts y comparaciones; incluye un shell interactivo | `python cli.py --sim run ../scripts/program.txt` |
| **TUI** (`tui.py`) | Todo el estado en una pantalla de terminal, manejada con el teclado | `python tui.py --sim ../scripts/program.txt` |
| **GUI** (`gui.py`) | Editor de assembler y depurador visual: breakpoints, historial, auto-step | `python gui.py --sim ../scripts/program.txt` |

`--sim` usa una **Debug Unit simulada** en Python en lugar de la placa (con el mismo pipeline de 5
etapas, ciclo a ciclo). Sirve para probar todo sin la FPGA. Para usar la placa, reemplazá `--sim` por `-p <puerto>`.

---

## 1. Instalación

Requiere Python 3.9 o más nuevo. Desde `RISC-V/software`:

```bash
python -m venv .venv
# Linux / macOS:
source .venv/bin/activate
# Windows (PowerShell):
.venv\Scripts\Activate.ps1

pip install -r requirements.txt
```

| Dependencia | La usa |
|---|---|
| `pyserial` | la conexión con la placa (la CLI, la TUI y la GUI) |
| `rich` | la CLI |
| `textual` | la TUI |
| `tkinter` | la GUI. Viene con Python; en Ubuntu/Debian: `sudo apt install python3-tk` |

En **Linux**, para abrir el puerto sin `sudo` el usuario tiene que estar en el grupo `dialout`
(`sudo usermod -aG dialout $USER`, y volver a iniciar sesión). La Basys 3 aparece como dos puertos
FTDI. La UART suele ser el **segundo**: `/dev/ttyUSB1` en Linux, el COM de número más alto en Windows.

## 2. Uso rápido

```bash
cd RISC-V/software

# Sin placa
python cli.py --sim run ../scripts/program.txt --compare
python cli.py --sim step ../scripts/program.txt          # paso a paso: un ciclo de reloj por línea
python tui.py --sim ../scripts/program.txt
python gui.py --sim ../scripts/program.txt

# Con placa (bitstream de top_riscv cargado)
python cli.py ports                                       # lista los puertos
python cli.py -p /dev/ttyUSB1 run ../scripts/program.txt --compare -o ../scripts/rtl_state_debug.txt
python tui.py -p COM8 ../scripts/program.txt
python gui.py                                             # puerto y conexión se eligen en la ventana
```

El programa puede ser **assembler** (`program.txt`, `.s`) o un **`machine_code.txt`**. El software
detecta cuál es por el contenido. El assembler se ensambla con las mismas funciones de
`scripts/assembler.py`, así que acepta la misma sintaxis y da los mismos errores.

Si no se pasa `-p` y hay un solo puerto, se usa ese.

## 3. CLI

```
python cli.py [conexión] <comando> [opciones]
```

Las opciones de conexión pueden ir antes o después del comando:

| Opción | Significado |
|---|---|
| `-p, --port` | puerto serie (`COM8`, `/dev/ttyUSB1`) |
| `-b, --baud` | baudrate (115200) |
| `--sim` | usar la Debug Unit simulada |
| `-t, --timeout` | segundos de espera del estado después de RUN (10) |

| Comando | Qué hace |
|---|---|
| `ports` | lista los puertos serie |
| `info` | comandos de la Debug Unit y profundidad de las memorias |
| `asm prog.s [-o machine_code.txt]` | ensambla, sin conectarse |
| `disasm prog` | muestra el programa desensamblado, sin conectarse |
| `run prog [-o estado.txt] [--compare] [--json] [--mem-all]` | **modo continuo**: LOAD, RUN y estado final |
| `step prog [-n N] [...]` | **modo paso a paso**: LOAD y STEP (un ciclo de reloj cada uno) hasta el HALT (o N ciclos) |
| `shell [prog]` | shell interactivo (ver abajo) |

- `--compare` corre el modelo (`scripts/monocycle_model.py`) con el mismo programa y dice `IGUALES` o
  lista las diferencias: PC, instrucciones, errores, registros, memoria y ciclos de reloj
  (`N + 4 + L + 2R`). El código de salida es 0 si coinciden y 1 si no, así que sirve para
  automatizar pruebas. Solo compara estados finales (con el HALT en WB).
- `-o` guarda el estado con el mismo formato que `rtl_state.txt` y, al lado, `rtl_clocks.txt` con
  `CICLOS_RELOJ=n`, así el flujo de comparación de `scripts/README.md` (`monocycle_model.py`) sigue
  funcionando.
- `--json` imprime el estado en JSON por stdout. Los mensajes de progreso van a stderr.

### Shell interactivo

`python cli.py --sim shell ../scripts/program.txt`. Enter sin nada repite el último comando, cómodo
para avanzar con `step`.

| Comando | |
|---|---|
| `load [archivo]` | ensambla y carga. Sin archivo, recarga el último (útil después de editarlo) |
| `run` / `step [n]` | modo continuo / n ciclos de reloj, con una línea por ciclo: la instrucción en cada etapa (IF, ID, EX, MEM, WB) y lo que cambió |
| `state [all]`, `regs`, `mem [all]`, `latches`, `prog` | inspección (lo que cambió se resalta) |
| `dmem [all]` | pide la memoria de datos a la placa (comando MEM) y la muestra |
| `history`, `show <n>` | lista los estados recibidos / vuelve a uno anterior |
| `compare`, `save [archivo]`, `info` | comparar con el modelo / guardar el estado / comandos de la Debug Unit |
| `reset`, `reprogram` | solo simulador: switch de reset (SW15) / reprogramar la FPGA |
| `help [comando]`, `quit` | |

## 4. TUI

`python tui.py [--sim | -p PUERTO] [programa]`

Cuatro paneles: memoria de programa (con el PC marcado), registros, memoria de datos usada y
latches. Abajo hay una línea de estado y un log. Lo que cambió en el último paso se pinta de amarillo.

| Tecla | Acción | Tecla | Acción |
|---|---|---|---|
| `l` | cargar (vuelve a leer el archivo del disco) | `←` `→` | navegar el historial |
| `r` | run (modo continuo) | `fin` | volver al último estado |
| `s` | step | `m` | memoria: todas las palabras / solo las usadas |
| `a` | auto-step (`--auto-ms` define el período) | `c` | comparar con el modelo |
| `o` | abrir otro archivo | `w` | guardar en `rtl_state_debug.txt` |
| `x` / `p` | (sim) switch de reset / reprogramar | `q` | salir |

Un flujo cómodo es editar el `.s` en tu editor y apretar `l` y `r` (o `s`) en la TUI.

## 5. GUI

`python gui.py [--sim | -p PUERTO] [programa]`

- **Arriba:** la conexión (puerto o simulador, se actualiza con ⟳), comparar, guardar el estado
  y el menú del simulador. Abajo de eso, la ejecución: **Cargar** (F6), **Run** (F5), **Step**
  (F10), **Step N**, **Continuar** (pasos hasta el HALT o un breakpoint), **Auto** (F8, un paso
  cada X ms) y **Parar** (Esc).
- **Editor:** resaltado de sintaxis y números de línea (Ctrl+O abre, Ctrl+S guarda). *Cargar*
  ensambla lo que hay en el editor. Si hay un error se marca la línea en rojo. Durante el paso a
  paso se marca en celeste la línea fuente de la instrucción del PC. También puede exportar el
  `machine_code.txt`.
- **Memoria de programa:** desensamblada, con el PC marcado. **Doble click pone o saca un
  breakpoint**, que usan *Continuar* y *Auto*.
- **Registros / Memoria de datos / Latches:** lo que cambió respecto del estado anterior se pinta
  de amarillo.
- **Historial:** la barra deslizante permite volver a cualquier estado recibido y compararlo con
  el anterior.

Sin un programa cargado, Run, Step, Step N, Continuar y Auto quedan deshabilitados. *Step N* y
*Continuar* no piden la memoria de datos en cada paso (son 1 KB por la UART cada vez): la leen una sola
vez, al final. Un solo *Step* (o *Auto*) la pide en cada paso, así que cada paso tarda unos 0,12 s.

## 6. El simulador

`--sim` reemplaza la placa por `riscv_debugger/sim.py`. Habla **el mismo protocolo, byte a byte**,
que `debug_unit.v` y el procesador es `riscv_debugger/pipeline_sim.py`, que replica el pipeline del RTL
(etapas, forwarding, stall por load-use, saltos resueltos en EX, instrucciones ilegales como nop) ciclo
a ciclo. Por eso STEP devuelve los mismos latches que la placa. Imita también el comportamiento de la
placa entre programas:

- LOAD escribe las N palabras del programa y rellena el resto de la memoria de programa con HALT.
- Ni LOAD ni RUN vacían los registros ni la memoria de datos.
- RUN y STEP cuentan CICLOS, CICLOS_RELOJ, errores y PC igual que la Debug Unit. RUN termina con el
  pipeline vacío; el último STEP muestra el HALT en MEM/WB.
- Un programa que no termina deja a la Debug Unit sin responder, hasta "bajar y subir el switch de
  reset" (`reset` / `x`). "Reprogramar la FPGA" (`reprogram` / `p`) vacía todo.

Para comprobar que los latches del simulador son los de la placa hay un testbench y un script en
`RISC-V/trace/` (ver `trace/README.md`).

## 7. Cómo está armado

```
 cli.py      tui.py      gui.py          <- interfaces: solo muestran y llaman a la sesión
    \          |          /
     DebugSession  (session.py)          <- load / run / step / probe / historial / comparar
           |
     protocol.py                         <- comandos, paquetes, CpuState, layout de latches
           |
     Transport  (transport.py)
       ├── SerialTransport  -> placa por UART (pyserial)
       └── SimTransport     -> SimulatedDebugUnit (sim.py) -> Pipeline (pipeline_sim.py)

 program.py : ensamblado (reusa scripts/assembler.py), machine_code.txt y desensamblador
 pipeline_sim.py: el pipeline de 5 etapas ciclo a ciclo (lo usa solo el simulador)
 legacy.py  : importa scripts/assembler.py y scripts/monocycle_model.py sin copiarlos
```

- Cada comando devuelve un `CpuState` (PC, instrucciones, ciclos de reloj, banderas, 32 registros,
  memoria de datos y latches) que se agrega al **historial** de la sesión. Las interfaces dibujan el estado elegido y
  marcan las diferencias con el anterior.
- La GUI y la TUI hacen la comunicación en un hilo aparte, así la ventana no se congela mientras
  la placa ejecuta.
- Fuera de `RISC-V/software/` solo está `RISC-V/trace/` (comprobación de los latches del simulador contra el
  RTL). El RTL y los scripts quedaron iguales.

## 8. El protocolo

Es el de `desing/rtl/debug/debug_unit.v` (el encabezado de ese archivo es la referencia). Los números
de varios bytes van con el byte menos significativo primero.

| PC → FPGA | Respuesta | Significado |
|---|---|---|
| `01` LOAD + N (2 bytes) + N palabras | `00` OK, `01` o `02` | carga el programa y rellena el resto con HALT |
| `02` RUN | `00` OK y, al llegar el HALT, el **paquete 10** | ejecuta hasta el HALT |
| `03` STEP | el **paquete 11** (sin `00` delante) | un ciclo de reloj; el primero de una sesión arranca en PC = 0 |
| `04` MEM | el **paquete 12** | la memoria de datos |

`01` = comando desconocido, `02` = parámetro inválido (N = 0 o mayor que la memoria de programa). Después
de un error la Debug Unit descarta lo que llegue hasta que la línea quede 100 ms en silencio.

| Campo | Bytes | Paquetes |
|---|---|---|
| tipo | 1 | 10, 11 y 12 |
| banderas | 1 | 10 y 11: bit 0 = el HALT llegó a WB, bit 1 = ERROR_IMEM, bit 2 = ERROR_DMEM |
| PC | 4 | 10 y 11: PC de la instrucción en WB (en el HALT, el PC del HALT) |
| CICLOS | 4 | 10 y 11: instrucciones retiradas, sin contar el HALT |
| CICLOS_RELOJ | 4 | 10 y 11: ciclos de reloj con el procesador habilitado (`N + 4 + L + 2R`) |
| registros | 128 | 10 y 11: x0 a x31 |
| latches | 72 | 10 y 11: 18 palabras, IF/ID (4), ID/EX (6), EX/MEM (4) y MEM/WB (4) |
| NW | 2 | 10 y 12: cantidad de palabras de memoria de datos |
| memoria de datos | 4·NW | 10 y 12 |

El paquete 10 mide 1240 bytes, el 11 mide 214 y el 12 mide 1027 (con 256 palabras de memoria de datos).

**Paso a paso.** Cada STEP es un ciclo de reloj. El paquete 11 no trae la memoria de datos, así que
`DebugSession.step()` la pide enseguida con MEM (o no, con `read_mem=False`, y el estado queda marcado
`mem_stale` hasta llamar a `refresh_mem()`). La sesión termina cuando el HALT llega a WB: el último
paquete 11 trae la bandera HALT y el procesador vuelve a reset; el siguiente STEP empieza de nuevo
desde PC = 0. RUN y LOAD cancelan una sesión de paso a paso.

**Fin de RUN.** El paquete 10 se manda con el pipeline ya vacío (un ciclo después de que el HALT llegó a WB).

**No hay comando de información.** Las profundidades de las memorias (256 y 256) son parámetros del top y
están fijas en `INFO_PIPELINE` (`riscv_debugger/protocol.py`). Si se cambian en el RTL, se cambian ahí.

**Latches.** El significado de cada palabra está en `LATCH_LAYOUT` (`riscv_debugger/protocol.py`), copiado de
la lectura de latches de `pipeline.v`: id → nombre (IF/ID, ID/EX, EX/MEM, MEM/WB) y campos (palabra, bits,
formato). Si el RTL cambia, se ajusta **solo esa tabla** (y `pipeline_sim.py` para el simulador).

### Checklist para agregar algo nuevo

1. Comando nuevo: la constante y el armado o la lectura del paquete en `protocol.py`, un método
   en `DebugSession` y, si hay que probarlo sin placa, el caso en `sim.py`.
2. Las interfaces solo llaman al método nuevo: un subcomando o `do_x` en `cli.py`, una `Binding`
   en `tui.py` y un botón en `gui.py`.
3. Un test en `tests/test_software.py`.

## 9. Tests

```bash
cd RISC-V/software
python -m unittest discover -s tests -v
```

No necesitan la placa. Entre otras cosas, verifican lo siguiente:

- Los paquetes tienen el largo y los campos del protocolo (214, 1027 y 1240 bytes) y los errores
  `01` y `02` salen como en la placa.
- RUN da el mismo estado final y los mismos ciclos de reloj que el modelo (`N + 4 + L + 2R`).
- El paso a paso llega al mismo estado que RUN en la misma cantidad de ciclos.
- El pipeline queda vacío al final de RUN y el último STEP muestra el HALT en MEM/WB.
- Los latches después de cada paso tienen lo esperado.
- LOAD rellena con HALT, y los registros y la memoria persisten entre programas.
- Los programas que no terminan se manejan bien (timeout y switch de reset).
- 30 programas aleatorios (`scripts/gen_program_rand.py`) dan el mismo estado que el modelo.
- El camino por el puerto serie (`tests/test_serial.py`, solo Linux/macOS: usa un pseudo-terminal).

## 10. Problemas comunes

| Síntoma | Causa / solución |
|---|---|
| `No se pudo abrir /dev/ttyUSB1: Permission denied` | falta el grupo `dialout` (ver Instalación) |
| `la FPGA no respondió al LOAD` | puerto equivocado (probá el otro de la Basys 3), placa sin bitstream o switch de reset (SW15) en 0 |
| `no llegó el estado en 10 s` | el programa no termina (bucle infinito): bajá y subí **SW15**. Si es largo, usá `-t` |
| `compare` da `DIFERENTES` con la placa | los registros y la memoria **no se vacían** entre programas: reprogramá la FPGA antes de cargar |
| La TUI dice `No module named textual` | `pip install -r requirements.txt` |
| La GUI no abre en Linux | `sudo apt install python3-tk` |

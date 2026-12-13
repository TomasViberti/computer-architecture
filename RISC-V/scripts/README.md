# Flujo de prueba (monociclo y pipeline)

Permite comprobar que el RTL ejecuta un programa igual que el modelo en Python.
El mismo código máquina se ejecuta dos veces: en el RTL (simulado en Vivado) y en el modelo. Cada uno escribe el
estado en un archivo de texto, y la comparación dice si coinciden. Para el pipeline se compara además la
cantidad de ciclos de reloj que tardó.

```
program.txt ──► assembler.py ──► machine_code.txt ─┬─► testbench (Vivado) ──► rtl_state.txt ─────┐
  (assembler)                     (código máquina) │                        └► rtl_clocks.txt ───┤
gen_program_rand.py ───────────────────────────────┤  (solo pipeline)                            ├─► TEST PASSED / FAILED
  (programa aleatorio)                             └─► monocycle_model.py ──► py_model_state.txt ┘
```

## Archivos

### Comunes

| Archivo | Qué hace |
|---|---|
| `program.txt` | Programa de entrada, en assembler. |
| `assembler.py` | Convierte `program.txt` en código máquina y escribe `machine_code.txt` (líneas `prog[n] = 32'h...;`). |
| `monocycle_model.py` | Modelo del CPU (sirve para el monociclo): ejecuta el programa, escribe `py_model_state.txt`, lo compara con `rtl_state.txt`.|
| `riscv_model.py` | Modelo del CPU (sirve para el pipeline): ejecuta el programa, escribe `py_model_state.txt`, lo compara con `rtl_state.txt` (y con `rtl_clocks.txt` si existe) e imprime `TEST PASSED` o `TEST FAILED`. |
| `machine_code.txt` | Código máquina del programa (lo genera el ensamblador o el generador aleatorio). |
| `rtl_state.txt` | Generado por el testbench: estado final del RTL. |
| `rtl_clocks.txt` | Generado por el testbench del pipeline: ciclos de reloj que tardó (`CICLOS_RELOJ=n`). |
| `py_model_state.txt` | Generado por el modelo: estado final esperado. |

### Monociclo

| Archivo | Qué hace |
|---|---|
| `top_monocycle_tb.sv` | Testbench con el programa **pegado** dentro del archivo. |
| `top_monocycle_tb_from_file.sv` | Testbench que **lee** el programa directamente de `machine_code.txt`. |

### Pipeline

| Archivo | Qué hace |
|---|---|
| `pipeline_tb.sv` | Testbench `pipeline_from_file_tb`: lee `machine_code.txt`, ejecuta hasta el HALT y escribe `rtl_state.txt` y `rtl_clocks.txt`. |
| `programas/` | Programas de regresión fijos (assembler y código máquina). Ver [Programas fijos](#programas-fijos-del-pipeline). |
| `gen_program_rand.py` | Generador de programas aleatorios (con semilla). Ver [Programas aleatorios](#programas-aleatorios). |
| `run_random.py` + `run_random.tcl` | Corren muchos programas aleatorios con un solo comando y un solo Vivado. Ver [Lote](#lote-de-programas-aleatorios-run_randompy). |

Los testbenches son equivalentes en lo que importa: cargan el programa por el puerto de escritura de la memoria de
instrucciones, ejecutan hasta el HALT y escriben `rtl_state.txt` con el mismo formato. Solo cambia cómo reciben el
programa.

## Uso

### 1. Escribir y ensamblar el programa

1. Escribí el programa en `program.txt`.
2. Corré:

   ```
   python assembler.py
   ```

   Escribe `machine_code.txt`.

Para un programa aleatorio, en lugar de esto ver [Programas aleatorios](#programas-aleatorios).

### 2. Simular en Vivado

#### Monociclo, opción A: pegar el programa (`top_monocycle_tb.sv`)

1. Pegá el contenido de `machine_code.txt` entre los marcadores del testbench, reemplazando lo que haya entre ellos:

   ```
   // >>>>>>>>>> PEGAR AQUI EL PROGRAMA >>>>>>>>>>
   // <<<<<<<<<< FIN DEL PROGRAMA <<<<<<<<<<
   ```

2. En `RUTA_ESTADO` poné una ruta absoluta con barras normales (`/`), por ejemplo:

   ```systemverilog
   localparam RUTA_ESTADO = "C:/Users/usuario/proyecto/rtl_state.txt";
   ```

3. Simulá con **Relaunch Simulation**: cambió el testbench y hay que recompilar.

#### Monociclo, opción B: leer el programa del archivo (`top_monocycle_tb_from_file.sv`)

1. Una sola vez, poné las dos rutas absolutas con barras normales (`/`):

   ```systemverilog
   localparam RUTA_PROGRAMA = "C:/Users/usuario/proyecto/machine_code.txt";
   localparam RUTA_ESTADO   = "C:/Users/usuario/proyecto/rtl_state.txt";
   ```

2. Para cada programa nuevo no hay que tocar el testbench: después de `python assembler.py`, simulá con **Restart**.
   El archivo se vuelve a leer al empezar la simulación. Si Vivado no toma el cambio, usá **Relaunch Simulation**.
3. Mirá en la consola la línea `Programa leido de ...: N palabras`. N tiene que coincidir con la cantidad de
   instrucciones del programa.

El testbench toma solo las líneas con la forma `prog[n] = 32'hXXXXXXXX;` y ignora el resto (comentarios, líneas en
blanco). Lo que no aparece en el archivo queda en HALT.

> **Nota:** los módulos se llaman distinto (`top_tb` y `top_tb_file`) para que no choquen. Si los dos están en las
> fuentes de simulación, elegí uno como top de simulación.

#### Pipeline (`pipeline_tb.sv`)

1. Una sola vez, poné las tres rutas absolutas con barras normales (`/`):

   ```systemverilog
   localparam RUTA_PROGRAMA = "C:/Users/usuario/proyecto/outputs/machine_code.txt";
   localparam RUTA_ESTADO   = "C:/Users/usuario/proyecto/outputs/rtl_state.txt";
   localparam RUTA_RELOJ    = "C:/Users/usuario/proyecto/outputs/rtl_clocks.txt";
   ```

2. Elegí `pipeline_from_file_tb` como top de simulación y simulá. Para cada programa nuevo alcanza con **Restart**.
3. El testbench corre hasta que sube `o_halt` (máximo `MAX_CYCLES = 2000` ciclos de reloj) y muestra una línea
   `[retiro] PC = ...` por cada instrucción que sale del pipeline.
4. `rtl_state.txt` usa el mismo formato que el del monociclo. `rtl_clocks.txt` tiene una sola línea,
   `CICLOS_RELOJ=n`, con los ciclos de reloj desde que arranca hasta que sube `o_halt`.

### 3. Comparar con el modelo

```
python monocycle_model.py
```

Por defecto lee `machine_code.txt`, escribe `py_model_state.txt` y compara con `rtl_state.txt` y `rtl_clocks.txt`.
Con otras rutas:

```
python monocycle_model.py -i machine_code.txt --rtl "C:/.../rtl_state.txt" --reloj "C:/.../rtl_clocks.txt"
```

Opciones: `-o` (estado del modelo), `--imem` y `--dmem` (tamaño de las memorias, en palabras; 256 por defecto) y
`--max-ciclos` (500 por defecto; tiene que ser coherente con el límite del testbench).

El resultado:

- `IGUALES`: el RTL y el modelo terminaron en el mismo estado.
- `DIFERENTES`: lista cada línea que difiere, con el valor del modelo y el del RTL.
- `RELOJ IGUAL` / `RELOJ DIFERENTE`: los ciclos de reloj medidos por el testbench contra los esperados.
- Al final, `TEST PASSED` (verde) si el estado y el reloj coinciden, o `TEST FAILED` (rojo, código de salida 1) si algo
  difiere o el modelo no llegó al HALT. Si falta `rtl_clocks.txt`, el estado puede coincidir pero no se da el test por
  aprobado (aviso en amarillo).

#### Ciclos de reloj esperados del pipeline

El modelo calcula cuántos ciclos de reloj debe tardar el pipeline:

```
ciclos de reloj = N + 4 + L + 2·R
```

- `N`: instrucciones ejecutadas, sin contar el HALT.
- `4`: llenado del pipeline (el HALT llega a WB 4 ciclos después de la última instrucción).
- `L`: stalls por load-use (la instrucción ejecutada justo después de un load lee el registro que ese load escribe).
- `R`: saltos tomados (`beq`/`bne` tomados, `jal` y `jalr`; los saltos se resuelven en EX y cuestan 2 ciclos cada uno).

Esta comprobación mide algo que el estado final no ve: que los riesgos se resuelvan con la cantidad justa de stalls y
flushes. Un forwarding de menos o un stall de más cambia este número aunque el resultado final sea correcto.

## Formato del estado

Es idéntico en `rtl_state.txt` y en `py_model_state.txt`:

```
PC=0000009c
CICLOS=45
HALT=1
ERROR_IMEM=0
ERROR_DMEM=0
x0=00000000
...
x31=00000000
MEM[0x00000000]=0000000c
```

| Línea | Significado |
|---|---|
| `PC` | PC final. En el pipeline, el PC de la instrucción HALT (o el PC fuera de rango al que se saltó). |
| `CICLOS` | Instrucciones ejecutadas (sin contar el HALT). En el pipeline son los pulsos de `o_retire`: instrucciones que salen del pipeline, sin burbujas ni el HALT. |
| `HALT` | 1 si el programa llegó al HALT. |
| `ERROR_IMEM` | 1 si alguna vez el PC estuvo fuera de la memoria de programa. |
| `ERROR_DMEM` | 1 si hubo algún acceso a datos fuera de rango mientras se ejecutaba. |
| `x0` ... `x31` | Registros finales. |
| `MEM[0x...]` | Palabras de la memoria de datos distintas de cero. La dirección es en bytes y es la del primer byte de la palabra de 4 bytes. |

En el pipeline, un error de memoria o una instrucción ilegal solo cuentan si la instrucción llega a WB: lo que pasa en
un camino erróneo (instrucciones que se descartan tras un salto) no se reporta. Una instrucción ilegal se ejecuta como
un `nop` y cuenta como instrucción ejecutada.

`rtl_clocks.txt` (solo pipeline):

```
CICLOS_RELOJ=121
```

## Programas fijos del pipeline

Están en `programas/`. Los de `*_maquina.txt` se copian a `machine_code.txt` para simularlos. Los de borde están
escritos directamente en código máquina porque el ensamblador no puede emitir instrucciones ilegales.

| Programa | Instr. ejecutadas | Ciclos de reloj | Qué cubre |
|---|---|---|---|
| `pipeline_hazards` | 85 | 121 | Forwarding desde EX/MEM y MEM/WB, write-through del banco de registros, prioridad EX/MEM sobre MEM/WB, los dos operandos adelantados, x0, dato de un store adelantado, store seguido de load, load-use, branches y saltos, load seguido de un branch que lo usa, `jal`/`jalr`, HALT justo después de un salto tomado. |
| `pipeline_stress` | 90 | 130 | Caminos erróneos detrás de un salto tomado (HALT, stores, `jal`, loads que no deben tener efecto), saltos tomados seguidos, cadenas de loads, bucle con load-use, escrituras parciales y cadena de operaciones de la ALU. |
| `regresion_40` | 45 | 63 | Regresión del monociclo: operaciones de la ALU, loads, stores y saltos. |
| `regresion_58` | 56 | 72 | Regresión del monociclo (programa más largo). |
| `pipeline_borde1` | 33 | 38 | Instrucciones ilegales (se ejecutan como `nop`) y accesos a dmem fuera de rango (`ERROR_DMEM=1`). |
| `pipeline_borde2` | 7 | 17 | Errores solo en caminos erróneos: no deben reportarse. Incluye un `jal` en la última palabra de la memoria. |
| `pipeline_borde3` | 4 | 10 | `jalr` a una dirección fuera de la memoria de programa: termina con `HALT=1`, `ERROR_IMEM=1` y PC 0x1000. |

Todos dieron `TEST PASSED`.

## Programas aleatorios

`gen_program_rand.py` escribe un `machine_code.txt` aleatorio. La misma semilla da siempre el mismo programa.

```
python gen_program_rand.py                  # semilla al azar (se imprime)
python gen_program_rand.py -s 1234          # reproduce el programa de la semilla 1234
python gen_program_rand.py -o outputs/machine_code.txt --errores no
```

Escribe `outputs/machine_code.txt` por defecto (`-o` para cambiarlo), con el desensamblado en el comentario de cada
línea, e imprime un resumen: tipos de instrucción, instrucciones ejecutadas, PC final y ciclos de reloj esperados.
Después se simula el RTL y se corre el modelo, como con cualquier otro programa.

**Qué genera**

- **Dependencias densas:** casi todo usa x1 a x6 y las fuentes se eligen entre los últimos registros escritos, así que
  hay forwarding a distancia 1, 2 y 3 y loads seguidos de su uso.
- **Estructuras de programa:** `if` y `if/else` (condiciones tipo `x & 1` o `a < b`), bucles con contador en registro,
  recorridos de arreglo con puntero y bucles con el contador en memoria; llamadas y retornos con `jal`/`jalr`;
  saltos indirectos con `jalr`; acceso indexado a memoria; store seguido de load a la misma palabra con tamaños
  distintos (`sb`/`sh`/`sw` con `lb`/`lh`/`lw`/`lbu`/`lhu`).
- **Camino erróneo:** tras los saltos que siempre se toman va una región que nunca se ejecuta: HALT, instrucciones
  ilegales, stores y loads válidos o fuera de rango. Si el pipeline commitea algo de eso, el estado final no coincide.
- **Errores en el camino ejecutado:** instrucciones ilegales (se ejecutan como `nop`) y, solo en el 20 % de los
  programas ("modo errores"), accesos a dmem fuera de rango y un `jalr` a PC fuera de rango. Se limita porque los
  flags `ERROR_*` quedan encendidos: si todos los programas los tuvieran, no se vería un error reportado de más.

**Garantías:** los programas siempre terminan (saltos solo hacia adelante y bucles con un contador acotado en un
registro reservado). Si el modelo está junto al generador, cada candidato se corre en el modelo y se descarta si
ejecuta más de 400 instrucciones o supera los 1500 ciclos de reloj, para quedar por debajo de los límites del modelo
(500) y del testbench (`MAX_CYCLES = 2000`).

**Opciones:** `--errores {auto,si,no}`, `--sin-ilegales`, `--sin-indirectos`, `--largo N`, `--modelo ruta`,
`--borrar` (borra `rtl_state.txt` y `rtl_clocks.txt` viejos), `--max-ejec` y `--max-reloj`.

El generador tiene su propio codificador de instrucciones. Su salida se contrastó contra el ensamblador sobre 600
programas y las palabras coincidieron (salvo las ilegales, que el ensamblador no puede emitir).

## Lote de programas aleatorios: `run_random.py`

Genera N programas, los simula todos con **un solo Vivado** y juzga cada uno con el modelo.

```
python run_random.py -n 100                 # 100 programas, semillas consecutivas desde una al azar
python run_random.py -n 100 -s 1000         # semillas 1000 a 1099
python run_random.py -n 50 --errores no     # lo que no es de este script se pasa al generador
python run_random.py --solo-juzgar          # vuelve a comparar lo que ya está en rand_results (sin Vivado)
```

Pasos:

1. Genera los programas con `gen_program_rand.py` en `rand_results/seed_N/machine_code.txt`.
2. Lanza Vivado una sola vez con `run_random.tcl`. Por cada programa, el Tcl lo copia a la carpeta del testbench,
   simula con `restart` + `run -all` (si el `restart` no sirve, relanza la simulación en cada programa) y guarda
   `rtl_state.txt` y `rtl_clocks.txt` en la carpeta de la semilla. El Tcl solo simula: no decide PASS/FAIL.
3. Corre el modelo sobre cada semilla y decide PASS/FAIL según `TEST PASSED`.
4. Imprime solo las semillas que fallaron (con el motivo y el comando para reproducirlas), el total `N/N OK` y qué
   cubrió la corrida (instrucciones ejecutadas, stalls load-use, saltos tomados, programas con error imem/dmem).
   Escribe `junit.xml` y sale con 0 (todo pasó), 1 (alguno falló) o 2 (error de configuración o de Vivado).

**Configuración** (una sola vez, constantes al principio de `run_random.py` o argumentos):

| Qué | Argumento | Por defecto |
|---|---|---|
| Proyecto de Vivado (`.xpr`) | `--proj` o variable `RISCV_XPR` | ver `DEFAULT_XPR` en el script |
| Generador | `--gen` | `asm/gen_program_rand.py` |
| Modelo | `--model` | lo busca junto al script |
| Carpeta del testbench | `--prog-dir` | `outputs/` (tiene que coincidir con las `RUTA_*` del testbench) |
| Testbench | `--tb` | `pipeline_from_file_tb` |
| Relanzar en cada programa | `--relanzar` | no (usa `restart`, más rápido) |

**Carpeta `rand_results/`:** `seed_N/` (con `machine_code.txt`, `gen.txt`, `status.txt`, `rtl_state.txt`,
`rtl_clocks.txt`, `py_model_state.txt` y `model.txt`), más `vivado.log`, `simulate.log`, `seeds.txt`, `done.txt` y
`junit.xml`. Al empezar una corrida se borran las carpetas `seed_*` de la anterior.

> **Ojo:** durante la corrida se pisan `outputs/machine_code.txt`, `rtl_state.txt` y `rtl_clocks.txt`, porque son los
> archivos que usa el testbench. Si alguna semilla falla, al final queda en `outputs/machine_code.txt` el programa de
> la primera semilla fallida, listo para simularlo en la GUI y mirar las ondas.

**Resultado de las corridas hechas:** 2 tandas de 200 programas (una con modo errores automático y otra con
`--errores no`): 400/400 OK, con unas 67 000 instrucciones ejecutadas y más de 3 000 stalls load-use, sin diferencias
de estado ni de ciclos de reloj con el modelo.

## Qué prueba y qué no

- Prueba que el RTL ejecuta igual que el modelo **el mismo código máquina**, y que tarda la cantidad de ciclos de
  reloj esperada.
- Los programas fijos y los aleatorios cubren forwarding, stalls por load-use, flush por salto, HALT, instrucciones
  ilegales, errores de memoria y caminos erróneos.
- No prueba que el ensamblador codifique bien: un error de codificación sería igual en los dos. (El generador
  aleatorio usa un codificador propio, contrastado contra el ensamblador.)
- El modelo y el RTL salen de las mismas decisiones de diseño. Si ambos entienden mal una instrucción de la misma
  forma, la comparación no lo muestra.
- No cubre el modo paso a paso (`i_enable` intermitente), la UART ni la Debug Unit: los testbenches corren con
  `i_enable = 1`. Tampoco el timing ni la implementación en la placa.

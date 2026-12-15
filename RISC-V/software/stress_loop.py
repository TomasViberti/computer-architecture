r"""Prueba repetida con la placa: deja el estado limpio, carga un programa, lo corre y lo compara con el modelo.

    python stress_loop.py -p COM12 -n 100 ..\scripts\asm\program_stress.txt          (reset: clear)
    python stress_loop.py -p COM12 -n 20 --reset vivado ..\scripts\asm\program.txt ..\scripts\asm\program_stress.txt
    python stress_loop.py --sim -n 5 ..\scripts\asm\program_stress.txt               (sin placa)

--reset clear   corre programas cortos que ponen en cero los registros y la memoria de datos (default). La primera
                vez limpia toda la memoria de datos; despues solo las palabras que escriben los programas
                (con --clear-all, toda la memoria en cada vuelta)
--reset vivado  reprograma la FPGA con Vivado en modo batch (lento: unos 20 a 40 s por vuelta)
--reset none    no limpia nada

En cada vuelta corre todos los programas dados. Las corridas con diferencias o error se guardan en --out.
"""
import argparse
import subprocess
import sys
import tempfile
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from riscv_debugger import DebugSession, ProtocolError, assemble_text, load_program   # noqa: E402
from riscv_debugger.legacy import model                                                # noqa: E402
from riscv_debugger.transport import BYTE_DELAY                                        # noqa: E402

# --- COMPLETAR (o pasarlas con --vivado y --bit) ---------------------------------------------
VIVADO = r"COMPLETAR: ruta a vivado.bat, por ejemplo C:\Xilinx\Vivado\2023.1\bin\vivado.bat"
BITSTREAM = r"COMPLETAR: ruta al .bit, por ejemplo ...\project_4\project_4.runs\impl_1\top_xxx.bit"
# ---------------------------------------------------------------------------------------------

CLEAR_CHUNK = 200       # stores por programa de limpieza (la memoria de programa tiene 256 palabras)

TCL = """open_hw_manager
connect_hw_server
open_hw_target
set dev [lindex [get_hw_devices xc7a35t*] 0]
current_hw_device $dev
set_property PROGRAM.FILE {{{bit}}} $dev
program_hw_devices $dev
refresh_hw_device $dev
close_hw_target
disconnect_hw_server
close_hw_manager
exit
"""


def dmem_footprint(program, imem_depth=256, dmem_depth=256):
    """Direcciones de memoria de datos que el modelo deja distintas de cero al terminar el programa."""
    cpu = model.Cpu(program.words, imem_depth, dmem_depth)
    while cpu.ciclos < 200_000 and cpu.paso():
        pass
    out = set()
    for line in model.lineas_estado(cpu, cpu.en_halt()):
        key, val = line.split("=", 1)
        if key.startswith("MEM[") and int(val, 16) != 0:
            out.add(int(key[4:-1], 16))
    return out


def build_clear_programs(addresses):
    """Programas que ponen en cero x1..x31 y las palabras de memoria de datos dadas."""
    addrs = sorted(addresses)
    chunks = [addrs[i:i + CLEAR_CHUNK] for i in range(0, len(addrs), CLEAR_CHUNK)] or [[]]
    programs = []
    for k, chunk in enumerate(chunks):
        lines = [f"addi x{r}, x0, 0" for r in range(1, 32)] if k == 0 else []
        lines += [f"sw x0, {a}(x0)" for a in chunk]
        lines.append("halt")
        programs.append(assemble_text("\n".join(lines)))
    return programs


def check_vivado(vivado, bit):
    if "COMPLETAR" in vivado or "COMPLETAR" in bit:
        raise SystemExit("Falta completar VIVADO y BITSTREAM al principio de stress_loop.py (o usar --vivado y --bit)")
    if not Path(vivado).is_file():
        raise SystemExit(f"No existe vivado: {vivado}")
    if not Path(bit).is_file():
        raise SystemExit(f"No existe el bitstream: {bit}")


def vivado_reprogram(vivado, bit):
    with tempfile.TemporaryDirectory() as d:
        tcl = Path(d) / "program.tcl"
        tcl.write_text(TCL.format(bit=Path(bit).as_posix()))
        r = subprocess.run([vivado, "-mode", "batch", "-nolog", "-nojournal", "-source", str(tcl)],
                           capture_output=True, text=True, timeout=300)
    out = (r.stdout or "") + (r.stderr or "")
    if r.returncode != 0 or "End of startup status: HIGH" not in out:
        raise RuntimeError("Vivado no pudo programar la FPGA:\n" + "\n".join(out.strip().splitlines()[-15:]))
    time.sleep(1.0)     # que la placa arranque antes del primer comando


def reset_board(s, args, clear_programs, full_clear_programs, state):
    if args.reset == "none":
        return
    if args.reset == "vivado":
        if s.is_sim:
            s.sim_reprogram()
        else:
            vivado_reprogram(args.vivado, args.bit)
        s.transport.flush_input()
        return
    todo = full_clear_programs if (state["first"] or args.clear_all) else clear_programs
    state["first"] = False
    for p in todo:                              # clear
        s.load(p)
        s.run(args.timeout)


def run_one(s, program, timeout):
    s.load(program)
    st = s.run(timeout)
    return st, s.compare_with_model(st)


def save_failure(out_dir, it, name, st, diffs, error):
    d = Path(out_dir) / f"{it:04d}_{Path(name).stem}"
    d.mkdir(parents=True, exist_ok=True)
    text = error or "\n".join(diffs)
    (d / "diferencias.txt").write_text(text + "\n", encoding="utf-8")
    if st is not None:
        DebugSession.save_state(st, str(d / "rtl_state.txt"))


def main(argv=None):
    ap = argparse.ArgumentParser(description="Repite reset + carga + ejecucion + comparacion con el modelo")
    ap.add_argument("programs", nargs="+", help="programas (.s/.txt o machine_code.txt); en cada vuelta corren todos")
    ap.add_argument("-p", "--port")
    ap.add_argument("-b", "--baud", type=int, default=115200)
    ap.add_argument("--sim", action="store_true", help="usar la Debug Unit simulada")
    ap.add_argument("-n", type=int, default=10, help="vueltas (default: 10)")
    ap.add_argument("--reset", choices=["clear", "vivado", "none"], default="clear")
    ap.add_argument("--vivado", default=VIVADO, help="ruta a vivado.bat")
    ap.add_argument("--bit", default=BITSTREAM, help="ruta al .bit")
    ap.add_argument("--load-delay", type=float, default=BYTE_DELAY * 1000, metavar="MS",
                    help="pausa en ms entre bytes enviados (default: 0.1; 0 = rafaga continua)")
    ap.add_argument("--clear-all", action="store_true",
                    help="con --reset clear: limpiar toda la memoria de datos en cada vuelta (mas lento)")
    ap.add_argument("-t", "--timeout", type=float, default=10.0)
    ap.add_argument("--out", default="stress_fallas", help="carpeta donde se guardan las corridas con diferencias")
    ap.add_argument("--stop-on-fail", action="store_true", help="parar en la primera diferencia o error")
    args = ap.parse_args(argv)
    if not 0 <= args.load_delay <= 50:
        raise SystemExit("--load-delay: entre 0 y 50 ms")

    programs = []
    for path in args.programs:
        try:
            programs.append((path, load_program(path)))
        except Exception as e:                 # noqa: BLE001
            raise SystemExit(f"{path}: {e}")
    foot = set()
    for _, p in programs:
        foot |= dmem_footprint(p)
    clear_programs = build_clear_programs(foot) if args.reset == "clear" else []
    full_clear_programs = build_clear_programs({4 * i for i in range(256)}) if args.reset == "clear" else []
    state = {"first": True}
    if args.reset == "vivado" and not args.sim:
        check_vivado(args.vivado, args.bit)

    if args.sim:
        s = DebugSession.open_sim()
    else:
        if not args.port:
            raise SystemExit("Indica el puerto con -p (o usa --sim)")
        try:
            s = DebugSession.open_serial(args.port, args.baud, byte_delay=args.load_delay / 1000.0)
        except Exception as e:                 # noqa: BLE001
            raise SystemExit(f"No se pudo abrir {args.port}: {e}")
    print(f"{s.name} | {len(programs)} programa(s) | {args.n} vuelta(s) | reset: {args.reset}"
          + (f" (x1..x31 y {len(foot)} palabras de memoria; la primera vez toda la memoria de datos)"
                                if args.reset == "clear" else ""))

    stats = {path: {"ok": 0, "diff": 0, "error": 0} for path, _ in programs}
    t0 = time.monotonic()
    stop = False
    try:
        for it in range(1, args.n + 1):
            for path, prog in programs:
                t = time.monotonic()
                st, diffs, error = None, [], None
                try:
                    reset_board(s, args, clear_programs, full_clear_programs, state)
                    st, diffs = run_one(s, prog, args.timeout)
                except (ProtocolError, TimeoutError, OSError, RuntimeError) as e:
                    error = f"{type(e).__name__}: {e}"
                    try:
                        s.transport.flush_input()
                    except Exception:           # noqa: BLE001
                        pass
                dt = time.monotonic() - t
                name = Path(path).name
                if error:
                    stats[path]["error"] += 1
                    print(f"[{it:>4}/{args.n}] {name:<24} ERROR      {error.splitlines()[0]}  ({dt:.1f} s)")
                elif diffs:
                    stats[path]["diff"] += 1
                    print(f"[{it:>4}/{args.n}] {name:<24} DIFERENTES {len(diffs)} diferencia(s)  ({dt:.1f} s)")
                    for d in diffs[:6]:
                        print("      " + d.strip())
                    if len(diffs) > 6:
                        print(f"      ... y {len(diffs) - 6} mas")
                else:
                    stats[path]["ok"] += 1
                    print(f"[{it:>4}/{args.n}] {name:<24} IGUALES     ({dt:.1f} s)")
                if error or diffs:
                    save_failure(args.out, it, name, st, diffs, error)
                    if args.stop_on_fail:
                        stop = True
                        break
            if stop:
                break
    except KeyboardInterrupt:
        print("\nInterrumpido.")
    finally:
        s.close()

    print(f"\nResumen ({time.monotonic() - t0:.0f} s):")
    bad = 0
    for path, c in stats.items():
        total = c["ok"] + c["diff"] + c["error"]
        bad += c["diff"] + c["error"]
        print(f"  {Path(path).name:<24} {total:>4} corridas: {c['ok']} IGUALES, {c['diff']} DIFERENTES, {c['error']} ERROR")
    if bad:
        print(f"  Detalle de las fallas en: {args.out}{chr(92) if sys.platform == 'win32' else '/'}")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())

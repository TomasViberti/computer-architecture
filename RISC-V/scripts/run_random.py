#!/usr/bin/env python3
"""
run_random.py - Corre muchos programas aleatorios en el pipeline con un solo comando.

    py run_random.py -n 100                100 programas (semillas consecutivas desde una al azar)
    py run_random.py -n 100 -s 1000        semillas 1000 a 1099
    py run_random.py -n 50 --errores no    las opciones que no conoce se las pasa al generador
    py run_random.py --solo-juzgar         vuelve a comparar lo que ya esta en rand_results (sin Vivado)

Como funciona:
    1. Genera los programas con gen_program_rand.py (rand_results/seed_N/machine_code.txt).
    2. Lanza Vivado UNA sola vez con run_random.tcl: simula cada programa y guarda el estado
       y los ciclos de reloj que escribe el testbench.
    3. Corre el modelo sobre cada semilla y decide PASS/FAIL (TEST PASSED del modelo).
    4. Imprime el resumen, escribe junit.xml y sale con: 0 = todo paso | 1 = alguno fallo | 2 = error.

Ojo: durante la corrida se pisan outputs/machine_code.txt y los rtl_*.txt (los usa el testbench).
"""
import argparse
import os
import random
import re
import shutil
import subprocess
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

HERE = Path(__file__).resolve().parent

# ---- Configuracion (editar aca) ---------------------------------------------
DEFAULT_XPR = Path(os.environ.get("RISCV_XPR", r"C:/Users/GastonCapdevila/Documents/UNC/ARQdC/project_4/project_4.xpr"))
DEFAULT_OUT = HERE / "rand_results"
DEFAULT_GEN = HERE / "asm" / "gen_program_rand.py"
DEFAULT_PROG_DIR = HERE / "outputs"      # carpeta que usa el TB: machine_code.txt, rtl_state.txt, rtl_clocks.txt
MODEL_NAMES = HERE / "riscv_model.py"
SIMSET = "sim_1"
TB_NAME = "pipeline_from_file_tb"
ANSI = re.compile(r"\x1b\[[0-9;]*m")


def error(msg: str) -> int:
    print(f"ERROR: {msg}", file=sys.stderr)
    return 2


def read(path: Path) -> str:
    return path.read_text(encoding="utf-8", errors="replace") if path.exists() else ""


def find_vivado(hint: str):
    """Busca Vivado en el PATH y, si no, en las carpetas de instalacion tipicas."""
    if shutil.which(hint):
        return shutil.which(hint)
    if os.name == "nt":
        exe = "vivado.bat"
        roots = [f"{d}:/{n}/Vivado" for d in "CDEFGH" for n in ("Xilinx", "AMDDesignTools")]
    else:
        exe = "vivado"
        roots = ["/tools/Xilinx/Vivado", "/opt/Xilinx/Vivado", str(Path.home() / "Xilinx/Vivado")]
    found = [p for r in roots for p in Path(r).glob(f"*/bin/{exe}")]
    return str(max(found, key=lambda p: p.parts[-3])) if found else None


def find_model(hint):
    if hint:
        return Path(hint) if Path(hint).is_file() else None
    for d in (HERE, HERE / "asm", HERE.parent):
        if isinstance(MODEL_NAMES, Path):
            if (d / MODEL_NAMES).is_file():
                return d / MODEL_NAMES
        else:
            for n in MODEL_NAMES:
                if (d / n).is_file():
                    return d / n
    return None


# ---- 1. Generar -----------------------------------------------------------------
def generate(seeds, out: Path, gen: Path, model: Path, extra):
    """Genera un programa por semilla. Devuelve {semilla: motivo} de las que fallaron."""
    failed = {}
    for i, s in enumerate(seeds, 1):
        d = out / f"seed_{s}"
        d.mkdir(parents=True, exist_ok=True)
        cmd = [sys.executable, str(gen), "-s", str(s), "-o", str(d / "machine_code.txt"),
               "--modelo", str(model)] + extra
        p = subprocess.run(cmd, capture_output=True, text=True, encoding="utf-8", errors="replace")
        (d / "gen.txt").write_text(p.stdout + p.stderr, encoding="utf-8")
        if p.returncode != 0 or not (d / "machine_code.txt").exists():
            failed[s] = "el generador fallo: " + (p.stderr.strip().splitlines() or p.stdout.strip().splitlines() or ["?"])[-1][:100]
        if i % 25 == 0 or i == len(seeds):
            print(f"  generados {i}/{len(seeds)}")
    return failed


# ---- 2. Simular -------------------------------------------------------------------
def run_vivado(vivado: str, args, out: Path) -> bool:
    env = {
        **os.environ,
        "PROJ": args.proj.resolve().as_posix(),
        "OUT": out.as_posix(),
        "SIMSET": SIMSET,
        "TB": args.tb,
        "PROG_DIR": args.prog_dir.resolve().as_posix(),
        "RELAUNCH": "1" if args.relanzar else "0",
    }
    cmd = [vivado, "-mode", "batch", "-nojournal", "-notrace",
           "-log", str(out / "vivado.log"), "-source", str(HERE / "run_random.tcl")]
    proc = subprocess.Popen(cmd, env=env, cwd=out, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                            text=True, encoding="utf-8", errors="replace")
    for line in proc.stdout:                      # solo mostramos el avance; el resto va al log
        if args.verbose or line.startswith("[rand]"):
            print(line.rstrip())
    proc.wait()
    return (out / "done.txt").exists()


# ---- 3. Juzgar --------------------------------------------------------------------
def judge(d: Path, model: Path):
    """Devuelve (motivo o None si paso, estadisticas del modelo)."""
    status = read(d / "status.txt").strip() or "no se simulo"
    if status != "OK":
        return status.splitlines()[0][:150], {}
    p = subprocess.run([sys.executable, str(model), "-i", str(d / "machine_code.txt"),
                        "-o", str(d / "py_model_state.txt"),
                        "--rtl", str(d / "rtl_state.txt"), "--reloj", str(d / "rtl_clocks.txt")],
                       capture_output=True, text=True, encoding="utf-8", errors="replace")
    txt = ANSI.sub("", p.stdout + p.stderr)
    (d / "model.txt").write_text(txt, encoding="utf-8")
    st = {}
    m = re.search(r"N=(\d+) \+ 4 \+ L=(\d+).*R=(\d+)", txt)
    if m:
        st = {"n": int(m.group(1)), "l": int(m.group(2)), "r": int(m.group(3))}
    estado = read(d / "py_model_state.txt")
    st["err"] = "ERROR_IMEM=1" in estado or "ERROR_DMEM=1" in estado
    if p.returncode == 0 and "TEST PASSED" in txt:
        return None, st
    lines = [l.strip() for l in txt.splitlines() if l.strip()]
    diffs = [l for l in lines if re.match(r"\S+: modelo ", l)]
    reloj = [l for l in lines if l.startswith("RELOJ DIFERENTE")]
    partes = []
    if diffs:
        partes.append(f"{len(diffs)} dif. de estado, p.ej. {diffs[0]}")
    if reloj:
        partes.append(reloj[0])
    if not partes:
        partes.append(lines[-1] if lines else "el modelo no dio TEST PASSED")
    return " | ".join(partes)[:200], st


def write_junit(path: Path, results: dict) -> None:
    failures = sum(1 for reason in results.values() if reason)
    suite = ET.Element("testsuite", name="random", tests=str(len(results)), failures=str(failures))
    for name, reason in results.items():
        case = ET.SubElement(suite, "testcase", name=name)
        if reason:
            ET.SubElement(case, "failure", message=reason)
    ET.ElementTree(suite).write(path, encoding="utf-8", xml_declaration=True)


def parse_args():
    p = argparse.ArgumentParser(description="Programas aleatorios en el pipeline (Vivado una sola vez)",
                                allow_abbrev=False,
                                epilog="Las opciones que no son de este script se pasan al generador (--errores no, --sin-ilegales, ...).")
    p.add_argument("-n", type=int, default=20, help="cantidad de programas (default: 20)")
    p.add_argument("-s", "--semilla", type=int, default=None, help="primera semilla (default: una al azar)")
    p.add_argument("--proj", type=Path, default=DEFAULT_XPR, help="proyecto .xpr (o variable RISCV_XPR)")
    p.add_argument("--vivado", default="vivado", help="ejecutable o ruta completa a vivado(.bat)")
    p.add_argument("--out", type=Path, default=DEFAULT_OUT, help="carpeta de resultados")
    p.add_argument("--gen", type=Path, default=DEFAULT_GEN, help="generador de programas")
    p.add_argument("--model", default=None, help="modelo en Python (default: lo busca junto a este script)")
    p.add_argument("--prog-dir", type=Path, default=DEFAULT_PROG_DIR,
                   help="carpeta donde el TB lee machine_code.txt y escribe rtl_*.txt (debe coincidir con sus RUTA_*)")
    p.add_argument("--tb", default=TB_NAME, help=f"testbench (default: {TB_NAME})")
    p.add_argument("--relanzar", action="store_true", help="relanzar la simulacion en cada programa (mas lento, mas seguro)")
    p.add_argument("--solo-juzgar", action="store_true", help="no genera ni simula: compara lo que ya hay en --out")
    p.add_argument("-v", "--verbose", action="store_true", help="mostrar toda la salida de Vivado")
    return p.parse_known_args()


def main() -> int:
    args, extra = parse_args()
    out = args.out.resolve()
    model = find_model(args.model)
    if model is None:
        return error("no encuentro el modelo en Python. Usa --model <ruta>")

    gen_fail = {}
    if args.solo_juzgar:
        seeds = sorted(int(p.name[5:]) for p in out.glob("seed_*") if p.name[5:].isdigit())
        if not seeds:
            return error(f"no hay carpetas seed_N en {out}")
    else:
        if not args.gen.is_file():
            return error(f"no existe el generador {args.gen}. Usa --gen <ruta>")
        vivado = find_vivado(args.vivado)
        if not vivado:
            return error("no encuentro Vivado. Agregalo al PATH o usa --vivado <ruta a vivado.bat>")
        if not args.proj.is_file():
            return error(f"no existe el proyecto {args.proj.resolve()}\n       Usa --proj <ruta.xpr> o defini la variable RISCV_XPR")
        if not args.prog_dir.is_dir():
            return error(f"no existe la carpeta del TB {args.prog_dir.resolve()}. Usa --prog-dir")
        first = args.semilla if args.semilla is not None else random.SystemRandom().randrange(10**8)
        seeds = list(range(first, first + args.n))
        print(f"Semillas {seeds[0]} a {seeds[-1]}  (generador: {args.gen.name}, modelo: {model.name})")

        out.mkdir(parents=True, exist_ok=True)
        for old in out.glob("seed_*"):               # resultados de la corrida anterior
            shutil.rmtree(old, ignore_errors=True)
        (out / "done.txt").unlink(missing_ok=True)

        gen_fail = generate(seeds, out, args.gen.resolve(), model.resolve(), extra)
        simular = [s for s in seeds if s not in gen_fail]
        if not simular:
            return error("el generador fallo en todas las semillas (mira rand_results/seed_N/gen.txt)")
        (out / "seeds.txt").write_text("\n".join(map(str, simular)) + "\n")

        print(f"Corriendo Vivado... ({len(simular)} programas, log completo en {out / 'vivado.log'})")
        if not run_vivado(vivado, args, out):
            print("\n".join(read(out / "vivado.log").splitlines()[-15:]))
            return error(f"Vivado no termino la corrida. Revisa {out / 'vivado.log'}")

    results, stats = {}, []
    for s in seeds:
        if s in gen_fail:
            results[f"seed_{s}"], st = gen_fail[s], {}
        else:
            results[f"seed_{s}"], st = judge(out / f"seed_{s}", model)
        if st:
            stats.append(st)

    fails = {k: v for k, v in results.items() if v}
    print("\n=============== RESUMEN ===============")
    for k, reason in fails.items():
        s = int(k[5:])
        print(f"  FAIL  semilla {s}  -> {reason}")
        print(f"        carpeta: {out / k}")
    print(f"\n{len(results) - len(fails)}/{len(results)} OK")
    ok = [x for x in stats if "n" in x]
    if ok:
        print(f"Cubrieron: {sum(x['n'] for x in ok)} instrucciones ejecutadas, {sum(x['l'] for x in ok)} stalls load-use, "
              f"{sum(x['r'] for x in ok)} saltos tomados, {sum(1 for x in stats if x['err'])} programas con error imem/dmem")
    if fails:
        s0 = int(next(iter(fails))[5:])
        extra_txt = (" " + " ".join(extra)) if extra else ""
        print(f"\nPara reproducir la primera: py {args.gen} -s {s0}{extra_txt}")
        if not args.solo_juzgar and (out / f"seed_{s0}" / "machine_code.txt").exists():
            shutil.copyfile(out / f"seed_{s0}" / "machine_code.txt", args.prog_dir / "machine_code.txt")
            print(f"Deje ese programa en {args.prog_dir / 'machine_code.txt'} para simularlo en la GUI.")
    write_junit(out / "junit.xml", results)
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
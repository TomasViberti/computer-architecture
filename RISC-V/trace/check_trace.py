#!/usr/bin/env python3
"""Compara la traza del RTL (rtl_trace.txt, de pipeline_trace_tb.sv) con el pipeline de Python.

    python check_trace.py [machine_code.txt] [rtl_trace.txt]

Para cada ciclo compara el PC de salida, HALT y las 18 palabras de latch. Si todo coincide,
los latches que muestran la CLI, la TUI y la GUI con el simulador son los mismos que da la placa.
"""
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "software"))
from riscv_debugger.pipeline_sim import Pipeline            # noqa: E402
from riscv_debugger.program import load_program             # noqa: E402

NAMES = ["IF/ID.pc", "IF/ID.instr", "IF/ID.flags", "IF/ID.fetch_pc",
         "ID/EX.pc", "ID/EX.rs1_data", "ID/EX.rs2_data", "ID/EX.imm", "ID/EX.regs", "ID/EX.ctrl",
         "EX/MEM.result", "EX/MEM.store", "EX/MEM.pc", "EX/MEM.ctrl",
         "MEM/WB.result", "MEM/WB.mem", "MEM/WB.pc", "MEM/WB.ctrl"]


def main():
    prog = Path(sys.argv[1]) if len(sys.argv) > 1 else ROOT / "scripts" / "machine_code.txt"
    trace = Path(sys.argv[2]) if len(sys.argv) > 2 else ROOT / "scripts" / "rtl_trace.txt"
    words = load_program(prog).words
    p = Pipeline()
    p.imem[:len(words)] = words
    errores = 0
    lineas = trace.read_text().split("\n")
    n = 0
    for linea in lineas:
        t = linea.split()
        if len(t) != 3 + 18:
            continue
        ciclo, halt = int(t[0]), int(t[1])
        pc = int(t[2], 16)
        rtl = [int(x, 16) for x in t[3:]]
        if ciclo > 0:
            p.edge()
        n += 1
        mio = p.latch_words()
        dif = [f"{NAMES[i]}: RTL {rtl[i]:08x}, Python {mio[i]:08x}" for i in range(18) if rtl[i] != mio[i]]
        if halt != int(p.halt):
            dif.append(f"halt: RTL {halt}, Python {int(p.halt)}")
        if pc != p.out_pc:
            dif.append(f"PC de salida: RTL {pc:08x}, Python {p.out_pc:08x}")
        if dif:
            errores += 1
            if errores <= 5:
                print(f"ciclo {ciclo}:")
                print("\n".join("  " + d for d in dif))
    if n == 0:
        sys.exit(f"no hay lineas en {trace}")
    if errores:
        print(f"\nDIFERENTES: {errores} ciclo(s) de {n} no coinciden")
        sys.exit(1)
    print(f"IGUALES: los {n} ciclos coinciden (latches, PC y halt)")


if __name__ == "__main__":
    main()

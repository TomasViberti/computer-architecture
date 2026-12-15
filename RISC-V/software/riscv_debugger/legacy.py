"""Acceso a los scripts que ya existen en RISC-V/scripts, sin copiarlos ni modificarlos.

- assembler.py        : el ensamblador (se reusan sus funciones de codificacion). Tambien se
                        acepta ensamblador.py, en scripts/ o en scripts/outputs/.
- riscv_model.py      : el modelo del CPU (lo usa la comparacion). Tambien se acepta modelo.py.

Se cargan por ruta para no depender del directorio desde el que se ejecuta el programa.
"""
import importlib.util
import os
from pathlib import Path

SCRIPTS_DIR = Path(__file__).resolve().parents[2] / "scripts"

# Donde y con que nombre puede estar cada script (se toma el primero que exista)
SEARCH_DIRS = [SCRIPTS_DIR, SCRIPTS_DIR / "asm", SCRIPTS_DIR / "outputs"]
ASSEMBLER_NAMES = ["assembler.py", "ensamblador.py"]
MODEL_NAMES = ["riscv_model.py", "modelo.py"]


def _find(names):
    for d in SEARCH_DIRS:
        for n in names:
            if (d / n).exists():
                return d / n
    return None


def _load(name, names):
    path = _find(names)
    if path is None:
        buscado = ", ".join(f"{d}{os.sep}{n}" for d in SEARCH_DIRS for n in names)
        raise ImportError(f"no encontre {' ni '.join(names)}. Busque en: {buscado}. "
                          "El software espera estar en RISC-V/software, con RISC-V/scripts al lado")
    spec = importlib.util.spec_from_file_location(name, path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


assembler = _load("rv_legacy_assembler", ASSEMBLER_NAMES)
model = _load("rv_legacy_model", MODEL_NAMES)

"""Programas que ponen en cero los registros y la memoria de datos.

La Debug Unit no borra nada entre programas: lo hace un programa corrido en el procesador.
"""
from .program import assemble_text

CLEAR_CHUNK = 200       # stores por programa (la memoria de programa tiene 256 palabras)


def build_clear_programs(addresses):
    """Programas que ponen en cero x1..x31 y las palabras de memoria de datos en esas direcciones (bytes)."""
    addrs = sorted(addresses)
    chunks = [addrs[i:i + CLEAR_CHUNK] for i in range(0, len(addrs), CLEAR_CHUNK)] or [[]]
    programs = []
    for k, chunk in enumerate(chunks):
        lines = [f"addi x{r}, x0, 0" for r in range(1, 32)] if k == 0 else []
        lines += [f"sw x0, {a}(x0)" for a in chunk]
        lines.append("halt")
        programs.append(assemble_text("\n".join(lines)))
    return programs


def build_full_clear_programs(dmem_depth=256):
    """Lo mismo para toda la memoria de datos."""
    return build_clear_programs({4 * i for i in range(dmem_depth)})

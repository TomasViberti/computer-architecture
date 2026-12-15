"""Protocolo de la Debug Unit del pipeline: constantes, armado de comandos y lectura de paquetes.

Es el protocolo de desing/rtl/debug/debug_unit.v (el encabezado de ese archivo es la referencia):

    PC -> FPGA   01 LOAD  N (2 bytes) + N palabras de 4 bytes   -> 00 OK | 01 | 02
    PC -> FPGA   02 RUN                                         -> 00 OK y, al llegar al HALT,
                                                                   el paquete 10 (estado final)
    PC -> FPGA   03 STEP  un ciclo de reloj                     -> paquete 11 (sin 00 delante)
    PC -> FPGA   04 MEM   memoria de datos                      -> paquete 12

    Paquetes 10 y 11:  tipo(1) banderas(1) PC(4) CICLOS(4) CICLOS_RELOJ(4) registros(128)
                       latches(72)  [solo el 10: NW(2) memoria de datos(4*NW)]
    Paquete 12:        tipo(1) NW(2) memoria de datos(4*NW)

Todos los numeros de varios bytes van con el byte menos significativo primero.
Cualquier comando desconocido contesta 01 y la Debug Unit descarta lo que siga hasta un silencio.
"""
import struct
from dataclasses import dataclass, field
from typing import Dict, List, Optional

# ---------------- comandos (PC -> FPGA) ----------------
CMD_LOAD = 0x01
CMD_RUN = 0x02
CMD_STEP = 0x03
CMD_MEM = 0x04

# ---------------- respuestas (FPGA -> PC) ----------------
REPLY_OK = 0x00
REPLY_ERR_CMD = 0x01
REPLY_ERR_PARAM = 0x02
REPLY_NAMES = {
    REPLY_OK: "OK",
    REPLY_ERR_CMD: "comando desconocido",
    REPLY_ERR_PARAM: "parametro invalido (N = 0 o mas palabras que la memoria de programa)",
}

# ---------------- paquetes (FPGA -> PC) ----------------
PKT_FINAL = 0x10        # estado final (RUN): con latches y memoria de datos
PKT_STEP = 0x11         # estado despues de un STEP: con latches, sin memoria de datos
PKT_MEM = 0x12          # memoria de datos

# Banderas de los paquetes 10 y 11
FLAG_HALT = 0x01        # el HALT llego a WB
FLAG_ERR_IMEM = 0x02
FLAG_ERR_DMEM = 0x04

# Capacidades
CAP_LOAD = 0x01
CAP_RUN = 0x02
CAP_STEP = 0x04
CAP_MEM = 0x08
CAP_NAMES = {CAP_LOAD: "LOAD", CAP_RUN: "RUN", CAP_STEP: "STEP", CAP_MEM: "MEM"}

HALT_WORD = 0x0000000B

# La Debug Unit descarta bytes hasta TIMEOUT_MS (100 ms) de silencio despues de un error
SILENCE_AFTER_ERROR = 0.3

# Palabras de latch que manda la Debug Unit, en este orden (NLAT = 18, ver debug_unit.v)
LATCH_WORDS = (4, 6, 4, 4)          # IF/ID, ID/EX, EX/MEM, MEM/WB
NLAT = sum(LATCH_WORDS)


class ProtocolError(Exception):
    """La FPGA contesto algo que el protocolo no espera, o no contesto."""


class Unsupported(ProtocolError):
    """La Debug Unit conectada no implementa ese comando."""


# ============================================================================
# Latches intermedios
# ============================================================================
# Cada latch llega como una lista de palabras de 32 bits. Esta tabla dice como se reparten
# los campos dentro de esas palabras (la fuente es la lectura de latches de pipeline.v).
# Un latch con un id que no esta en la tabla se muestra igual, como palabras crudas.

@dataclass(frozen=True)
class FieldSpec:
    name: str
    word: int           # palabra del latch donde esta el campo
    lsb: int = 0        # bit menos significativo dentro de la palabra
    width: int = 32
    fmt: str = "hex"    # hex | dec | bin | bool | instr (se desensambla)

    def extract(self, words):
        if self.word >= len(words):
            return None
        return (words[self.word] >> self.lsb) & ((1 << self.width) - 1)


@dataclass(frozen=True)
class LatchSpec:
    id: int
    name: str
    fields: tuple


LATCH_LAYOUT: Dict[int, LatchSpec] = {
    0: LatchSpec(0, "IF/ID", (
        FieldSpec("pc", 0), FieldSpec("instr", 1, fmt="instr"),
        FieldSpec("valid", 2, 0, 1, "bool"), FieldSpec("imem_err", 2, 1, 1, "bool"),
        FieldSpec("pc_busqueda", 3),
    )),
    1: LatchSpec(1, "ID/EX", (
        FieldSpec("pc", 0), FieldSpec("rs1_data", 1), FieldSpec("rs2_data", 2), FieldSpec("imm", 3),
        FieldSpec("rs1", 4, 0, 5, "dec"), FieldSpec("rs2", 4, 5, 5, "dec"),
        FieldSpec("rd", 4, 10, 5, "dec"), FieldSpec("funct3", 4, 15, 3, "bin"),
        FieldSpec("reg_write", 5, 0, 1, "bool"), FieldSpec("alu_src", 5, 1, 1, "bool"),
        FieldSpec("alu_ctrl", 5, 2, 4, "bin"), FieldSpec("mem_read", 5, 6, 1, "bool"),
        FieldSpec("mem_write", 5, 7, 1, "bool"), FieldSpec("mem_to_reg", 5, 8, 2, "bin"),
        FieldSpec("branch", 5, 10, 1, "bool"), FieldSpec("jump", 5, 11, 2, "bin"),
        FieldSpec("halt", 5, 13, 1, "bool"), FieldSpec("valid", 5, 14, 1, "bool"),
        FieldSpec("imem_err", 5, 15, 1, "bool"),
    )),
    2: LatchSpec(2, "EX/MEM", (
        FieldSpec("resultado", 0), FieldSpec("dato_store", 1), FieldSpec("pc", 2),
        FieldSpec("rd", 3, 0, 5, "dec"), FieldSpec("funct3", 3, 5, 3, "bin"),
        FieldSpec("valid", 3, 8, 1, "bool"), FieldSpec("imem_err", 3, 9, 1, "bool"),
        FieldSpec("reg_write", 3, 10, 1, "bool"), FieldSpec("mem_read", 3, 11, 1, "bool"),
        FieldSpec("mem_write", 3, 12, 1, "bool"), FieldSpec("mem_to_reg", 3, 13, 1, "bool"),
        FieldSpec("halt", 3, 14, 1, "bool"),
    )),
    3: LatchSpec(3, "MEM/WB", (
        FieldSpec("resultado", 0), FieldSpec("dato_mem", 1), FieldSpec("pc", 2),
        FieldSpec("rd", 3, 0, 5, "dec"), FieldSpec("valid", 3, 5, 1, "bool"),
        FieldSpec("imem_err", 3, 6, 1, "bool"), FieldSpec("dmem_err", 3, 7, 1, "bool"),
        FieldSpec("reg_write", 3, 8, 1, "bool"), FieldSpec("mem_to_reg", 3, 9, 1, "bool"),
        FieldSpec("halt", 3, 10, 1, "bool"),
    )),
}


@dataclass
class Latch:
    id: int
    words: List[int]

    @property
    def spec(self) -> Optional[LatchSpec]:
        return LATCH_LAYOUT.get(self.id)

    @property
    def name(self):
        return self.spec.name if self.spec else f"latch {self.id}"

    def fields(self):
        """Lista de (nombre, valor, formato). Sin layout conocido: una entrada por palabra."""
        if self.spec is None:
            return [(f"word{i}", w, "hex") for i, w in enumerate(self.words)]
        return [(f.name, f.extract(self.words), f.fmt) for f in self.spec.fields]


def latches_from_words(words):
    """Las 18 palabras del paquete -> [Latch(0..3)]."""
    out, k = [], 0
    for lid, n in enumerate(LATCH_WORDS):
        out.append(Latch(lid, list(words[k:k + n])))
        k += n
    return out


def latches_to_words(latches):
    return [w for l in sorted(latches, key=lambda l: l.id) for w in l.words]


# ============================================================================
# Estado e info
# ============================================================================

@dataclass
class CpuState:
    pc: int
    cycles: int                     # CICLOS: instrucciones retiradas (sin el HALT)
    halted: bool
    err_imem: bool
    err_dmem: bool
    regs: List[int]
    mem: List[int]                  # memoria de datos, una palabra por elemento
    latches: List[Latch] = field(default_factory=list)
    origin: str = ""                # "run" | "step": que comando lo produjo
    clock_cycles: int = 0           # CICLOS_RELOJ: ciclos de reloj con el procesador habilitado
    mem_stale: bool = False         # la memoria es la de un estado anterior (paso sin leer MEM)

    def changed_regs(self, prev: Optional["CpuState"]):
        if prev is None:
            return set()
        return {i for i in range(32) if self.regs[i] != prev.regs[i]}

    def changed_mem(self, prev: Optional["CpuState"]):
        if prev is None:
            return set()
        n = min(len(self.mem), len(prev.mem))
        return {i for i in range(n) if self.mem[i] != prev.mem[i]} | set(range(n, len(self.mem)))

    def to_text(self):
        """Mismo formato que rtl_state.txt (testbench) y py_model_state.txt (modelo)."""
        lines = [
            f"PC={self.pc:08x}",
            f"CICLOS={self.cycles}",
            f"HALT={int(self.halted)}",
            f"ERROR_IMEM={int(self.err_imem)}",
            f"ERROR_DMEM={int(self.err_dmem)}",
        ]
        lines += [f"x{i}={v:08x}" for i, v in enumerate(self.regs)]
        lines += [f"MEM[0x{i * 4:08x}]={w:08x}" for i, w in enumerate(self.mem) if w != 0]
        return "\n".join(lines) + "\n"

    def clocks_text(self):
        """Mismo formato que rtl_clocks.txt (lo escribe el testbench del pipeline)."""
        return f"CICLOS_RELOJ={self.clock_cycles}\n"

    def to_dict(self):
        return {
            "pc": self.pc, "cycles": self.cycles, "clock_cycles": self.clock_cycles,
            "halted": self.halted, "err_imem": self.err_imem, "err_dmem": self.err_dmem,
            "regs": self.regs, "mem": self.mem, "origin": self.origin, "mem_stale": self.mem_stale,
            "latches": [{"id": l.id, "name": l.name, "words": l.words,
                         "fields": {n: v for n, v, _ in l.fields()}} for l in self.latches],
        }


@dataclass
class DebugInfo:
    version: int
    caps: int
    imem_depth: int
    dmem_depth: int

    def has(self, cap):
        return bool(self.caps & cap)

    def cap_names(self):
        return [n for bit, n in CAP_NAMES.items() if self.caps & bit]


# La Debug Unit no tiene un comando de informacion: sus parametros son los del top
# (IMEM_DEPTH = DMEM_DEPTH = 256). Con otras profundidades, cambiar esta constante.
INFO_PIPELINE = DebugInfo(version=1, caps=CAP_LOAD | CAP_RUN | CAP_STEP | CAP_MEM,
                          imem_depth=256, dmem_depth=256)


# ============================================================================
# Armado de comandos y paquetes
# ============================================================================

def encode_load(words):
    frame = struct.pack("<BH", CMD_LOAD, len(words))
    return frame + b"".join(struct.pack("<I", w & 0xFFFFFFFF) for w in words)


def encode_state(state: CpuState, final: bool):
    """Paquete 10 (final=True) u 11 tal como los manda la Debug Unit (lo usa el simulador)."""
    flags = (FLAG_HALT if state.halted else 0) | (FLAG_ERR_IMEM if state.err_imem else 0) \
        | (FLAG_ERR_DMEM if state.err_dmem else 0)
    pkt = struct.pack("<BBIII", PKT_FINAL if final else PKT_STEP, flags,
                      state.pc & 0xFFFFFFFF, state.cycles & 0xFFFFFFFF, state.clock_cycles & 0xFFFFFFFF)
    pkt += struct.pack("<32I", *state.regs)
    lat = latches_to_words(state.latches)
    pkt += struct.pack(f"<{NLAT}I", *lat)
    if final:
        pkt += struct.pack("<H", len(state.mem)) + struct.pack(f"<{len(state.mem)}I", *state.mem)
    return pkt


def encode_mem(mem):
    return struct.pack("<BH", PKT_MEM, len(mem)) + struct.pack(f"<{len(mem)}I", *mem)


# ============================================================================
# Lectura de paquetes
# ============================================================================

def read_state(transport, first_byte_timeout, origin="", expect=(PKT_FINAL, PKT_STEP)):
    """Lee un paquete 10 u 11 completo desde el transporte."""
    try:
        kind = transport.read_exact(1, first_byte_timeout)[0]
    except TimeoutError:
        raise ProtocolError(f"no llego el estado en {first_byte_timeout:g} s")
    if kind not in expect:
        transport.flush_input()
        esperado = " o ".join(f"0x{k:02X}" for k in expect)
        raise ProtocolError(f"se esperaba el paquete {esperado} y llego 0x{kind:02X}")
    try:
        head = transport.read_exact(1 + 4 + 4 + 4 + 128 + 4 * NLAT, 3.0)
        flags = head[0]
        pc, ret, clk = struct.unpack("<III", head[1:13])
        regs = list(struct.unpack("<32I", head[13:141]))
        lat = latches_from_words(struct.unpack(f"<{NLAT}I", head[141:141 + 4 * NLAT]))
        mem = []
        if kind == PKT_FINAL:
            nw = struct.unpack("<H", transport.read_exact(2, 1.0))[0]
            mem = list(struct.unpack(f"<{nw}I", transport.read_exact(4 * nw, 5.0))) if nw else []
    except TimeoutError as e:
        raise ProtocolError(f"el estado llego incompleto ({e})")
    return CpuState(pc=pc, cycles=ret, clock_cycles=clk, halted=bool(flags & FLAG_HALT),
                    err_imem=bool(flags & FLAG_ERR_IMEM), err_dmem=bool(flags & FLAG_ERR_DMEM),
                    regs=regs, mem=mem, latches=lat, origin=origin)


def read_mem(transport, first_byte_timeout=2.0):
    """Lee un paquete 12 (memoria de datos). Devuelve la lista de palabras."""
    try:
        kind = transport.read_exact(1, first_byte_timeout)[0]
    except TimeoutError:
        raise ProtocolError(f"no llego la memoria de datos en {first_byte_timeout:g} s")
    if kind != PKT_MEM:
        transport.flush_input()
        raise ProtocolError(f"se esperaba el paquete 0x{PKT_MEM:02X} y llego 0x{kind:02X}")
    try:
        nw = struct.unpack("<H", transport.read_exact(2, 1.0))[0]
        return list(struct.unpack(f"<{nw}I", transport.read_exact(4 * nw, 5.0))) if nw else []
    except TimeoutError as e:
        raise ProtocolError(f"la memoria de datos llego incompleta ({e})")

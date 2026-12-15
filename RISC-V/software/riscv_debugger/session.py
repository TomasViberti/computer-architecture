"""DebugSession: la unica API que usan la CLI, la TUI y la GUI.

    s = DebugSession.open_sim()            # o DebugSession.open_serial("/dev/ttyUSB1")
    s.load(load_program("programa.s"))
    estado = s.run()                       # modo continuo
    estado = s.step()                      # modo paso a paso (un ciclo de reloj)

Agregar algo nuevo a la Debug Unit (por ejemplo, otro comando del pipeline) se hace aca y en
protocol.py; las interfaces solo llaman a estos metodos y leen los CpuState del historial.
"""
import threading
from pathlib import Path

from . import protocol as P
from .legacy import model
from .program import Program
from .sim import SimulatedDebugUnit
from .clear import build_full_clear_programs
from .transport import BYTE_DELAY, SerialTransport, SimTransport

MAX_HISTORY = 10_000


class DebugSession:
    def __init__(self, transport, log=None):
        self.transport = transport
        self.log = log or (lambda msg, level="info": None)
        self.info = P.INFO_PIPELINE     # la Debug Unit no tiene comando de informacion
        self.program = None             # ultimo Program cargado con LOAD
        self.history = []               # CpuState recibidos, el ultimo es el actual
        self._lock = threading.Lock()   # la GUI y la TUI llaman desde hilos de trabajo

    # ---------------- apertura ----------------
    @classmethod
    def open_serial(cls, port, baudrate=115200, byte_delay=BYTE_DELAY, **kw):
        return cls(SerialTransport(port, baudrate, byte_delay), **kw)

    @classmethod
    def open_sim(cls, **kw):
        return cls(SimTransport(SimulatedDebugUnit()), **kw)

    @property
    def is_sim(self):
        return isinstance(self.transport, SimTransport)

    @property
    def name(self):
        return self.transport.name

    @property
    def can_step(self):
        return self.info.has(P.CAP_STEP)

    @property
    def state(self):
        return self.history[-1] if self.history else None

    @property
    def previous(self):
        return self.history[-2] if len(self.history) > 1 else None

    def close(self):
        self.transport.close()

    # ---------------- bajo nivel ----------------
    def _expect_ok(self, what, timeout=2.0):
        try:
            r = self.transport.read_exact(1, timeout)[0]
        except TimeoutError:
            raise P.ProtocolError(f"la FPGA no respondio al {what}. Si quedo ejecutando un programa "
                                  "que no termina, baja y subi el switch de reset")
        if r != P.REPLY_OK:
            self._drain_after_error()
            if r == P.REPLY_ERR_CMD:
                raise P.Unsupported(f"la Debug Unit no conoce el comando {what}")
            raise P.ProtocolError(f"{what} rechazado: 0x{r:02X} ({P.REPLY_NAMES.get(r, 'desconocida')})")

    def _drain_after_error(self):
        if not self.is_sim:
            import time
            time.sleep(P.SILENCE_AFTER_ERROR)
        self.transport.flush_input()

    def _push(self, state):
        self.history.append(state)
        del self.history[:-MAX_HISTORY]
        return state

    # ---------------- comandos ----------------
    def probe(self):
        """La Debug Unit no tiene comando de informacion: devuelve los parametros fijos del top."""
        return self.info

    def load(self, program: Program):
        if len(program) > self.info.imem_depth:
            raise P.ProtocolError(f"el programa tiene {len(program)} palabras y la memoria de "
                                  f"programa {self.info.imem_depth}")
        with self._lock:
            self.transport.flush_input()
            self.transport.write(P.encode_load(program.words))
            pausa = getattr(self.transport, "byte_delay", 0.0) * (4 * len(program) + 3)
            self._expect_ok("LOAD", timeout=2.0 + len(program) * 0.001 + pausa)
        self.program = program
        self.log(f"LOAD: {len(program)} palabras cargadas")
        if not program.has_halt:
            self.log("el programa no tiene HALT: termina solo si el PC sale de la memoria", "warn")

    def run(self, timeout=10.0):
        """Modo continuo: desde PC = 0 hasta el HALT. Devuelve el estado final (paquete 10)."""
        with self._lock:
            self.transport.write(bytes([P.CMD_RUN]))
            self._expect_ok("RUN")
            try:
                st = P.read_state(self.transport, timeout, origin="run", expect=(P.PKT_FINAL,))
            except P.ProtocolError as e:
                raise P.ProtocolError(f"{e}. Si el programa no termina (bucle infinito), baja y "
                                      "subi el switch de reset; si es largo, usa un timeout mayor")
        self.log(f"RUN: HALT en PC=0x{st.pc:08x} despues de {st.cycles} instrucciones "
                 f"y {st.clock_cycles} ciclos de reloj")
        return self._push(st)

    def step(self, read_mem=True):
        """Modo paso a paso: un ciclo de reloj. Devuelve el estado despues de ese ciclo.

        El paquete 11 no trae la memoria de datos: con read_mem=True se la pide enseguida
        (comando MEM) para que el estado quede completo. Con read_mem=False el estado conserva la
        memoria anterior y queda marcado como mem_stale (para recorrer muchos pasos rapido; despues
        se llama a refresh_mem()).
        """
        with self._lock:
            self.transport.write(bytes([P.CMD_STEP]))
            st = P.read_state(self.transport, 2.0, origin="step", expect=(P.PKT_STEP,))
            if read_mem:
                self.transport.write(bytes([P.CMD_MEM]))
                st.mem = P.read_mem(self.transport, 3.0)
            else:
                prev = self.state
                st.mem = list(prev.mem) if prev else [0] * self.info.dmem_depth
                st.mem_stale = True
        if st.halted:
            self.log(f"STEP: el HALT llego a WB (PC=0x{st.pc:08x}, {st.cycles} instrucciones, "
                     f"{st.clock_cycles} ciclos de reloj). El proximo STEP empieza de nuevo desde PC = 0")
        return self._push(st)

    def read_data_memory(self):
        """Comando MEM: la memoria de datos completa (lista de palabras)."""
        with self._lock:
            self.transport.write(bytes([P.CMD_MEM]))
            return P.read_mem(self.transport, 3.0)

    def refresh_mem(self):
        """Lee la memoria de datos y la pone en el ultimo estado (despues de pasos con read_mem=False)."""
        mem = self.read_data_memory()
        st = self.state
        if st is not None:
            st.mem, st.mem_stale = mem, False
        return st

    def clear_state(self, timeout=10.0):
        """Pone en cero x1..x31 y toda la memoria de datos corriendo programas cortos.

        Deja cargado el ultimo programa de limpieza. Verifica con el ultimo estado recibido que
        quedo todo en cero y devuelve ese estado.
        """
        for p in build_full_clear_programs(self.info.dmem_depth):
            self.load(p)
            st = self.run(timeout)
        if any(st.regs[1:]) or any(st.mem):
            raise P.ProtocolError("la limpieza no dejo todo en cero: "
                                  f"registros {[r for r in range(1, 32) if st.regs[r]]}, "
                                  f"memoria {[hex(4 * i) for i, w in enumerate(st.mem) if w][:8]}")
        return st

    def step_n(self, n, stop_on_halt=True):
        out = []
        for k in range(n):
            out.append(self.step(read_mem=False))
            if stop_on_halt and out[-1].halted:
                break
        self.refresh_mem()
        return out

    # ---------------- solo simulador ----------------
    def sim_reset_switch(self):
        self._sim_unit().reset_switch()
        self.log("simulador: switch de reset (registros y memorias se mantienen)")

    def sim_reprogram(self):
        self._sim_unit().reprogram_fpga()
        self.history.clear()
        self.program = None
        self.log("simulador: FPGA reprogramada (todo en cero, memoria de programa en HALT)")

    def _sim_unit(self):
        if not self.is_sim:
            raise P.ProtocolError("solo disponible con el simulador")
        return self.transport.unit

    # ---------------- utilidades ----------------
    def compare_with_model(self, state=None, max_cycles=200_000):
        """Corre el modelo con el ultimo programa cargado y compara. Devuelve la lista de diferencias.

        Compara el estado final (PC, CICLOS, errores, registros y memoria) y los ciclos de reloj
        (N + 4 + L + 2R). Solo tiene sentido con un estado en el que el HALT ya llego a WB.
        """
        state = state or self.state
        if state is None or self.program is None:
            raise P.ProtocolError("hace falta un programa cargado y un estado recibido")
        if not state.halted:
            raise P.ProtocolError("el estado no es final (el HALT todavia no llego a WB): "
                                  "seguir con step hasta el HALT o usar run")
        cpu = model.Cpu(self.program.words, self.info.imem_depth, self.info.dmem_depth)
        while cpu.ciclos < max_cycles and cpu.paso():
            pass
        expected = dict(l.split("=", 1) for l in model.lineas_estado(cpu, cpu.en_halt()))
        got = dict(l.split("=", 1) for l in state.to_text().splitlines())
        if state.mem_stale:
            got = {k: v for k, v in got.items() if not k.startswith("MEM[")}
            expected = {k: v for k, v in expected.items() if not k.startswith("MEM[")}
        diffs = model.comparar(expected, got)
        if hasattr(cpu, "reloj_esperado") and state.clock_cycles != cpu.reloj_esperado():
            diffs.append(f"  CICLOS_RELOJ: modelo {cpu.reloj_esperado()}, RTL {state.clock_cycles}")
        return diffs

    @staticmethod
    def save_state(state, path):
        """Guarda el estado como rtl_state.txt y, al lado, los ciclos de reloj como rtl_clocks.txt."""
        path = Path(path)
        path.write_text(state.to_text(), encoding="utf-8", newline="\n")
        (path.parent / "rtl_clocks.txt").write_text(state.clocks_text(), encoding="utf-8", newline="\n")

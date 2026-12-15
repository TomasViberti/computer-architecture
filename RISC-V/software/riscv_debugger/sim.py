"""Debug Unit simulada: el mismo protocolo que la placa, con un pipeline ciclo a ciclo como procesador.

Sirve para usar y probar las interfaces sin la FPGA. Recibe y manda bytes igual que
debug_unit.v y el procesador es pipeline_sim.Pipeline (replica el RTL de las etapas).

Imita tambien lo que hace la placa entre programas:
  - LOAD escribe las N palabras y rellena el resto de la memoria de programa con HALT.
  - Ni LOAD ni RUN vacian los registros ni la memoria de datos.
  - Un programa que no termina deja a la Debug Unit sin contestar hasta que se "baja y sube
    el switch de reset" (reset_switch()). Reprogramar la FPGA (reprogram_fpga()) si vacia todo.
  - RUN y STEP cuentan CICLOS, CICLOS_RELOJ, errores y PC como lo hace la Debug Unit
    (ver RUN_EXEC y STEP_RUN / STEP_SETTLE en debug_unit.v).
"""
import struct

from . import protocol as P
from .pipeline_sim import HALT_WORD, Pipeline


class SimulatedDebugUnit:
    def __init__(self, imem_depth=256, dmem_depth=256, max_cycles=200_000):
        self.imem_depth, self.dmem_depth = imem_depth, dmem_depth
        self.max_cycles = max_cycles    # mas que esto se toma como "no termina nunca"
        self.out = bytearray()
        self.reprogram_fpga()

    # ---------------- acciones "fisicas" sobre la placa ----------------
    def reprogram_fpga(self):
        """Como volver a programar el bitstream: todo vuelve al estado inicial."""
        self.cpu = Pipeline(self.imem_depth, self.dmem_depth)
        self.reset_switch()

    def reset_switch(self):
        """Como bajar y subir el switch de reset: corta lo que este haciendo la Debug Unit."""
        self._pending = bytearray()
        self._busy = False              # el procesador esta en un programa que no termina
        self._session = False           # cpu_rst_reg: hay una sesion de paso a paso activa
        self.cpu.reset()
        self._clear_counters()
        self.out.clear()

    def _clear_counters(self):
        self.ret = self.clk = 0
        self.eimem = self.edmem = False
        self.halt_flag = False
        self.pc_reg = 0

    # ---------------- lado transporte ----------------
    def take(self, n):
        data = bytes(self.out[:n])
        del self.out[:n]
        return data

    def untake(self, data):
        self.out[:0] = data

    def receive(self, data):
        if self._busy:
            return                      # igual que el RTL en RUN_EXEC: no atiende comandos
        self._pending += data
        while self._pending and not self._busy:
            if not self._command():
                break                   # faltan bytes del comando actual

    # ---------------- comandos ----------------
    def _reply(self, b):
        self.out.append(b)

    def _error(self, code):
        # La Debug Unit descarta todo hasta un silencio. Aca: lo que haya llegado junto.
        self._reply(code)
        self._pending.clear()

    def _command(self):
        """Procesa un comando de _pending. Devuelve False si todavia no llego completo."""
        cmd = self._pending[0]
        if cmd == P.CMD_LOAD:
            if len(self._pending) < 3:
                return False
            n = struct.unpack("<H", self._pending[1:3])[0]
            if n == 0 or n > self.imem_depth:
                self._cancel_session()
                self._error(P.REPLY_ERR_PARAM)
                return True
            if len(self._pending) < 3 + 4 * n:
                return False
            words = struct.unpack(f"<{n}I", self._pending[3:3 + 4 * n])
            del self._pending[:3 + 4 * n]
            self._cancel_session()
            self.cpu.imem[:] = list(words) + [HALT_WORD] * (self.imem_depth - n)
            self._reply(P.REPLY_OK)
            return True

        del self._pending[:1]
        if cmd == P.CMD_RUN:
            self._cancel_session()
            self._reply(P.REPLY_OK)
            self._run()
        elif cmd == P.CMD_STEP:
            self._step()
        elif cmd == P.CMD_MEM:
            self.out += P.encode_mem(self._mem_words())
        else:
            self._error(P.REPLY_ERR_CMD)
        return True

    def _cancel_session(self):
        """LOAD y RUN dejan al procesador en reset (cancelan un paso a paso)."""
        self._session = False
        self.cpu.reset()

    def _mem_words(self):
        m = self.cpu.dmem
        return [int.from_bytes(m[i:i + 4], "little") for i in range(0, len(m), 4)]

    def _state(self, origin, final):
        cpu = self.cpu
        return P.CpuState(pc=self.pc_reg, cycles=self.ret, clock_cycles=self.clk, halted=self.halt_flag,
                          err_imem=self.eimem, err_dmem=self.edmem, regs=list(cpu.regs),
                          mem=self._mem_words() if final else [],
                          latches=P.latches_from_words(cpu.latch_words()), origin=origin)

    def _run(self):
        """RUN_START / RUN_EXEC: corre con enable = 1 hasta que el HALT llega a WB."""
        cpu = self.cpu
        cpu.reset()
        self._clear_counters()
        for _ in range(self.max_cycles):
            if cpu.wb_imem_err:
                self.eimem = True
            if cpu.wb_dmem_err:
                self.edmem = True
            if cpu.retire:
                self.ret += 1
            if cpu.halt:
                # La Debug Unit baja enable en este ciclo, pero el flanco todavia ocurre
                self.pc_reg, self.halt_flag = cpu.out_pc, True
                cpu.edge()
                self.out += P.encode_state(self._state("run", True), final=True)
                self._session = False
                cpu.reset()
                return
            self.clk += 1
            cpu.edge()
        self._busy = True               # no llega nunca al HALT: no manda el estado

    def _step(self):
        """STEP_START / STEP_GO / STEP_RUN / STEP_SETTLE: un flanco de reloj."""
        cpu = self.cpu
        if not self._session:           # sesion nueva: suelta el reset, PC = 0, contadores en cero
            cpu.reset()
            self._clear_counters()
            self._session = True
        # STEP_RUN: se cuenta lo que habia en WB antes del flanco
        if cpu.wb_imem_err:
            self.eimem = True
        if cpu.wb_dmem_err:
            self.edmem = True
        if cpu.retire:
            self.ret += 1
        if not cpu.halt:
            self.clk += 1
        cpu.edge()
        # STEP_SETTLE: PC y HALT despues del flanco
        if cpu.wb_imem_err:
            self.eimem = True
        self.pc_reg, self.halt_flag = cpu.out_pc, cpu.halt
        self.out += P.encode_state(self._state("step", False), final=False)
        if self.halt_flag:              # ultimo paso de la sesion: el procesador vuelve a reset
            self._session = False
            cpu.reset()

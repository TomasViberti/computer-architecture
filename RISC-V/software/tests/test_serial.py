"""Prueba del camino por puerto serie (SerialTransport) contra la Debug Unit simulada.

Usa un par de pseudo-terminales (solo Linux / macOS): un hilo hace de placa, lee los bytes que
manda la PC y contesta con el simulador. Comprueba que la sesion funciona igual por "UART" que
con el simulador directo. En Windows se saltea.
"""
import os
import sys
import threading
import time
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

try:
    import pty
    import serial   # noqa: F401
except ImportError:
    pty = None

from riscv_debugger import DebugSession, assemble_text            # noqa: E402
from riscv_debugger.sim import SimulatedDebugUnit                  # noqa: E402


@unittest.skipIf(pty is None, "hace falta pty y pyserial")
class SerialTests(unittest.TestCase):
    def setUp(self):
        self.master, slave = pty.openpty()
        self.slave_name = os.ttyname(slave)
        self.unit = SimulatedDebugUnit()
        self.stop = False
        self.t = threading.Thread(target=self._board, daemon=True)
        self.t.start()
        self.slave = slave

    def tearDown(self):
        self.stop = True
        self.t.join(1)
        os.close(self.master)
        os.close(self.slave)

    def _board(self):
        import select
        while not self.stop:
            r, _, _ = select.select([self.master], [], [], 0.05)
            if r:
                data = os.read(self.master, 4096)
                self.unit.receive(data)
                out = self.unit.take(len(self.unit.out))
                for i in range(0, len(out), 64):        # los bytes salen de a poco, como por la UART
                    os.write(self.master, out[i:i + 64])
                    time.sleep(0.001)

    def test_run_step_y_mem_por_serie(self):
        s = DebugSession.open_serial(self.slave_name, 115200)
        try:
            prog = assemble_text("addi x1, x0, 5\nsw x1, 0(x0)\nlw x2, 0(x0)\nadd x3, x2, x2\nhalt")
            s.load(prog)
            run = s.run(5)
            self.assertEqual((run.regs[3], run.mem[0], run.cycles, run.clock_cycles), (10, 5, 4, 9))
            self.assertEqual(s.compare_with_model(run), [])
            n = 0
            while True:
                st = s.step()
                n += 1
                if st.halted:
                    break
            self.assertEqual((n, st.regs, st.mem), (run.clock_cycles, run.regs, run.mem))
            self.assertEqual(s.read_data_memory()[0], 5)
        finally:
            s.close()


if __name__ == "__main__":
    unittest.main()

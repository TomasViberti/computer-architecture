"""Tests del software de PC. No necesitan la placa: usan el simulador (pipeline en Python).

    cd RISC-V/software
    python -m unittest discover -s tests -v

El simulador replica el RTL del pipeline y de la Debug Unit; estos tests comprueban que habla el
protocolo de debug_unit.v byte a byte y que el estado final y los ciclos de reloj coinciden con
el modelo (scripts/monocycle_model.py).
"""
import os
import struct
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from riscv_debugger import DebugSession, ProtocolError, assemble_text, load_program   # noqa: E402
from riscv_debugger import protocol as P                                              # noqa: E402
from riscv_debugger.legacy import SCRIPTS_DIR                                         # noqa: E402
from riscv_debugger.sim import SimulatedDebugUnit                                     # noqa: E402
from riscv_debugger.transport import SimTransport                                     # noqa: E402

HAZARDS = """
        addi x1, x0, 5
        addi x2, x0, 7
        add  x3, x1, x2        # forwarding EX/MEM
        sw   x3, 0(x0)
        lw   x4, 0(x0)
        add  x5, x4, x4        # load-use: 1 stall
        sb   x5, 5(x0)
        lb   x6, 5(x0)
        addi x7, x0, 3
loop:   addi x7, x7, -1
        bne  x7, x0, loop      # salto tomado dos veces
        jal  x8, fin
        addi x9, x0, 99        # no se ejecuta
fin:    lui  x10, 0x12345
        halt
"""

ERRORES = """
        addi x1, x0, 1
        lui  x2, 0x10          # direccion fuera de la memoria de datos
        sw   x1, 0(x2)
        lw   x3, 0(x2)
        jalr x0, 0(x2)         # salta fuera de la memoria de programa
"""


def sim():
    return DebugSession.open_sim()


def asm(text):
    return assemble_text(text)


class RawLink:
    """Habla con la Debug Unit simulada byte a byte, sin pasar por DebugSession."""

    def __init__(self):
        self.unit = SimulatedDebugUnit()
        self.t = SimTransport(self.unit)

    def send(self, data):
        self.t.write(bytes(data))

    def recv_all(self):
        return self.unit.take(len(self.unit.out))

    def load(self, program):
        self.send(P.encode_load(program.words))
        assert self.recv_all() == b"\x00"


class ProtocolTests(unittest.TestCase):
    def test_comandos_desconocidos_y_parametros(self):
        link = RawLink()
        link.send([0x7F])
        self.assertEqual(link.recv_all(), b"\x01")
        link.send(struct.pack("<BH", P.CMD_LOAD, 0))
        self.assertEqual(link.recv_all(), b"\x02")                 # N = 0
        link.send(struct.pack("<BH", P.CMD_LOAD, 257))
        self.assertEqual(link.recv_all(), b"\x02")                 # N mayor que la memoria

    def test_largo_de_los_paquetes(self):
        link = RawLink()
        link.load(asm("addi x1, x0, 1\nhalt"))
        link.send([P.CMD_STEP])
        self.assertEqual(len(link.recv_all()), 214)                # paquete 11, sin 00 delante
        link.send([P.CMD_MEM])
        mem = link.recv_all()
        self.assertEqual((len(mem), mem[0]), (1 + 2 + 4 * 256, P.PKT_MEM))
        link.send([P.CMD_RUN])
        out = link.recv_all()
        self.assertEqual(out[0], 0x00)                             # OK de RUN
        self.assertEqual((len(out) - 1, out[1]), (1240, P.PKT_FINAL))

    def test_campos_del_paquete_final(self):
        link = RawLink()
        link.load(asm("addi x1, x0, 9\nsw x1, 4(x0)\nhalt"))
        link.send([P.CMD_RUN])
        pkt = link.recv_all()[1:]
        flags, pc, ret, clk = struct.unpack("<BIII", pkt[1:14])
        self.assertEqual((pkt[0], flags, pc, ret, clk), (0x10, 0x01, 8, 2, 2 + 4))
        self.assertEqual(struct.unpack("<I", pkt[14 + 4:14 + 8])[0], 9)            # x1
        nw, = struct.unpack("<H", pkt[214:216])
        self.assertEqual(nw, 256)
        self.assertEqual(struct.unpack("<I", pkt[216 + 4:216 + 8])[0], 9)          # MEM[1]

    def test_load_rellena_con_halt(self):
        s = sim()
        s.load(asm("addi x1, x0, 1\naddi x2, x0, 2"))               # sin HALT
        st = s.run()
        self.assertTrue(st.halted)
        self.assertEqual((st.pc, st.cycles, st.err_imem), (8, 2, False))


class EjecucionTests(unittest.TestCase):
    def test_run_igual_al_modelo(self):
        s = sim()
        s.load(asm(HAZARDS))
        st = s.run()
        self.assertEqual(s.compare_with_model(st), [])
        self.assertEqual(st.regs[3], 12)
        self.assertEqual(st.regs[8], 0x30)                          # link del jal
        self.assertEqual(st.regs[9], 0)
        self.assertEqual(st.regs[10], 0x12345000)
        # ciclos de reloj = N + 4 + L + 2R, con L = 1 (lw -> add) y R = 3 (bne tomado 2 veces y el jal)
        self.assertEqual(st.clock_cycles, st.cycles + 4 + 1 + 2 * 3)

    def test_step_llega_al_mismo_estado_que_run(self):
        a, b = sim(), sim()
        prog = asm(HAZARDS)
        a.load(prog)
        b.load(prog)
        run = a.run()
        steps = 0
        while True:
            st = b.step()
            steps += 1
            if st.halted:
                break
        self.assertEqual(steps, run.clock_cycles)                   # 1 STEP = 1 ciclo de reloj
        for campo in ("pc", "cycles", "clock_cycles", "regs", "mem", "err_imem", "err_dmem"):
            self.assertEqual(getattr(st, campo), getattr(run, campo), campo)
        self.assertEqual(b.compare_with_model(st), [])

    def test_pipeline_vacio_al_final_de_run_y_halt_en_wb_en_el_ultimo_step(self):
        a, b = sim(), sim()
        prog = asm("addi x1, x0, 1\nhalt")
        a.load(prog)
        b.load(prog)
        run = a.run()
        valid = [dict((n, v) for n, v, _ in l.fields())["valid"] for l in run.latches[1:]]
        self.assertEqual(valid, [0, 0, 0])                          # ID/EX, EX/MEM, MEM/WB vacios
        while True:
            st = b.step()
            if st.halted:
                break
        wb = dict((n, v) for n, v, _ in st.latches[3].fields())
        self.assertEqual((wb["valid"], wb["halt"], wb["pc"]), (1, 1, 4))

    def test_sesion_de_pasos_y_sesion_nueva(self):
        s = sim()
        s.load(asm("addi x1, x0, 5\nhalt"))
        while not s.step().halted:
            pass
        first = s.step()                                            # sesion nueva: contadores en cero
        self.assertEqual((first.clock_cycles, first.cycles, first.halted), (1, 0, False))
        self.assertEqual(first.regs[1], 5)                          # los registros no se vaciaron

    def test_run_y_load_cancelan_el_paso_a_paso(self):
        s = sim()
        prog = asm("addi x1, x0, 5\nhalt")
        s.load(prog)
        s.step()
        s.step()
        run = s.run()                                               # RUN en medio de una sesion
        self.assertEqual((run.cycles, run.clock_cycles), (1, 5))
        s.step()
        s.load(prog)                                                # LOAD en medio de una sesion
        self.assertEqual(s.step().clock_cycles, 1)

    def test_memoria_de_datos_entre_pasos(self):
        s = sim()
        s.load(asm("addi x1, x0, 7\nsw x1, 8(x0)\nhalt"))
        vistos = [s.step().mem[2] for _ in range(6)]
        self.assertEqual(vistos[:4], [0, 0, 0, 0])
        self.assertEqual(vistos[5], 7)                              # la escritura ocurre en MEM
        self.assertEqual(s.read_data_memory()[2], 7)

    def test_pasos_sin_leer_memoria(self):
        s = sim()
        s.load(asm("addi x1, x0, 7\nsw x1, 8(x0)\nhalt"))
        sts = s.step_n(20)
        self.assertTrue(sts[0].mem_stale)
        self.assertFalse(s.state.mem_stale)                         # el ultimo se actualiza con MEM
        self.assertEqual(s.state.mem[2], 7)

    def test_errores(self):
        s = sim()
        s.load(asm(ERRORES))
        st = s.run()
        self.assertEqual((st.err_dmem, st.err_imem, st.halted), (True, True, True))
        self.assertEqual(s.compare_with_model(st), [])

    def test_registros_y_memoria_persisten_entre_programas(self):
        s = sim()
        s.load(asm("addi x1, x0, 5\nsw x1, 0(x0)\nhalt"))
        s.run()
        s.load(asm("addi x2, x1, 1\nhalt"))                         # lee x1 del programa anterior
        st = s.run()
        self.assertEqual((st.regs[1], st.regs[2], st.mem[0]), (5, 6, 5))
        s.sim_reprogram()                                            # "reprogramar la FPGA": todo en cero
        s.load(asm("addi x2, x1, 1\nhalt"))
        self.assertEqual(s.run().regs[2], 1)

    def test_programa_que_no_termina(self):
        s = sim()
        s.load(asm("loop: jal x0, loop"))
        with self.assertRaises(ProtocolError):
            s.run(timeout=0.3)
        s.sim_reset_switch()                                         # switch de reset
        s.load(asm("halt"))
        self.assertTrue(s.run().halted)


class LatchesTests(unittest.TestCase):
    def test_etapas_despues_de_cada_paso(self):
        s = sim()
        s.load(asm("addi x1, x0, 5\nadd x2, x1, x1\nhalt"))

        def f(st, i):
            return dict((n, v) for n, v, _ in st.latches[i].fields())

        st = s.step()
        self.assertEqual((f(st, 0)["valid"], f(st, 0)["pc"], f(st, 0)["pc_busqueda"]), (1, 0, 4))
        st = s.step()
        self.assertEqual((f(st, 1)["valid"], f(st, 1)["pc"], f(st, 1)["rd"]), (1, 0, 1))
        st = s.step()                                                # add en ID/EX con addi en EX/MEM
        self.assertEqual((f(st, 1)["pc"], f(st, 1)["rd"], f(st, 2)["pc"], f(st, 2)["resultado"]), (4, 2, 0, 5))
        st = s.step()
        self.assertEqual((f(st, 3)["pc"], f(st, 3)["resultado"], f(st, 3)["reg_write"]), (0, 5, 1))


class AleatoriosTests(unittest.TestCase):
    """Programas aleatorios (scripts/gen_program_rand.py): estado y ciclos igual que el modelo."""

    def test_aleatorios(self):
        gen = SCRIPTS_DIR / "gen_program_rand.py"
        if not gen.exists():
            self.skipTest("no esta scripts/gen_program_rand.py")
        for seed in range(1, 31):
            with tempfile.TemporaryDirectory() as d:
                out = os.path.join(d, "machine_code.txt")
                r = subprocess.run([sys.executable, str(gen), "-s", str(seed), "-o", out],
                                   capture_output=True, text=True)
                if r.returncode:
                    self.skipTest(f"gen_program_rand.py no corrio con -s {seed} -o ...: {r.stderr[-150:]}")
                prog = load_program(out)
            s = sim()
            s.load(prog)
            st = s.run(timeout=10)
            self.assertEqual(s.compare_with_model(st), [], f"semilla {seed}")


class SalidaTests(unittest.TestCase):
    def test_save_state_escribe_estado_y_ciclos(self):
        s = sim()
        s.load(asm("addi x1, x0, 5\nhalt"))
        st = s.run()
        with tempfile.TemporaryDirectory() as d:
            DebugSession.save_state(st, os.path.join(d, "rtl_state.txt"))
            self.assertIn("x1=00000005", Path(d, "rtl_state.txt").read_text())
            self.assertEqual(Path(d, "rtl_clocks.txt").read_text(), f"CICLOS_RELOJ={st.clock_cycles}\n")

    def test_ensamblado_igual_al_script(self):
        mc = SCRIPTS_DIR / "machine_code.txt"
        prog = SCRIPTS_DIR / "program.txt"
        if not (mc.exists() and prog.exists()):
            self.skipTest("no estan scripts/program.txt y scripts/machine_code.txt")
        self.assertEqual(load_program(prog).words, load_program(mc).words)


if __name__ == "__main__":
    unittest.main()

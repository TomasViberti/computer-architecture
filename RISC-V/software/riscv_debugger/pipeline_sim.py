"""Pipeline de 5 etapas ciclo a ciclo: replica el RTL (pipeline.v y sus etapas).

Lo usa el simulador (sim.py) para contestar STEP y MEM con los mismos latches que la placa.
Cada metodo edge() es un flanco de clock con i_enable = 1. El reset (reset()) deja el
pipeline como lo deja i_rst_n = 0: los registros del procesador y la memoria de datos no se tocan.
"""
from dataclasses import dataclass

MASK = 0xFFFFFFFF
HALT_WORD = 0x0000000B
NOP = 0x00000013

# alu_ctrl (alu.v)
A_ADD, A_SLL, A_SLT, A_SLTU, A_XOR, A_SRL, A_OR, A_AND = range(8)
A_SUB, A_SRA, A_PASS_B = 0b1000, 0b1101, 0b1111

JUMP_NONE, JUMP_JAL, JUMP_JALR = 0, 1, 2
MTR_ALU, MTR_MEM, MTR_PC4 = 0, 1, 2


def _sext(v, bits):
    v &= (1 << bits) - 1
    return v - (1 << bits) if v >> (bits - 1) else v


@dataclass
class IfId:
    pc: int = 0
    pc4: int = 0
    instr: int = NOP
    valid: int = 0
    imem_err: int = 0


@dataclass
class IdEx:
    pc: int = 0
    pc4: int = 0
    rs1_data: int = 0
    rs2_data: int = 0
    imm: int = 0
    rs1: int = 0
    rs2: int = 0
    rd: int = 0
    funct3: int = 0
    valid: int = 0
    imem_err: int = 0
    reg_write: int = 0
    alu_src: int = 0
    alu_ctrl: int = 0
    mem_read: int = 0
    mem_write: int = 0
    mem_to_reg: int = 0
    branch: int = 0
    jump: int = 0
    halt: int = 0


@dataclass
class ExMem:
    result: int = 0
    store_data: int = 0
    pc: int = 0
    rd: int = 0
    funct3: int = 0
    valid: int = 0
    imem_err: int = 0
    reg_write: int = 0
    mem_read: int = 0
    mem_write: int = 0
    mem_to_reg: int = 0
    halt: int = 0


@dataclass
class MemWb:
    result: int = 0
    mem_data: int = 0
    pc: int = 0
    rd: int = 0
    valid: int = 0
    imem_err: int = 0
    dmem_err: int = 0
    reg_write: int = 0
    mem_to_reg: int = 0
    halt: int = 0


def decode(instr):
    """control_unit + alu_control + imm_gen. Devuelve un dict con lo que ID manda a ID/EX."""
    op = instr & 0x7F
    f3 = (instr >> 12) & 7
    f7_5 = (instr >> 30) & 1
    c = dict(reg_write=0, alu_src=0, alu_op="add", mem_read=0, mem_write=0, mem_to_reg=MTR_ALU,
             branch=0, jump=JUMP_NONE, halt=0)
    if op == 0x33:
        c.update(reg_write=1, alu_op="R")
    elif op == 0x13:
        c.update(reg_write=1, alu_src=1, alu_op="I")
    elif op == 0x03:
        c.update(reg_write=1, alu_src=1, mem_read=1, mem_to_reg=MTR_MEM)
    elif op == 0x23:
        c.update(alu_src=1, mem_write=1)
    elif op == 0x63:
        c.update(alu_op="sub", branch=1)
    elif op == 0x37:
        c.update(reg_write=1, alu_src=1, alu_op="pass")
    elif op == 0x6F:
        c.update(reg_write=1, mem_to_reg=MTR_PC4, jump=JUMP_JAL)
    elif op == 0x67:
        c.update(reg_write=1, alu_src=1, mem_to_reg=MTR_PC4, jump=JUMP_JALR)
    elif op == 0x0B:
        c.update(halt=1)
    # Instruccion ilegal: se ignora (nop), todas las señales de control en 0 (control_unit.v)
    f7 = instr >> 25
    if op == 0x33:
        legal = f7 == 0 or (f7 == 0x20 and f3 in (0, 5))
    elif op == 0x13:
        legal = (f7 == 0) if f3 == 1 else ((f7 in (0, 0x20)) if f3 == 5 else True)
    elif op == 0x03:
        legal = f3 in (0, 1, 2, 4, 5)
    elif op == 0x23:
        legal = f3 in (0, 1, 2)
    elif op == 0x63:
        legal = f3 in (0, 1)
    elif op == 0x67:
        legal = f3 == 0
    else:
        legal = op in (0x37, 0x6F, 0x0B)
    if not legal:
        c = dict(reg_write=0, alu_src=0, alu_op="add", mem_read=0, mem_write=0, mem_to_reg=MTR_ALU,
                 branch=0, jump=JUMP_NONE, halt=0)
    a = c.pop("alu_op")
    if a == "R":
        c["alu_ctrl"] = (f7_5 << 3) | f3
    elif a == "I":
        c["alu_ctrl"] = ((f7_5 << 3) | f3) if f3 == 5 else f3
    elif a == "sub":
        c["alu_ctrl"] = A_SUB
    elif a == "pass":
        c["alu_ctrl"] = A_PASS_B
    else:
        c["alu_ctrl"] = A_ADD
    # imm_gen
    if op in (0x03, 0x13, 0x67):
        imm = _sext(instr >> 20, 12)
    elif op == 0x23:
        imm = _sext(((instr >> 25) << 5) | ((instr >> 7) & 0x1F), 12)
    elif op == 0x63:
        imm = _sext((((instr >> 31) & 1) << 12) | (((instr >> 7) & 1) << 11)
                    | (((instr >> 25) & 0x3F) << 5) | (((instr >> 8) & 0xF) << 1), 13)
    elif op == 0x37:
        imm = instr & 0xFFFFF000
    elif op == 0x6F:
        imm = _sext((((instr >> 31) & 1) << 20) | (((instr >> 12) & 0xFF) << 12)
                    | (((instr >> 20) & 1) << 11) | (((instr >> 21) & 0x3FF) << 1), 21)
    else:
        imm = 0
    c["imm"] = imm & MASK
    # que registros lee (hazard_unit)
    alu_r, alu_i = c["reg_write"] and op == 0x33, c["reg_write"] and op == 0x13
    c["uses_rs1"] = int(alu_r or alu_i or c["mem_read"] or c["mem_write"] or c["branch"]
                        or c["jump"] == JUMP_JALR)
    c["uses_rs2"] = int(alu_r or c["mem_write"] or c["branch"])
    return c


def alu(ctrl, a, b):
    sh = b & 31
    if ctrl == A_ADD:
        return (a + b) & MASK
    if ctrl == A_SUB:
        return (a - b) & MASK
    if ctrl == A_AND:
        return a & b
    if ctrl == A_OR:
        return a | b
    if ctrl == A_XOR:
        return a ^ b
    if ctrl == A_SLL:
        return (a << sh) & MASK
    if ctrl == A_SRL:
        return a >> sh
    if ctrl == A_SRA:
        return (_sext(a, 32) >> sh) & MASK
    if ctrl == A_SLT:
        return int(_sext(a, 32) < _sext(b, 32))
    if ctrl == A_SLTU:
        return int(a < b)
    if ctrl == A_PASS_B:
        return b
    return 0


class Pipeline:
    def __init__(self, imem_depth=256, dmem_depth=256):
        self.imem_depth, self.dmem_depth = imem_depth, dmem_depth
        self.ibits, self.dbits = imem_depth.bit_length() - 1, dmem_depth.bit_length() - 1
        self.imem = [HALT_WORD] * imem_depth
        self.dmem = bytearray(4 * dmem_depth)
        self.regs = [0] * 32
        self.reset()

    # ------------------------------------------------------------------ reset
    def reset(self):
        """i_rst_n = 0: PC y latches a sus valores iniciales. Registros y memorias no se tocan."""
        self.pc = 0
        self.ifid, self.idex, self.exmem, self.memwb = IfId(), IdEx(), ExMem(), MemWb()
        self.halt_seen = False
        self.wb_halted = False
        self.halt_pc = 0

    # ------------------------------------------------------------------ memoria de datos
    def _dread(self, addr, f3, rd_en):
        """data_mem: lectura combinacional. Devuelve (dato, error)."""
        in_range = (addr >> (self.dbits + 2)) == 0
        err = int(bool(rd_en) and not in_range)
        if not (rd_en and in_range):
            return 0, err
        base = (addr >> 2) << 2
        w = int.from_bytes(self.dmem[base:base + 4], "little")
        off = addr & 3
        byte = (w >> (8 * off)) & 0xFF
        half = (w >> 16) & 0xFFFF if off & 2 else w & 0xFFFF
        if f3 == 0:
            return _sext(byte, 8) & MASK, 0
        if f3 == 1:
            return _sext(half, 16) & MASK, 0
        if f3 == 2:
            return w, 0
        if f3 == 4:
            return byte, 0
        if f3 == 5:
            return half, 0
        return 0, 0

    def _dwrite(self, addr, f3, data):
        if (addr >> (self.dbits + 2)) != 0:
            return
        base, off, size = (addr >> 2) << 2, addr & 3, f3 & 3
        if size == 0:
            self.dmem[base + off] = data & 0xFF
        elif size == 1:
            o = 2 if off & 2 else 0
            self.dmem[base + o:base + o + 2] = (data & 0xFFFF).to_bytes(2, "little")
        elif size == 2:
            self.dmem[base:base + 4] = (data & MASK).to_bytes(4, "little")

    # ------------------------------------------------------------------ salidas combinacionales
    def _imem_fetch(self):
        if (self.pc >> (self.ibits + 2)) != 0:
            return HALT_WORD, 1
        return self.imem[(self.pc >> 2) & (self.imem_depth - 1)], 0

    @property
    def wb_data(self):
        m = self.memwb
        return m.mem_data if m.mem_to_reg else m.result

    @property
    def halt(self):
        """o_halt: el HALT esta en MEM/WB (o ya paso)."""
        return bool((self.memwb.valid and self.memwb.halt) or self.wb_halted)

    @property
    def out_pc(self):
        """PC de la instruccion en WB; ya detenido, el PC del HALT."""
        return self.halt_pc if self.wb_halted else self.memwb.pc

    @property
    def retire(self):
        """o_wb_retire (con i_enable = 1)."""
        return bool(self.memwb.valid and not self.memwb.halt)

    @property
    def wb_imem_err(self):
        return bool(self.memwb.valid and self.memwb.imem_err)

    @property
    def wb_dmem_err(self):
        return bool(self.memwb.valid and self.memwb.dmem_err)

    # ------------------------------------------------------------------ un flanco de clock
    def edge(self):
        ifid, idex, exmem, memwb = self.ifid, self.idex, self.exmem, self.memwb

        # ---- WB
        wb_rw, wb_rd, wb_data = memwb.reg_write, memwb.rd, self.wb_data
        halt_now = bool(memwb.valid and memwb.halt)

        # ---- ID (lectura con write-through)
        d = decode(ifid.instr)
        rs1, rs2, rd = (ifid.instr >> 15) & 31, (ifid.instr >> 20) & 31, (ifid.instr >> 7) & 31
        f3 = (ifid.instr >> 12) & 7
        we = bool(wb_rw and wb_rd != 0)

        def rd_reg(r):
            if r == 0:
                return 0
            return wb_data if (we and wb_rd == r) else self.regs[r]

        rs1_data, rs2_data = rd_reg(rs1), rd_reg(rs2)
        id_halt = bool(ifid.valid and d["halt"])

        # ---- forwarding y EX
        exw = bool(exmem.reg_write and exmem.rd != 0)
        mww = bool(memwb.reg_write and memwb.rd != 0)

        def fwd(r):
            if exw and exmem.rd == r:
                return exmem.result
            if mww and memwb.rd == r:
                return wb_data
            return None

        fa, fb = fwd(idex.rs1), fwd(idex.rs2)
        op_a = idex.rs1_data if fa is None else fa
        op_b = idex.rs2_data if fb is None else fb
        alu_b = idex.imm if idex.alu_src else op_b
        alu_res = alu(idex.alu_ctrl, op_a, alu_b)
        eq = op_a == op_b
        take = bool(idex.branch and ((not eq) if (idex.funct3 & 1) else eq))
        redirect = take or idex.jump != JUMP_NONE
        pc_target = (idex.pc + idex.imm) & MASK
        redirect_pc = (alu_res & ~1 & MASK) if idex.jump == JUMP_JALR else pc_target
        result = idex.pc4 if idex.mem_to_reg == MTR_PC4 else alu_res

        # ---- MEM (lectura antes del flanco, la escritura va con el flanco)
        # o_addr_error = (memread | memwrite) & ~in_range; la lectura solo devuelve dato con memread
        mem_data, _ = self._dread(exmem.result, exmem.funct3, exmem.mem_read)
        mem_err = int((exmem.mem_read or exmem.mem_write) and (exmem.result >> (self.dbits + 2)) != 0)

        # ---- hazard_unit
        load_use = bool(idex.mem_read and idex.rd != 0 and
                        ((d["uses_rs1"] and idex.rd == rs1) or (d["uses_rs2"] and idex.rd == rs2)))
        halt_hold = bool((id_halt and not redirect) or self.halt_seen)
        if_stall = load_use or halt_hold
        if_flush = redirect or halt_hold
        id_bubble, id_flush = load_use, redirect

        # ---- IF
        instr, imem_err = self._imem_fetch()
        pc_next = redirect_pc if redirect else (self.pc + 4) & MASK
        pc_en = redirect or not if_stall

        # =============== flanco: todos los registros se actualizan a la vez ===============
        if wb_rw and wb_rd != 0:
            self.regs[wb_rd] = wb_data
        if exmem.mem_write:
            self._dwrite(exmem.result, exmem.funct3, exmem.store_data)

        new_memwb = MemWb(result=exmem.result, mem_data=mem_data, pc=exmem.pc, rd=exmem.rd,
                          valid=exmem.valid, imem_err=exmem.imem_err, dmem_err=mem_err,
                          reg_write=exmem.reg_write, mem_to_reg=exmem.mem_to_reg, halt=exmem.halt)
        new_exmem = ExMem(result=result, store_data=op_b, pc=idex.pc, rd=idex.rd, funct3=idex.funct3,
                          valid=idex.valid, imem_err=idex.imem_err, reg_write=idex.reg_write,
                          mem_read=idex.mem_read, mem_write=idex.mem_write,
                          mem_to_reg=int(idex.mem_to_reg == MTR_MEM), halt=idex.halt)
        if id_flush or id_bubble:
            new_idex = IdEx()
        else:
            new_idex = IdEx(pc=ifid.pc, pc4=ifid.pc4, rs1_data=rs1_data, rs2_data=rs2_data,
                            imm=d["imm"], rs1=rs1, rs2=rs2, rd=rd, funct3=f3, valid=ifid.valid,
                            imem_err=ifid.imem_err, reg_write=d["reg_write"], alu_src=d["alu_src"],
                            alu_ctrl=d["alu_ctrl"], mem_read=d["mem_read"], mem_write=d["mem_write"],
                            mem_to_reg=d["mem_to_reg"], branch=d["branch"], jump=d["jump"],
                            halt=int(id_halt))
        if if_flush:
            new_ifid = IfId()
        elif not if_stall:
            new_ifid = IfId(pc=self.pc, pc4=(self.pc + 4) & MASK, instr=instr, valid=1, imem_err=imem_err)
        else:
            new_ifid = ifid

        if id_halt and not redirect:
            self.halt_seen = True
        if halt_now and not self.wb_halted:
            self.wb_halted, self.halt_pc = True, memwb.pc
        if pc_en:
            self.pc = pc_next
        self.ifid, self.idex, self.exmem, self.memwb = new_ifid, new_idex, new_exmem, new_memwb

    # ------------------------------------------------------------------ latches (pipeline.v)
    def latch_words(self):
        """Las 18 palabras que lee la Debug Unit: IF/ID 4, ID/EX 6, EX/MEM 4, MEM/WB 4."""
        f, i, e, m = self.ifid, self.idex, self.exmem, self.memwb
        w = [f.pc, f.instr, (f.imem_err << 1) | f.valid, self.pc,
             i.pc, i.rs1_data, i.rs2_data, i.imm,
             (i.funct3 << 15) | (i.rd << 10) | (i.rs2 << 5) | i.rs1,
             (i.imem_err << 15) | (i.valid << 14) | (i.halt << 13) | (i.jump << 11) | (i.branch << 10)
             | (i.mem_to_reg << 8) | (i.mem_write << 7) | (i.mem_read << 6) | (i.alu_ctrl << 2)
             | (i.alu_src << 1) | i.reg_write,
             e.result, e.store_data, e.pc,
             (e.halt << 14) | (e.mem_to_reg << 13) | (e.mem_write << 12) | (e.mem_read << 11)
             | (e.reg_write << 10) | (e.imem_err << 9) | (e.valid << 8) | (e.funct3 << 5) | e.rd,
             m.result, m.mem_data, m.pc,
             (m.halt << 10) | (m.mem_to_reg << 9) | (m.reg_write << 8) | (m.dmem_err << 7)
             | (m.imem_err << 6) | (m.valid << 5) | m.rd]
        return [x & MASK for x in w]

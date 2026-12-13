#!/usr/bin/env python3
"""Generador de programas RV32I aleatorios para probar el pipeline.

Escribe machine_code.txt (lineas prog[n] = 32'h...;, con el desensamblado en el comentario).
La misma semilla produce siempre el mismo programa.

Uso:
    python gen_random.py                 # semilla al azar (se imprime)
    python gen_random.py -s 1234         # reproduce el programa de la semilla 1234
    python gen_random.py -o outputs/machine_code.txt --errores no

Los programas siempre terminan: los saltos hacia adelante son fijos y los bucles tienen un
contador acotado en un registro reservado. Los candidatos se validan con el modelo (si se lo
encuentra) y se descartan si tardan demasiado.
"""
import argparse
import importlib.util
import os
import random
import sys

HALT = 0x0000000B
POOL = [1, 2, 3, 4, 5, 6]            # registros "calientes": casi todas las instrucciones los usan
EXTRA = [7, 8, 9, 10, 11, 12, 13, 14, 15]
R_OOR, R_BA, R_BB = 27, 28, 29       # base fuera de rango, base region A (0x40), base region B (0x100)
R_PTR, R_TMP, R_LINK2, R_LINK = 24, 25, 30, 31
SLOT_BASE = 0x200                    # contadores de bucle en memoria (direccionados desde x0)

OPS_R = [("add", 0, 0x00, 6), ("sub", 0, 0x20, 5), ("sll", 1, 0, 2), ("slt", 2, 0, 3),
         ("sltu", 3, 0, 2), ("xor", 4, 0, 4), ("srl", 5, 0, 2), ("sra", 5, 0x20, 2),
         ("or", 6, 0, 4), ("and", 7, 0, 4)]
OPS_I = [("addi", 0, 10), ("slti", 2, 2), ("sltiu", 3, 2), ("xori", 4, 3), ("ori", 6, 3), ("andi", 7, 3)]
OPS_SH = [("slli", 1, 0), ("srli", 5, 0), ("srai", 5, 0x20)]
LOADS = [("lb", 0, 1, 2), ("lh", 1, 2, 2), ("lw", 2, 4, 6), ("lbu", 4, 1, 2), ("lhu", 5, 2, 2)]
STORES = [("sb", 0, 1, 2), ("sh", 1, 2, 2), ("sw", 2, 4, 6)]


class It:
    """Una palabra del programa: codigo, texto y (si es un call) la funcion a la que salta."""
    __slots__ = ("w", "t", "fix", "nota")

    def __init__(self, w, t, fix=None, nota=""):
        self.w, self.t, self.fix, self.nota = w & 0xFFFFFFFF, t, fix, nota


# ---------------------------------------------------------------- codificacion
def enc_r(n, f3, f7, rd, a, b):
    return It((f7 << 25) | (b << 20) | (a << 15) | (f3 << 12) | (rd << 7) | 0x33, f"{n} x{rd}, x{a}, x{b}")


def enc_i(n, f3, rd, a, imm):
    return It(((imm & 0xFFF) << 20) | (a << 15) | (f3 << 12) | (rd << 7) | 0x13, f"{n} x{rd}, x{a}, {imm}")


def enc_sh(n, f3, f7, rd, a, sh):
    return It((f7 << 25) | (sh << 20) | (a << 15) | (f3 << 12) | (rd << 7) | 0x13, f"{n} x{rd}, x{a}, {sh}")


def enc_ld(n, f3, rd, a, imm):
    return It(((imm & 0xFFF) << 20) | (a << 15) | (f3 << 12) | (rd << 7) | 0x03, f"{n} x{rd}, {imm}(x{a})")


def enc_st(n, f3, b, a, imm):
    i = imm & 0xFFF
    return It(((i >> 5) << 25) | (b << 20) | (a << 15) | (f3 << 12) | ((i & 0x1F) << 7) | 0x23,
              f"{n} x{b}, {imm}(x{a})")


def enc_b(n, f3, a, b, off):
    assert off % 2 == 0 and -4096 <= off < 4096, off
    o = off & 0x1FFF
    w = (((o >> 12) & 1) << 31) | (((o >> 5) & 0x3F) << 25) | (b << 20) | (a << 15) | (f3 << 12) \
        | (((o >> 1) & 0xF) << 8) | (((o >> 11) & 1) << 7) | 0x63
    return It(w, f"{n} x{a}, x{b}, {off:+d}")


def enc_lui(rd, imm20):
    return It(((imm20 & 0xFFFFF) << 12) | (rd << 7) | 0x37, f"lui x{rd}, {imm20 & 0xFFFFF:#x}")


def enc_jal(rd, off):
    assert off % 2 == 0 and -(1 << 20) <= off < (1 << 20), off
    o = off & 0x1FFFFF
    w = (((o >> 20) & 1) << 31) | (((o >> 1) & 0x3FF) << 21) | (((o >> 11) & 1) << 20) \
        | (((o >> 12) & 0xFF) << 12) | (rd << 7) | 0x6F
    return It(w, f"jal x{rd}, {off:+d}")


def enc_jalr(rd, a, imm):
    return It(((imm & 0xFFF) << 20) | (a << 15) | (rd << 7) | 0x67, f"jalr x{rd}, {imm}(x{a})")


def es_legal(w):
    """Copia local de la regla del diseno (solo para comprobar que los 'ilegales' lo son)."""
    op, f3, f7 = w & 0x7F, (w >> 12) & 7, w >> 25
    if op == 0x33:
        return f7 == 0 or (f7 == 0x20 and f3 in (0, 5))
    if op == 0x13:
        return True if f3 not in (1, 5) else (f7 == 0 if f3 == 1 else f7 in (0, 0x20))
    if op == 0x03:
        return f3 in (0, 1, 2, 4, 5)
    if op == 0x23:
        return f3 in (0, 1, 2)
    if op == 0x63:
        return f3 in (0, 1)
    if op == 0x67:
        return f3 == 0
    return op in (0x37, 0x6F, 0x0B)


# ---------------------------------------------------------------- generador
class Gen:
    def __init__(self, rng, errores, ilegales, indirectos, dmem_words):
        self.r, self.err, self.ill, self.ind = rng, errores, ilegales, indirectos
        self.hist = []                 # ultimos registros escritos (para crear dependencias)
        self.depth = 0                 # anidamiento de estructuras de control
        self.ld = 0                    # anidamiento de bucles
        self.ctr0 = 20                 # primer registro contador (x20/x21 en main, x22/x23 en funciones)
        self.in_func = False
        self.nfun = 0
        self.slot = 0
        self.oor = 4 * dmem_words      # primera direccion fuera de rango

    # ---- elecciones de registros
    def wchoice(self, opts):
        tot = sum(o[-1] for o in opts)
        x = self.r.random() * tot
        for o in opts:
            x -= o[-1]
            if x < 0:
                return o
        return opts[-1]

    def dst(self):
        p = self.r.random()
        if p < 0.85:
            return self.r.choice(POOL)
        return self.r.choice(EXTRA) if p < 0.95 else 0

    def dst_nz(self):
        return self.r.choice(POOL) if self.r.random() < 0.8 else self.r.choice(EXTRA)

    def note(self, rd):
        if rd:
            self.hist = (self.hist + [rd])[-4:]

    def src(self):
        p, h = self.r.random(), self.hist
        if p < 0.30 and len(h) >= 1:
            return h[-1]
        if p < 0.48 and len(h) >= 2:
            return h[-2]
        if p < 0.58 and len(h) >= 3:
            return h[-3]
        if p > 0.96:
            return 0
        return self.r.choice(POOL) if self.r.random() < 0.85 else self.r.choice(EXTRA)

    def imm12(self):
        p = self.r.random()
        if p < 0.60:
            return self.r.randint(-8, 8)
        if p < 0.80:
            return self.r.choice([-1, 1, 0xFF, 0x7FF, -2048, 0x55, -256, 31, 64])
        return self.r.randint(-2048, 2047)

    # ---- instrucciones sueltas
    def u_alu(self):
        rd, a, k = self.dst(), self.src(), self.r.random()
        if k < 0.45:
            n, f3, f7, _ = self.wchoice(OPS_R)
            it = enc_r(n, f3, f7, rd, a, self.src())
        elif k < 0.82:
            n, f3, _ = self.wchoice(OPS_I)
            it = enc_i(n, f3, rd, a, self.imm12())
        elif k < 0.94:
            n, f3, f7 = self.r.choice(OPS_SH)
            it = enc_sh(n, f3, f7, rd, a, self.r.randint(0, 31))
        else:
            it = enc_lui(rd, self.r.randint(0, 0xFFFFF) if self.r.random() < 0.5 else self.r.randint(0, 15))
        self.note(rd)
        return [it]

    def off_for(self, size):
        o = self.r.randint(0, 63)
        if self.r.random() < 0.92:
            o -= o % size
        return o

    def u_mem(self):
        base = self.r.choice([R_BA, R_BA, R_BB])
        if self.r.random() < 0.5:
            n, f3, sz, _ = self.wchoice(LOADS)
            rd = self.dst()
            it = enc_ld(n, f3, rd, base, self.off_for(sz))
            self.note(rd)
        else:
            n, f3, sz, _ = self.wchoice(STORES)
            it = enc_st(n, f3, self.src(), base, self.off_for(sz))
        return [it]

    def u_stld(self):
        """Store seguido de load a la misma palabra (tamanos distintos)."""
        base, off = self.r.choice([R_BA, R_BB]), 4 * self.r.randint(0, 15)
        n, f3, _, _ = self.wchoice(STORES)
        out = [enc_st(n, f3, self.src(), base, off)]
        if self.r.random() < 0.3:
            out += self.u_alu()
        ln, lf3, lsz, _ = self.wchoice(LOADS)
        rd = self.dst()
        out.append(enc_ld(ln, lf3, rd, base, off + (self.r.randint(0, 3) // lsz) * lsz))
        self.note(rd)
        return out

    def u_idx(self):
        """Acceso indexado: andi t, x, mascara ; add t, t, base ; load/store 0(t)."""
        t, base = self.dst_nz(), self.r.choice([R_BA, R_BB])
        mask = 0x3C if self.r.random() < 0.85 else 0x3F
        out = [enc_i("andi", 7, t, self.src(), mask), enc_r("add", 0, 0, t, t, base)]
        self.note(t)
        if self.r.random() < 0.5:
            n, f3, _, _ = self.wchoice(LOADS)
            rd = self.dst()
            out.append(enc_ld(n, f3, rd, t, 0))
            self.note(rd)
        else:
            n, f3, _, _ = self.wchoice(STORES)
            out.append(enc_st(n, f3, self.src(), t, 0))
        return out

    def u_oor(self):
        """Acceso a dmem fuera de rango (ERROR_DMEM): solo en programas con modo de errores."""
        off = 4 * self.r.randint(0, 15)
        if self.r.random() < 0.5:
            rd = self.dst()
            it = enc_ld("lw", 2, rd, R_OOR, off)
            self.note(rd)
        else:
            it = enc_st("sw", 2, self.src(), R_OOR, off)
        return [it]

    def illegal_word(self):
        r = self.r
        rd, a, b = r.randint(0, 31), r.randint(0, 31), r.randint(0, 31)
        k = r.randrange(9)
        if k == 0:
            w = (r.randint(0, 0xFFFFF) << 12) | (rd << 7) | 0x17                       # auipc
        elif k == 1:
            w = r.choice([0x00000073, 0x00100073, 0x0FF0000F])                          # ecall / ebreak / fence
        elif k == 2:
            w = (r.randint(0, 127) << 25) | (b << 20) | (a << 15) | (r.choice([4, 5, 6, 7]) << 12) | (rd << 7) | 0x63  # blt..bgeu
        elif k == 3:
            w = (r.randint(0, 2047) << 20) | (a << 15) | (r.choice([3, 6, 7]) << 12) | (rd << 7) | 0x03               # load invalido
        elif k == 4:
            w = (r.randint(0, 127) << 25) | (b << 20) | (a << 15) | (r.choice([3, 4, 5, 6, 7]) << 12) | (rd << 7) | 0x23
        elif k == 5:
            w = (0x01 << 25) | (b << 20) | (a << 15) | (r.randint(0, 7) << 12) | (rd << 7) | 0x33   # extension M (mul...)
        elif k == 6:
            w = (r.choice([0x02, 0x10, 0x30]) << 25) | (b << 20) | (a << 15) | (r.choice([0, 5]) << 12) | (rd << 7) | 0x33
        elif k == 7:
            w = (r.choice([1, 0x20, 0x41]) << 25) | (b << 20) | (a << 15) | (1 << 12) | (rd << 7) | 0x13  # slli con funct7 raro
        else:
            w = (r.randint(0, 2047) << 20) | (a << 15) | (r.choice([1, 2, 7]) << 12) | (rd << 7) | 0x67   # jalr con funct3
        assert not es_legal(w), hex(w)
        return It(w, f".word {w:#010x}", nota="ilegal")

    def u_ill(self):
        return [self.illegal_word()]

    def poison(self):
        """Instruccion de camino erroneo: nunca se ejecuta, solo debe entrar al pipeline y descartarse."""
        saved = list(self.hist)
        k = self.wchoice([("halt", 3), ("ill", 3), ("st", 3), ("alu", 3), ("ld", 2), ("oorl", 2), ("oors", 2), ("jmp", 2)])[0]
        if k == "halt":
            it = It(HALT, "halt")
        elif k == "ill":
            it = self.illegal_word()
        elif k == "st":
            it = enc_st("sw", 2, self.src(), self.r.choice([R_BA, R_BB]), 4 * self.r.randint(0, 15))
        elif k == "alu":
            it = self.u_alu()[0]
        elif k == "ld":
            it = enc_ld("lw", 2, self.dst_nz(), self.r.choice([R_BA, R_BB]), 4 * self.r.randint(0, 15))
        elif k == "oorl":
            it = enc_ld("lw", 2, self.dst_nz(), R_OOR, 4 * self.r.randint(0, 15))
        elif k == "oors":
            it = enc_st("sw", 2, self.src(), R_OOR, 4 * self.r.randint(0, 15))
        else:
            it = enc_jal(self.dst_nz(), 4 * self.r.randint(1, 20)) if self.r.random() < 0.5 \
                else enc_b("beq", 0, 0, 0, 4 * self.r.randint(-8, 8))
        it.nota = "ilegal, camino erroneo" if it.nota == "ilegal" else "camino erroneo"
        self.hist = saved
        return it

    # ---- condiciones y estructuras
    def cond(self):
        """Devuelve (instrucciones previas, nombre del branch, funct3, rs1, rs2)."""
        r = self.r
        k, bn = r.random(), r.choice([("beq", 0), ("bne", 1)])
        a = self.src()
        if k < 0.35:
            return [], bn[0], bn[1], a, self.src()
        if k < 0.55:
            return [], bn[0], bn[1], a, 0
        if k < 0.80:                              # if (x & mascara): decision ~50% / 50%
            t = self.dst_nz()
            pre = [enc_i("andi", 7, t, a, r.choice([1, 1, 3, 4, 0x10]))]
            self.note(t)
            return pre, bn[0], bn[1], t, 0
        t = self.dst_nz()                         # if (a < b)
        n, f3 = r.choice([("slt", 2), ("sltu", 3)])
        pre = [enc_r(n, f3, 0, t, a, self.src())]
        self.note(t)
        return pre, bn[0], bn[1], t, 0

    def block(self, n):
        out = []
        for _ in range(n):
            out += self.unit()
        return out

    def nest(self, n):
        self.depth += 1
        b = self.block(n)
        self.depth -= 1
        return b

    def u_if(self):
        pre, bn, f3, a, b = self.cond()
        body = self.nest(self.r.choice([0, 1, 1, 1, 2, 2, 3]))
        return pre + [enc_b(bn, f3, a, b, 4 * (len(body) + 1))] + body

    def u_ifelse(self):
        pre, bn, f3, a, b = self.cond()
        th, el = self.nest(self.r.choice([1, 1, 2, 3])), self.nest(self.r.choice([1, 1, 2, 3]))
        rd = 0 if self.r.random() < 0.8 else self.dst_nz()
        return pre + [enc_b(bn, f3, a, b, 4 * (len(th) + 2))] + th + [enc_jal(rd, 4 * (len(el) + 1))] + el

    def u_skip(self):
        """Salto incondicional hacia adelante sobre instrucciones que nunca se ejecutan."""
        pz = [self.poison() for _ in range(self.r.choice([1, 1, 2, 2, 3, 4]))]
        n = len(pz)
        k = self.r.random()
        if k < 0.45:
            return [enc_jal(0 if self.r.random() < 0.8 else self.dst_nz(), 4 * (n + 1))] + pz
        if k < 0.70 or not self.ind:
            a = self.src()
            return [enc_b("beq", 0, a, a, 4 * (n + 1))] + pz
        # salto indirecto: jal x30, +4 (x30 = direccion siguiente) ; [alu] ; jalr rd, imm(x30)
        fill = self.u_alu() if self.r.random() < 0.5 else []
        imm = 4 + 4 * len(fill) + 4 * n             # destino = x30 + imm: salta las n palabras de pz
        if self.r.random() < 0.15:
            imm += 1                                # el bit 0 se ignora
        rd = 0 if self.r.random() < 0.8 else self.dst_nz()
        return [enc_jal(R_LINK2, 4)] + fill + [enc_jalr(rd, R_LINK2, imm)] + pz

    def u_call(self):
        i = self.r.randrange(self.nfun)
        return [It(0, f"jal x31, f{i}", fix=i)]

    def u_loop(self):
        kind = self.wchoice([("reg", 5), ("array", 3), ("mem", 3)])[0]
        cnt = self.ctr0 + self.ld
        iters = self.r.randint(2, 5) if self.ld == 0 else self.r.randint(2, 3)
        self.ld += 1
        self.depth += 1
        if kind == "reg":
            units = [self.unit() for _ in range(self.r.randint(1, 4))]
            dec = [enc_i("addi", 0, cnt, cnt, -1)]
            pos = len(units) if self.r.random() < 0.7 else self.r.randint(0, len(units))
            units.insert(pos, dec)
            body = [i for u in units for i in u]
            out = [enc_i("addi", 0, cnt, 0, iters)] + body + [enc_b("bne", 1, cnt, 0, -4 * len(body))]
        elif kind == "array":
            n = self.r.randint(2, 8)
            ln, lf3, sz, _ = self.r.choice([("lw", 2, 4, 0), ("lh", 1, 2, 0), ("lb", 0, 1, 0)])
            sn, sf3 = {4: ("sw", 2), 2: ("sh", 1), 1: ("sb", 0)}[sz]
            base = self.r.choice([R_BA, R_BB])
            start = sz * self.r.randint(0, (64 // sz) - n)
            v = self.dst_nz()
            body = [enc_ld(ln, lf3, v, R_PTR, 0)]
            self.note(v)
            for _ in range(self.r.randint(0, 2)):
                body += self.u_alu()
            if self.r.random() < 0.8:
                body.append(enc_st(sn, sf3, self.src(), R_PTR, 0))
            body.append(enc_i("addi", 0, R_PTR, R_PTR, sz))
            body.append(enc_i("addi", 0, cnt, cnt, -1))
            out = [enc_i("addi", 0, R_PTR, base, start), enc_i("addi", 0, cnt, 0, n)] + body \
                + [enc_b("bne", 1, cnt, 0, -4 * len(body))]
        else:
            addr = SLOT_BASE + 4 * self.slot
            self.slot = (self.slot + 1) % 16
            body = self.block(self.r.randint(1, 3))
            tail = [enc_ld("lw", 2, R_TMP, 0, addr), enc_i("addi", 0, R_TMP, R_TMP, -1), enc_st("sw", 2, R_TMP, 0, addr)]
            full = body + tail
            out = [enc_i("addi", 0, R_TMP, 0, iters), enc_st("sw", 2, R_TMP, 0, addr)] + full \
                + [enc_b("bne", 1, R_TMP, 0, -4 * len(full))]
        self.depth -= 1
        self.ld -= 1
        return out

    def unit(self):
        opts = [("alu", 34), ("mem", 14), ("idx", 5), ("stld", 4)]
        if self.depth < 3:
            opts += [("if", 12), ("ifelse", 6), ("skip", 5)]
            if self.ld < 2:
                opts.append(("loop", 7))
        if self.nfun and not self.in_func:
            opts.append(("call", 4))
        if self.ill:
            opts.append(("ill", 1.5))
        if self.err:
            opts.append(("oor", 3))
        k = self.wchoice(opts)[0]
        return getattr(self, "u_" + k)()

    # ---- programa completo
    def prologue(self):
        out = [enc_i("addi", 0, R_OOR, 0, self.oor), enc_i("addi", 0, R_BA, 0, 0x40), enc_i("addi", 0, R_BB, 0, 0x100)]
        for rd in POOL:
            k = self.r.random()
            if k < 0.5:
                out.append(enc_i("addi", 0, rd, 0, self.r.randint(-16, 16)))
            elif k < 0.8:
                out.append(enc_i("addi", 0, rd, 0, self.r.randint(-2048, 2047)))
            else:
                out += [enc_lui(rd, self.r.randint(0, 0xFFFFF)), enc_i("addi", 0, rd, rd, self.r.randint(-2048, 2047))]
        for _ in range(5):
            n, f3, sz, _ = self.wchoice(STORES)
            out.append(enc_st(n, f3, self.r.choice(POOL), self.r.choice([R_BA, R_BB]), self.off_for(sz)))
        return out

    def program(self, largo):
        self.nfun = self.r.choice([0, 0, 1, 1, 2])
        funcs = []
        self.in_func, self.ctr0 = True, 22
        for _ in range(self.nfun):
            self.hist = []
            body = self.block(self.r.randint(3, 8))
            funcs.append(body + [enc_jalr(0, R_LINK, 0)])
        self.in_func, self.ctr0 = False, 20
        self.hist = []
        main = self.prologue()
        while len(main) < largo:
            main += self.unit()
        if self.err and self.r.random() < 0.3:      # termina con PC fuera de rango (ERROR_IMEM)
            main += [enc_lui(R_LINK2, 1), enc_jalr(0, R_LINK2, 0)]
        main.append(It(HALT, "halt"))
        return main, funcs


def ensamblar(main, funcs):
    """Une main y funciones, resuelve los calls y devuelve la lista final de It."""
    prog, addr = list(main), {}
    for i, f in enumerate(funcs):
        addr[i] = 4 * len(prog)
        prog += f
    for pos, it in enumerate(prog):
        if it.fix is not None:
            e = enc_jal(R_LINK, addr[it.fix] - 4 * pos)
            it.w, it.t, it.nota = e.w, f"jal x31, {addr[it.fix] - 4 * pos:+d}", f"call f{it.fix} @ {addr[it.fix]:#x}"
    return prog


# ---------------------------------------------------------------- validacion con el modelo
def cargar_modelo(ruta):
    aqui = os.path.dirname(os.path.abspath(__file__))
    cands = [ruta] if ruta else [os.path.join(d, n + ".py") for d in (aqui, os.getcwd())
                                 for n in ("monocycle_model_v2", "monocycle_model", "riscv_model")]
    for p in cands:
        if p and os.path.exists(p):
            spec = importlib.util.spec_from_file_location("modelo_cpu", p)
            m = importlib.util.module_from_spec(spec)
            try:
                spec.loader.exec_module(m)
            except Exception:
                continue
            if hasattr(m, "Cpu"):
                return m, p
    return None, None


def correr_modelo(m, prog, imem, dmem, limite):
    cpu = m.Cpu([it.w for it in prog], imem, dmem)
    while cpu.ciclos < limite:
        if not cpu.paso():
            break
    reloj = cpu.reloj_esperado() if hasattr(cpu, "reloj_esperado") else None
    return cpu, cpu.en_halt(), reloj


def resumen(prog):
    c = {"alu": 0, "load": 0, "store": 0, "branch": 0, "jal": 0, "jalr": 0, "ilegal": 0, "halt": 0, "camino erroneo": 0}
    for it in prog:
        op = it.w & 0x7F
        if "camino erroneo" in it.nota:
            c["camino erroneo"] += 1
        elif it.nota == "ilegal":
            c["ilegal"] += 1
        elif op == 0x0B:
            c["halt"] += 1
        else:
            c[{0x33: "alu", 0x13: "alu", 0x37: "alu", 0x03: "load", 0x23: "store", 0x63: "branch", 0x6F: "jal", 0x67: "jalr"}.get(op, "ilegal")] += 1
    return c


def escribir(ruta, prog, semilla, nota):
    os.makedirs(os.path.dirname(os.path.abspath(ruta)), exist_ok=True)
    with open(ruta, "w", encoding="utf-8", newline="\n") as f:
        f.write(f"// Programa aleatorio: semilla {semilla}{nota} (gen_random.py), {len(prog)} palabras\n")
        for i, it in enumerate(prog):
            c = f"{it.t:<22}" + (f"  [{it.nota}]" if it.nota else "")
            f.write(f"prog[{i:2d}] = 32'h{it.w:08X};   // {4 * i:#05x}  {c.rstrip()}\n")


def main():
    ap = argparse.ArgumentParser(description="Generador de programas RV32I aleatorios")
    ap.add_argument("-s", "--semilla", default=None, help="semilla (si no se da, se elige una y se imprime)")
    ap.add_argument("-o", "--salida", default="../outputs/machine_code.txt")
    ap.add_argument("--errores", choices=["auto", "si", "no"], default="auto",
                    help="errores en el camino ejecutado (dmem fuera de rango, PC fuera de rango): auto = 20%% de los programas")
    ap.add_argument("--sin-ilegales", action="store_true", help="sin instrucciones ilegales ejecutadas")
    ap.add_argument("--sin-indirectos", action="store_true", help="sin saltos indirectos con jalr (los return siguen)")
    ap.add_argument("--largo", type=int, default=0, help="palabras aproximadas del programa principal (0 = al azar 70-130)")
    ap.add_argument("--modelo", default="../riscv_model.py", help="ruta del modelo en Python (por defecto lo busca junto al script)")
    ap.add_argument("--imem", type=int, default=256)
    ap.add_argument("--dmem", type=int, default=256)
    ap.add_argument("--max-ejec", type=int, default=400, help="maximo de instrucciones ejecutadas (debe quedar bajo --max-ciclos del modelo)")
    ap.add_argument("--max-reloj", type=int, default=1500, help="maximo de ciclos de reloj (debe quedar bajo MAX_CYCLES del testbench)")
    ap.add_argument("--borrar", action="store_true", help="borrar rtl_state.txt / rtl_clocks.txt viejos (evita comparar contra otra corrida)")
    a = ap.parse_args()
    if a.dmem < 256:
        sys.exit("ERROR: el generador usa direcciones hasta 0x23F: --dmem debe ser >= 256 palabras")
    semilla = a.semilla if a.semilla is not None else random.SystemRandom().randrange(10**8)
    modelo, rmod = cargar_modelo(a.modelo)
    if modelo is None:
        print("AVISO: no encontre el modelo junto al script (usa --modelo): no se valida la duracion del programa.")

    for intento in range(200):
        rng = random.Random(f"{semilla}/{intento}")
        err = {"si": True, "no": False, "auto": rng.random() < 0.20}[a.errores]
        g = Gen(rng, err, not a.sin_ilegales, not a.sin_indirectos, a.dmem)
        largo = a.largo or rng.randint(70, 130)
        main_, funcs = g.program(largo)
        prog = ensamblar(main_, funcs)
        if len(prog) > a.imem - 2:
            continue
        if modelo is None:
            break
        cpu, halt, reloj = correr_modelo(modelo, prog, a.imem, a.dmem, a.max_ejec + 1)
        if halt and cpu.ciclos <= a.max_ejec and (reloj is None or reloj <= a.max_reloj):
            break
    else:
        sys.exit("ERROR: no pude generar un programa valido (probar otra semilla)")

    nota = f" (intento {intento})" if intento else ""
    escribir(a.salida, prog, semilla, nota)
    print(f"Semilla: {semilla}{nota}   Modo errores: {'si' if err else 'no'}   -> {a.salida} ({len(prog)} palabras)")
    print("Instrucciones:", ", ".join(f"{k} {v}" for k, v in resumen(prog).items() if v))
    if modelo is not None:
        print(f"Modelo ({os.path.basename(rmod)}): {cpu.ciclos} instrucciones ejecutadas, PC final {cpu.pc:#x}"
              + (f", {reloj} ciclos de reloj esperados" if reloj is not None else "")
              + (f", ERROR_IMEM" if cpu.err_imem else "") + (", ERROR_DMEM" if cpu.err_dmem else ""))
    if a.borrar:
        d = os.path.dirname(os.path.abspath(a.salida))
        for n in ("rtl_state.txt", "rtl_clocks.txt"):
            if os.path.exists(os.path.join(d, n)):
                os.remove(os.path.join(d, n))
                print(f"Borre {n} de la corrida anterior (se regenera al simular).")
    print("Siguiente paso: simular el RTL y despues correr el modelo.")


if __name__ == "__main__":
    main()
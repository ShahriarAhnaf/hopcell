"""Runs the real start program in a pretend processor, and cuts its power at every kind of moment.

Whatever happens, the board must end with a whole program: the old one or the new one."""
import random
import struct
import sys
import zlib

from unicorn import UC_ARCH_ARM, UC_HOOK_INTR, UC_HOOK_MEM_WRITE, UC_MODE_MCLASS, UC_MODE_THUMB, Uc
from unicorn.arm_const import UC_ARM_REG_MSP, UC_ARM_REG_PC, UC_ARM_REG_R0, UC_ARM_REG_SP

START, PROGRAM, MAX, NEXT, MARK, PAGE = 0x26000, 0x27000, 0x62000, 0x89000, 0xEC000, 0x1000
ENTRY = PROGRAM + 0x200  # where the pretend programs below begin
code = open(sys.argv[1], "rb").read()
rnd = random.Random(7)


class Board:
    def __init__(self, old, new, mark=None):
        self.flash = bytearray(b"\xff" * 0x100000)
        self.put(START, code)
        self.put(PROGRAM, old)
        self.put(NEXT, new)
        m = struct.pack("<III", 0x31504348, len(new), zlib.crc32(new))
        self.put(MARK, m + struct.pack("<I", zlib.crc32(m)) if mark is None else mark)
        self.erased = 0

    def put(self, at, b):
        self.flash[at:at + len(b)] = b

    def run(self, power=None):
        """Until it starts the program, starts over, or has changed the flash `power` times."""
        uc = Uc(UC_ARCH_ARM, UC_MODE_THUMB | UC_MODE_MCLASS)
        uc.mem_map(0, 0x100000)
        uc.mem_write(0, bytes(self.flash))
        uc.mem_map(0x20000000, 0x40000)
        uc.mem_map(0x4001E000, 0x1000)
        uc.mem_map(0xE000E000, 0x1000)
        uc.mem_write(0x4001E400, struct.pack("<I", 1))
        at = {"mode": 0, "changes": 0, "end": None, "table": None}

        def stop(why):
            at["end"] = why
            uc.emu_stop()

        def write(uc, _, addr, size, value, __):
            if addr == 0x4001E504:
                at["mode"] = value
            elif addr == 0x4001E508:
                assert at["mode"] == 2 and value % PAGE == 0 and (PROGRAM <= value < PROGRAM + MAX or value == MARK), hex(value)
                at["changes"] += 1
                self.erased += 1
                # Power that fails while it erases leaves rubbish.
                last = power is not None and at["changes"] >= power
                self.put(value, rnd.randbytes(PAGE) if last else b"\xff" * PAGE)
                uc.mem_write(value, bytes(self.flash[value:value + PAGE]))
                if last:
                    stop("dark")
            elif addr < 0x100000:
                assert at["mode"] == 1 and size == 4 and addr % 4 == 0 and PROGRAM <= addr < PROGRAM + MAX, hex(addr)
                before = struct.unpack_from("<I", self.flash, addr)[0]
                assert before == 0xFFFFFFFF, "written twice"
                struct.pack_into("<I", self.flash, addr, value & 0xFFFFFFFF)
                at["changes"] += 1
                if power is not None and at["changes"] >= power:
                    stop("dark")
            elif addr == 0xE000ED0C:
                stop("restart")

        def interrupt(uc, number, _):
            if at["end"]:
                return
            pc = uc.reg_read(UC_ARM_REG_PC)
            if number == 2 and bytes(uc.mem_read(pc - 2, 2)) == b"\x13\xdf":
                at["table"] = uc.reg_read(UC_ARM_REG_R0)
                uc.reg_write(UC_ARM_REG_R0, 0)
            else:
                stop(f"interrupt {number} at {pc:#x}")

        uc.hook_add(UC_HOOK_MEM_WRITE, write)
        uc.hook_add(UC_HOOK_INTR, interrupt)
        sp, pc = struct.unpack_from("<II", self.flash, START)
        uc.reg_write(UC_ARM_REG_SP, sp)
        uc.emu_start(pc, ENTRY)  # until it reaches the program
        if at["end"]:
            return at["end"]
        assert uc.reg_read(UC_ARM_REG_PC) == ENTRY and at["table"] == PROGRAM and at["mode"] == 0
        assert uc.reg_read(UC_ARM_REG_MSP) == struct.unpack_from("<I", self.flash, PROGRAM)[0]
        return "started"

    def holds(self, program):
        return self.flash[PROGRAM:PROGRAM + len(program)] == program


def program(size):
    return struct.pack("<II", 0x2003F000, ENTRY + 1) + rnd.randbytes(size - 8)


old, new = program(5 * PAGE + 300), program(6 * PAGE + 1234)
b = Board(old, b"", b"")
assert b.run() == "started" and b.holds(old) and b.erased == 0
b = Board(old, new)
assert b.run() == "started" and b.holds(new) and b.flash[MARK:MARK + 4] == b"\xff" * 4
n = b.erased
assert n == 8 and b.run() == "started" and b.erased == n
# A damaged mark, a damaged copy, and one that is too big: the old one stays.
m = struct.pack("<III", 0x31504348, len(new), zlib.crc32(new))
b = Board(old, new, m + b"\1\2\3\4")
assert b.run() == "started" and b.holds(old)
b = Board(old, new)
b.flash[NEXT + 9000] ^= 1
assert b.run() == "started" and b.holds(old) and b.run() == "started"
m = struct.pack("<III", 0x31504348, MAX + 4, 0)
b = Board(old, new, m + struct.pack("<I", zlib.crc32(m)))
assert b.run() == "started" and b.holds(old)
# The power fails, up to five times in a row.
cuts = 0
for i in range(int(sys.argv[2]) if len(sys.argv) > 2 else 60):
    b = Board(old, new)
    for _ in range(rnd.randint(1, 5)):
        end = b.run(power=rnd.choice([1, 2, 3, rnd.randint(1, 1100), rnd.randint(1, 7600)]))
        cuts += end == "dark"
        if end == "started":
            break
        assert end == "dark", end
    assert b.run() == "started" and b.holds(new), i
# The biggest one there can be.
big = program(MAX)
b = Board(old, big)
assert b.run() == "started" and b.holds(big)
print(f"the start program is good: {cuts} power cuts")

"""Makes the file for the board's USB drive, from the start program and the modem program."""
import struct
import sys

START, PROGRAM, MAX, FAMILY = 0x26000, 0x27000, 0x62000, 0xADA52840
start, program = (open(p, "rb").read() for p in sys.argv[1:3])
assert len(start) <= PROGRAM - START and len(program) <= MAX, (len(start), len(program))
assert struct.unpack("<I", program[4:8])[0] - PROGRAM < len(program), "not made for this place"
image = start.ljust(PROGRAM - START, b"\xff") + program
image += b"\xff" * (-len(image) % 256)
blocks = len(image) // 256
with open(sys.argv[3], "wb") as f:
    for i in range(blocks):
        head = struct.pack("<8I", 0x0A324655, 0x9E5D5157, 0x2000, START + i * 256, 256, i, blocks, FAMILY)
        f.write(head + image[i * 256:i * 256 + 256].ljust(476, b"\0") + struct.pack("<I", 0x0AB16F30))
print(f"start program {len(start)} bytes, modem {len(program)} of {MAX} bytes")

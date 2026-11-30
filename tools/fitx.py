# Extracts every image from a FIT with external data (data-offset relative to the
# 4-byte aligned end of the FIT header). Usage: fitx.py <fit> <outdir>
import sys, struct, subprocess, re, os
fit, out = sys.argv[1], sys.argv[2]
buf = open(fit, 'rb').read()
total = struct.unpack('>I', buf[4:8])[0]
base = (total + 3) & ~3
dts = subprocess.run(['dtc', '-I', 'dtb', '-O', 'dts', fit], capture_output=True, text=True).stdout
os.makedirs(out, exist_ok=True)
for m in re.finditer(r'\n\t\t(\S+) \{\n\t\t\tdata-size = <(0x[0-9a-f]+)>;\n\t\t\tdata-offset = <(0x[0-9a-f]+)>;', dts):
    name, size, off = m.group(1), int(m.group(2), 16), int(m.group(3), 16)
    data = buf[base + off: base + off + size]
    open(f'{out}/{name}', 'wb').write(data)
    print(name, hex(size))

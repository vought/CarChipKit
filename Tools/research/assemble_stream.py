# Assemble a carchip-probe capture of command 03/06 into a raw log buffer.
# Usage: python3 -I Tools/research/assemble_stream.py Captures/<capture>.txt <out>.bin

import sys,re
def crc(b):
    c=0xff
    for x in b:
        c^=x
        for _ in range(8): c=((c<<1)^0x1d)&0xff if c&0x80 else (c<<1)&0xff
    return c^0xff
data=b''; n=0
for line in open(sys.argv[1]):
    m=re.search(r' IN  ((?:[0-9a-f]{2} ?)+)$',line.strip())
    if not m: continue
    r=bytes.fromhex(m.group(1).replace(' ',''))
    assert r[0]==0x55 and r[1]==0x0e, r[:3]
    L=r[2]; ok=crc(r[:3+L])==r[3+L]; n+=1
    print(f'frame {n:2} len {L:2} crc {"ok" if ok else "BAD"}')
    data+=r[3:3+L]
print('total payload bytes',len(data))
for i in range(0,len(data),16): print(f'{i:04x}  '+' '.join(f'{x:02x}' for x in data[i:i+16]))
open(sys.argv[2],'wb').write(data)

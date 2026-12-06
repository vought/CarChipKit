# Decode a raw CarChip log buffer into readable records (see Docs/PROTOCOL.md section 6).
# Usage: python3 -I Tools/research/decode_log.py <buffer>.bin

import sys
EVENTS = {0x10:'Power up',0x11:'Brownout',0x12:'Power down',0x13:'Wake up',0x19:'Vehicle bus: CAN',
  0x20:'Vehicle bus: PWM',0x21:'Vehicle bus: VPW',0x22:'Vehicle bus: ISO',0x23:'Vehicle bus: KWP',
  0x24:'Link: RS232',0x25:'Link: USB',0x30:'Trip start',0x40:'Trip end',0x50:'Clock set',
  0x60:'Clock rollover',0x70:'Timestamp',0x80:'DTC overflow',0x81:'DTC cleared',0x90:'Configuration altered'}
STATUS = {0x10:'Download',0x20:'Clear',0x30:'Speed bands',0x31:'Selected parameters',0x32:'EEPROM init',
  0x33:'Protocol',0x34:'Max speed',0x35:'Event speed',0x40:'VIN',0x41:'VIN',0x42:'OBD readiness code',
  0x43:'Status 1',0x60:'Power down (old style)',0x70:'Status',0x80:'Version',0x90:'Braking - extreme'}
def bcd(b): return (b>>4)*10+(b&15)
def clock(t):
    s,m,h,d,mo,_,y=t
    return f'20{bcd(y):02}-{bcd(mo&0x1f):02}-{bcd(d&0x3f):02} {bcd(h&0x3f):02}:{bcd(m&0x7f):02}:{bcd(s&0x7f):02}'
data=open(sys.argv[1],'rb').read(); i=0
while i<len(data):
    h=data[i]; n=h&15; body=data[i+1:i+1+n]; kind=h&0xf0
    raw=' '.join(f'{x:02x}' for x in data[i:i+1+n])
    if kind==0x10:
        name=EVENTS.get(body[0],f'event {body[0]:02x}'); extra=''
        if n>=10: extra=' @ '+clock(body[3:10])
        elif n>=3 and body[1:3]!=b'\0\0': extra=f' value {int.from_bytes(body[1:3],"little")}'
        print(f'{i:04x}  event   {name}{extra:32}   [{raw}]')
    elif kind==0x30:
        print(f'{i:04x}  status  {STATUS.get(body[0],f"status {body[0]:02x}"):40}   [{raw}]')
    else:
        print(f'{i:04x}  type {kind:02x}                                          [{raw}]')
    i+=1+n

# Read the name map of a legacy (retoc to-legacy) .uasset. Offsets fit simple assets (DataTables, textures).
import struct,sys
def names(path):
    d=open(path,'rb').read()
    cnt,off=struct.unpack_from('<ii',d,0x60)
    out=[];i=off
    for _ in range(cnt):
        n=struct.unpack_from('<i',d,i)[0]
        if n<0: s=d[i+4:i+4-2*n-2].decode('utf-16le'); i+=4-2*n
        else: s=d[i+4:i+4+n-1].decode('latin1'); i+=4+n
        i+=4; out.append(s)
    return out

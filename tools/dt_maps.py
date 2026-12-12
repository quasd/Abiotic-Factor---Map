# Dump rows of DT_MapPamphlets (FJournalMap) from retoc legacy output.
# usage: python3 -I tools/dt_maps.py <out>/AbioticFactor/Content/Blueprints/DataTables/Environment/DT_MapPamphlets tools
import struct,sys
sys.path.insert(0,sys.argv[2])
from parse_legacy import names
N=names(sys.argv[1]+'.uasset'); d=open(sys.argv[1]+'.uexp','rb').read()
def fn(o): i,n=struct.unpack_from('<ii',d,o); return N[i]+('' if n==0 else '_%d'%(n-1))
o=0x11; rows=struct.unpack_from('<i',d,o)[0]; o+=4
for r in range(rows):
    rn=fn(o); o+=8
    hdr=struct.unpack_from('<H',d,o)[0]; o+=2
    vn=hdr>>9; zero=hdr&0x80
    mask=d[o] if zero else 0; o+=1 if zero else 0
    vals=[k for k in range(vn) if not (mask>>k)&1]
    print(rn, hex(hdr), bin(mask), d[o:o+40].hex())
    # sector byte, handle hdr, fname, pkg, asset, substr
    sec=d[o]; o+=1
    hh=struct.unpack_from('<H',d,o)[0]; o+=2
    lvl=fn(o) if (hh>>9) else None; o+=8 if (hh>>9) else 0
    pkg=fn(o); asset=fn(o+8); o+=20
    print('   sector',sec,'level',lvl,'img',pkg+'.'+asset)

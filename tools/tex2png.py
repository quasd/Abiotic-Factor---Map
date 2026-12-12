# Decode a legacy UTexture2D (mip 0) to PNG for inspection.
# usage: python3 -I tools/tex2png.py <path/without/ext> out.png
import struct,sys,os,io
from PIL import Image
BPP={'PF_DXT1':(4,b'DXT1'),'PF_DXT5':(8,b'DXT5'),'PF_BC7':(8,None),'PF_B8G8R8A8':(32,None),'PF_BC5':(8,b'ATI2'),'PF_BC4':(4,b'ATI1')}
def decode(base,out):
    d=open(base+'.uexp','rb').read()
    i=d.find(b'PF_'); n=struct.unpack_from('<i',d,i-4)[0]; fmt=d[i:i+n-1].decode()
    sx,sy,ns=struct.unpack_from('<iii',d,i-16)
    bpp,cc=BPP[fmt]; size=sx*sy*bpp//8
    if os.path.exists(base+'.ubulk'): data=open(base+'.ubulk','rb').read()[:size]
    else:
        o=i+n+12; data=d[o:o+size]
    if fmt=='PF_B8G8R8A8': im=Image.frombytes('RGBA',(sx,sy),data,'raw','BGRA')
    else:
        # DDS header
        if cc is None: # BC7 via DX10 header
            pf=struct.pack('<II4s20x',32,4,b'DX10')
            h=b'DDS '+struct.pack('<IIIIIII44x',124,0x81007,sy,sx,size,0,1)+pf+struct.pack('<I16x',0x1000)
            h+=struct.pack('<IIIII',98,3,0,1,0)
        else:
            pf=struct.pack('<II4s20x',32,4,cc)
            h=b'DDS '+struct.pack('<IIIIIII44x',124,0x81007,sy,sx,size,0,1)+pf+struct.pack('<I16x',0x1000)
        im=Image.open(io.BytesIO(h+data))
    im.save(out); print(base,fmt,sx,sy,'->',out)
decode(sys.argv[1],sys.argv[2])

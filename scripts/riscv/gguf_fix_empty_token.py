# Rewrite a GGUF file replacing empty vocab strings (rejected by old llama.cpp's
# GGML_ASSERT(codepoints_from_utf8(word).size() > 0)) with a placeholder token.
import struct,sys
src,dst=sys.argv[1],sys.argv[2]
d=open(src,'rb').read(); p=0
def rd(fmt):
    global p; v=struct.unpack_from('<'+fmt,d,p); p+=struct.calcsize('<'+fmt); return v[0]
SZ={0:'B',1:'b',2:'H',3:'h',4:'I',5:'i',6:'f',7:'?',10:'Q',11:'q',12:'d'}
out=bytearray(d[:24]); p=4; ver=rd('I'); nt=rd('Q'); nkv=rd('Q')
def copy_val(t,key):
    global p
    if t==8:
        n=rd('Q'); out.extend(struct.pack('<Q',n)); out.extend(d[p:p+n]); p+=n; return
    if t==9:
        et=rd('I'); n=rd('Q'); out.extend(struct.pack('<IQ',et,n))
        for i in range(n):
            if et==8 and key=='tokenizer.ggml.tokens':
                m=rd('Q'); s=d[p:p+m]; p+=m
                if m==0: s=b'<empty_%d>'%i; print('fixed token',i)
                out.extend(struct.pack('<Q',len(s))+s)
            else: copy_val(et,key)
        return
    n=struct.calcsize('<'+SZ[t]); out.extend(d[p:p+n]); p+=n
align=32
for _ in range(nkv):
    n=rd('Q'); k=d[p:p+n].decode(); p+=n; t=rd('I')
    out.extend(struct.pack('<Q',n)+k.encode()+struct.pack('<I',t)); copy_val(t,k)
    if k=='general.alignment': align=struct.unpack('<I',out[-4:])[0]
for _ in range(nt):
    s=p; n=rd('Q'); p+=n; nd=rd('I'); p+=8*nd+4+8; out.extend(d[s:p])
old=(p+align-1)//align*align
out.extend(b'\0'*((-len(out))%align)); out.extend(d[old:])
open(dst,'wb').write(out)

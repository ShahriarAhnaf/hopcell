import sim4b as Z
from sim import *
base=dict(S);ex={'L8':(-121,9),'L9':(-123.5,17)}
for m,(x,y) in ex.items(): Z.S[m]=x;Z.TK[m]=y
order=['L5','L6','L7','L8','L9'];Z.mode=lambda pl,mar=10:next((m for m in order if pl<=EIRP-Z.S[m]-mar),None)
A,B=13,3   # towers 29 dBm/6 dBi vs 22/3 ; client leg +3 (tower antenna)
HBUD=27+6+6+106-A   # expressed after the tower-link shift in rr
low=-123.5
allj=[]
for nm,nexp,site,L in Z.W:
  print('WORLD',nm);out={};F=[];J=[]
  for seed in range(10):
    rr,cr,hr=world(np.random.default_rng(seed),L,nexp,6,site);w=(rr-A,cr-B,hr)
    for lab,lim in(('L5-L7',-118.5),('L5-L9',low)):
        q=comp(w[0]<EIRP-lim-10);J.append((lab,len(q)/n,np.mean([(w[1][i,q]<EIRP-lim-10).any() for i in range(len(C))])))
    q=comp(w[0]<HBUD-10);J.append(('HaLow links only',len(q)/n,np.mean([(w[1][i,q]<EIRP-low-10).any() for i in range(len(C))])))
    Z.S['L7']=low
    ss={N:Z.cds(w,N) for N in(30,60,100)};Z.S['L7']=base['L7']
    for N in ss:J.append(('best%d'%N,len(ss[N][0])/n,ss[N][1]/len(C)))
    sub=ss[100][0];M=w[0][np.ix_(sub,sub)];ok=(M<EIRP-low-10);F.append((M[ok]<HBUD-10).mean())
    for lab,two,hb,hc in(('1 LoRa',False,None,1),('2 LoRa',True,None,1),('LoRa+HaLow, 1 ch',False,HBUD,1),('LoRa+HaLow, 4 ch',False,HBUD,4)):
        Z.HB=hb;Z.HC=hc;out.setdefault(lab,[]).append(Z.cap(w,np.random.default_rng(50+seed),two,sub))
  for k in dict.fromkeys(x[0] for x in J): print('  %-17s joined %.0f%% clients %.0f%%'%(k,*(100*np.mean([x[1:] for x in J if x[0]==k],0))))
  print('  usable links strong enough for HaLow %.0f%%'%(100*np.mean(F)))
  for k,o in out.items():
    o=np.array(o,float);print('  %-17s first blocked after %.1f, placed %.1f/60, towers/route %.1f'%(k,o[:,1].mean(),o[:,0].mean(),o[:,2].mean()))
def air(sf,pl):
    lo=sf<7
    return ((12 if lo else 8)+(6.25 if lo else 4.25)+8+math.ceil(max(8*pl+16-4*sf+(0 if lo else 8)+20,0)/(4*sf))*5)*2**sf/500
print({('L%d'%f):round(air(f,92),2) for f in(5,6,7,8,9)})
for d in(1,): print('PSD 29dBm',29-10*math.log10(500/3))

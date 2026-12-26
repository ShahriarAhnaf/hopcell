import sim5b as Z
from sim import *
base=dict(S)
for m,(x,y) in {'L8':(-121,9),'L9':(-123.5,17)}.items(): Z.S[m]=x;Z.TK[m]=y
order=['L5','L6','L7','L8','L9'];Z.mode=lambda pl,mar=10:next((m for m in order if pl<=EIRP-Z.S[m]-mar),None)
A,B=13,3
for nm,nexp,site,L in Z.W:
  print('WORLD',nm);out={};cov=[]
  for seed in range(10):
    rr,cr,hr=world(np.random.default_rng(seed),L,nexp,6,site);w=(rr-A,cr-B,hr)
    Z.S['L7']=-123.5;sub=Z.cds(w,100)[0];Z.S['L7']=base['L7']
    best=w[1][:,sub].min(1);reach=best<EIRP+123.5-10
    # HaLow uplink: 23 dBm client +3 +6 tower antenna, -106 dBm (333 kbps); expressed after the B shift
    ub=23+3+6+106-B
    g2=24+3+6+104-B-2   # G200: client 22 dBm
    cov.append(((best<ub-10).mean(),(best<ub-13).mean(),(best<ub+1-10).mean(),(best<g2-10).mean(),reach.mean()))
    for loc in(False,True):
      Z.LOCAL=loc
      for lab,two,u in(('LoRa only, 1 radio',False,None),('LoRa only, 2 radios',True,None),('HaLow near + LoRa',False,ub)):
        Z.UB=u;out.setdefault((loc,lab),[]).append(Z.cap(w,np.random.default_rng(50+seed),two,sub))
  print('  clients in HaLow range %.0f%% (3 dB worse: %.0f%%), G200 %.0f%%, any LoRa voice %.0f%%'%tuple(100*np.array(cov).mean(0)[[0,1,3,4]]))
  for k,o in out.items():
    o=np.array(o,float);print('  ','nearby calls' if k[0] else 'random calls',k[1],': first blocked after %.1f, placed %.1f/60, towers/route %.1f'%(o[:,1].mean(),o[:,0].mean(),o[:,2].mean()))

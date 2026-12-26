import sim2 as Z
from sim import *
def comps(adj,nodes):
    left=set(nodes);out=[]
    while left:
        q=[left.pop()]
        for x in q:
            for y in [y for y in left if adj[x,y]]: left.discard(y);q.append(y)
        out.append(q)
    return sorted(out,key=len,reverse=True)
nc=len(C)
for nm,nexp,site,L in Z.W:
  res={}
  for seed in range(20):
    rr,cr,hr=world(np.random.default_rng(seed),L,nexp,6,site)
    HT=27+6+6+106-10; HC=23+3+6+106-10
    cov=cr<HC
    # greedy choice of 100 towers for HaLow client reach, then links to those already chosen
    pick=[];have=np.zeros(nc,bool);ad=rr<HT
    while len(pick)<100:
        sc=[(-1 if j in pick else 10*(cov[:,j]&~have).sum()+min(3,ad[j,pick].sum() if pick else 0)) for j in range(n)]
        j=int(np.argmax(sc));pick.append(j);have|=cov[:,j]
    for lab,nodes in(('all 304',list(range(n))),('best 100',pick)):
        cs=comps(ad,nodes);who=[]
        best=np.array([min(nodes,key=lambda j:cr[i,j]) for i in range(nc)])
        ok=np.array([cov[i,best[i]] for i in range(nc)])
        cid={t:k for k,q in enumerate(cs) for t in q}
        lab_=np.array([cid[best[i]] if ok[i] else -1 for i in range(nc)])
        sizes=np.array([(lab_==lab_[i]).sum()-1 if ok[i] else 0 for i in range(nc)])
        pair=sizes.sum()/(nc*(nc-1))
        text={}
        for tl,tp,cp,s_ in(('L10 22dBm/3dBi',28,28,-126),('L10 22dBm/6dBi',34,31,-126),('L10 29dBm/6dBi',41,31,-126),('L8 22dBm/6dBi',34,31,-121)):
            a=rr<tp-s_-10;q=comps(a,nodes)[0];text[tl]=(cr[:,q]<cp-s_-10).any(1).mean()
        res.setdefault(lab,[]).append([ok.mean(),pair,np.median(sizes[ok]) if ok.any() else 0,sizes.max()+1,(np.array([len(q) for q in cs])>1).sum(),sum(len(q)==1 for q in cs),len(cs[0]),*text.values()])
  print('WORLD',nm)
  for k,v in res.items():
    m=np.mean(v,0);print('  %s: clients with voice %.0f%%; random pair can talk live %.0f%%; typical client can reach %.0f others; biggest group %.0f clients; multi-tower clusters %.0f; single towers %.0f; biggest cluster %.0f towers'%(k,100*m[0],100*m[1],*m[2:7]))
    print('     text reach (one joined network):',{t:'%.0f%%'%(100*x) for t,x in zip(text,m[7:])})
print('--- HaLow airtime per voice packet, 1 MHz')
for rate,nmcs in((333e3,'weakest MCS0'),(1000e3,'stronger ~MCS2')):
  for kb,ms in((1.6,240),(16,60),(16,120)):
    by=kb*1000*ms/8000+70
    t=.6+by*8/rate*1e3+.16+.7+1.0
    print(nmcs,kb,'kbps',ms,'ms bundle: %.1f ms = %.1f%% of channel per hop; 3 transmissions per call -> about %d calls at 50%% load'%(t,100*t/ms,50/(3*100*t/ms)))
print('10 s voice clip 1200 bps:',10*1200/8,'bytes, packets',math.ceil(1500/72),'; airtime per hop s L7',round(21*39.7/1000,2),'L8',round(21*71.8/1000,2),'L9',round(21*128.3/1000,2))

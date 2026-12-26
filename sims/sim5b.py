from sim import *
from collections import Counter
DCC=dist(C,C)
W=[('A',3.5,6,30),('B',4.0,6,25),('C',3.5,6,35)]
MAR=10
TK={'L5':3,'L6':5,'L7':8}
def mode(pl,floor='L7',mar=MAR,extra=0):
    for m in('L5','L6','L7'):
        if pl<=EIRP+extra-S[m]-mar: return m
    return None
def pathroute(cost,a,b):
    import heapq
    D={a:0};pv={};q=[(0,a)]
    while q:
        d,x=heapq.heappop(q)
        if x==b: break
        if d>D[x]: continue
        for y,cst in cost[x]:
            nd=d+cst
            if nd<D.get(y,1e9): D[y]=nd;pv[y]=x;heapq.heappush(q,(nd,y))
    if b not in D: return None
    p=[b]
    while p[-1]!=a: p.append(pv[p[-1]])
    return p[::-1]
UB=None
LOCAL=False
def hal(pl):
    m=UB-10-pl
    return None if m<0 else (1 if m>=12 else 2)
def cap(w,rng,tworadio,sub=None,link_ch=8,user_ch=10,ncalls=60):
    rr,cr,hr=w; nodes=list(range(n)) if sub is None else sub; ok=set(nodes)
    cost={i:[(int(j),TK[mode(rr[i,j])]) for j in nodes if j!=i and mode(rr[i,j])] for i in nodes}
    home_t=[min(nodes,key=lambda j:cr[i,j]) for i in range(len(C))]
    cl=[i for i in range(len(C)) if mode(cr[i,home_t[i]])]
    uch={}
    for t in nodes:
        used=Counter(uch[o] for o in uch if rr[t,o]<EIRP+113.5+5)
        uch[t]=min(range(user_ch),key=lambda c:(used[c],c))
    busy={}   # (radio)->set ticks ; tx list per (tick,ch)
    tx=[] ; onair={}
    def pwr(tx_,rx_): return EIRP-pls(tx_,rx_)
    def pls(a,b):
        if a[0]=='t' and b[0]=='t': return -99 if a[1]==b[1] else rr[a[1],b[1]]
        if a[0]=='c' and b[0]=='t': return cr[a[1],b[1]]
        if a[0]=='t' and b[0]=='c': return cr[b[1],a[1]]
        return 160
    def fits(txn,rxn,kt,kr,ch,ticks):
        for t in ticks:
            if t in busy.get(kt,()) or t in busy.get(kr,()): return False
            for (a,b) in onair.get((t,ch),()):
                if pwr(txn,rxn)-pwr(a,rxn)<10 or pwr(a,b)-pwr(txn,b)<10: return False
        return True
    done=0;fail=0;lens=[];why=Counter();first=None;span=[]
    for k in range(ncalls):
        a,b=rng.choice(cl,2,replace=False)
        if LOCAL:
            o=sorted((x for x in cl if x!=a),key=lambda x:DCC[a,x])[:5];b=o[rng.integers(len(o))]
        ta,tb=home_t[a],home_t[b]
        p=pathroute(cost,ta,tb)
        if p is None: why['no route']+=1;continue
        legs=[(('c',a),('t',ta),'u')]+[(('t',x),('t',y),'l') for x,y in zip(p,p[1:])]+[(('t',tb),('c',b),'u')]
        placed=[];good=True;pos=0;frames=0
        for (x,y,k2) in legs:
            pl=pls(x,y);H=bool(UB and k2=='u' and hal(pl));tk=hal(pl) if H else TK[mode(pl)]
            key=lambda z:(z[0],z[1],'h' if H else k2 if tworadio and z[0]=='t' else 0)
            chs=[(200+uch[(y if y[0]=='t' else x)[1]]%4) if H else 100+uch[(y if y[0]=='t' else x)[1]]] if k2=='u' else range(link_ch)
            f=None
            starts=[(q-pos)%44 for q in ()] or sorted(range(0,44-tk+1),key=lambda q:(q-pos)%44)
            for st_ in starts:
                for ch in chs:
                    if fits(x,y,key(x),key(y),ch,range(st_,st_+tk)): f=(st_,ch);break
                if f: break
            if not f: good=False;break
            if f[0]<pos: frames+=1
            pos=f[0]+tk
            for t in range(f[0],f[0]+tk):
                busy.setdefault(key(x),set()).add(t);busy.setdefault(key(y),set()).add(t);onair.setdefault((t,f[1]),[]).append((x,y));placed.append((t,f[1],key(x),key(y),(x,y)))
        if good: done+=1;lens.append(len(p));span.append(frames)
        else:
            fail+=1
            if first is None:first=done
            for t,ch,kx,ky,xy in placed: busy[kx].discard(t);busy[ky].discard(t);onair[t,ch].remove(xy)
    return done,first if first is not None else done,np.mean(lens) if lens else 0,np.max(lens) if lens else 0,why['no route'],np.mean(span) if span else 0,len(cl)
def cds(w,N):
    rr,cr,hr=w;B=EIRP-S['L7']-MAR
    adj=rr<B;big=comp(adj);bs=set(big.tolist())
    cov=[set(np.nonzero(cr[:,j]<B)[0].tolist())|{1000+int(k) for k in np.nonzero(adj[j])[0]} for j in range(n)]
    cur=[max(bs,key=lambda j:len(cov[j]))];have=set(cov[cur[0]])
    while len(cur)<N:
        fr={int(y) for x in cur for y in np.nonzero(adj[x])[0]}-set(cur)
        if not fr:break
        b=max(fr,key=lambda j:(4*len({z for z in cov[j]-have if z<1000})+len({z for z in cov[j]-have if z>=1000}),len(cov[j])));cur.append(b);have|=cov[b]
    return cur,len({z for z in have if z<1000})
if __name__=='__main__':
  for nm,nexp,site,L in W:
    r=Counter();lst={}
    for seed in range(5):
        w=world(np.random.default_rng(seed),L,nexp,6,site);rr,cr,hr=w
        for m in('ref','L5','L6','L7'):
            for mar in((3,) if m=='ref' else (3,10)):
                a=rr<EIRP-S[m]-mar;b=comp(a)
                lst.setdefault((m,mar),[]).append((len(b)/n,np.mean([(cr[i,b]<EIRP-S[m]-mar).any() for i in range(len(C))]),np.median(a.sum(1))))
    print('\nWORLD',nm)
    for k,v in lst.items(): print(k,'towers joined %.0f%%  clients covered %.0f%%  neighbours %.0f'%tuple(np.mean(v,0)*np.array([100,100,1])))
    v=[]
    for seed in range(5):
        w=world(np.random.default_rng(seed),L,nexp,6,site)
        for N in(30,60,100): c2,h=cds(w,N);v.append((N,len(c2),h/len(C)))
    for N in(30,60,100): print('best',N,'towers, L5-L7: clients covered %.0f%%'%(100*np.mean([x[2] for x in v if x[0]==N])))
    for label,two,sub in(('all, 2 radios independent',True,0),('all, radios share time',False,0),('best100, 2 independent',True,1),('best100, share time',False,1)):
        o=[]
        for seed in range(4):
            w=world(np.random.default_rng(seed),L,nexp,6,site)
            o.append(cap(w,np.random.default_rng(50+seed),two,cds(w,100)[0] if sub else None))
        o=np.array(o,float);print(label,'of 60 calls placed %.0f, first blocked after %.0f, towers/route %.1f max %.0f, no route %.1f, extra frames %.1f, usable clients %.0f'%tuple(o.mean(0)[:3].tolist()+[o[:,3].max()]+o.mean(0)[4:].tolist()))

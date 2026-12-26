import os,sqlite3,json,math,time,random
import numpy as np
from collections import deque
T=os.path.join(os.environ['HOPCELL_NODES'],'')  # folder with nodes.db and gui_settings.json
s=json.load(open(T+'gui_settings.json',encoding='utf8'));home=(s['node_lat'],s['node_lon'])
c=sqlite3.connect('file:'+T+'nodes.db?mode=ro',uri=True);now=time.time()
rows=c.execute("select n.type,n.lat,n.lon from nodes n join heard_by h on h.public_key=n.public_key and h.via='main' where n.last_seen>?",(now-7*86400,)).fetchall()
def dist(A,B):
    A,B=np.radians(np.array(A)),np.radians(np.array(B))
    h=np.sin((B[None,:,0]-A[:,None,0])/2)**2+np.cos(A[:,None,0])*np.cos(B[None,:,0])*np.sin((B[None,:,1]-A[:,None,1])/2)**2
    return 12742*np.arcsin(np.sqrt(h))
P=lambda t:[(r[1],r[2]) for r in rows if r[0]==t and (r[1] or r[2]) and dist([(r[1],r[2])],[home])[0,0]<250]
R,C=P(2),P(1); n=len(R)
DR,DC,DH=np.maximum(dist(R,R),.05),np.maximum(dist(C,R),.05),np.maximum(dist([home],R),.05)[0]
fs=lambda d:91.7+20*np.log10(d)
def world(rng,L,nexp,sig,site):
    g=rng.normal(0,site,n)
    e=rng.normal(0,sig,(n,n));e=np.triu(e,1);e=e+e.T
    pl=lambda D:91.7+L+10*nexp*np.log10(D)
    rr=np.maximum(pl(DR)+e-g[:,None]-g[None,:],fs(DR));np.fill_diagonal(rr,999)
    cr=np.maximum(pl(DC)+rng.normal(0,sig,DC.shape)+5-g[None,:],fs(DC))
    hr=np.maximum(pl(DH)+rng.normal(0,sig,n)+5-g,fs(DH))
    return rr,cr,hr
def bfs(adj,src):
    d=np.full(n,-1);d[src]=0;q=deque(src)
    while q:
        x=q.popleft()
        for y in np.nonzero(adj[x]&(d<0))[0]: d[y]=d[x]+1;q.append(y)
    return d
def comp(adj):
    left=set(range(n));best=[]
    while left:
        d=bfs(adj,[next(iter(left))]);m=np.nonzero(d>=0)[0];left-=set(m.tolist())
        if len(m)>len(best): best=m
    return best
EIRP=22+3+3   # tx + both antennas, dBi assumed 3 each
S={'ref':-127.5,'L5':-113.5,'L6':-116,'L7':-118.5}
def msghops(w,mar=3):
    rr,cr,hr=w;B=EIRP-S['ref']-mar
    d=bfs(rr<B,list(np.nonzero(hr<B)[0]))
    out=[]
    for i in range(len(C)):
        z=[d[j]+1 for j in np.nonzero(cr[i]<B)[0] if d[j]>=0]
        if z: out.append(min(z))
    return out
if __name__=='__main__':
    print('towers',n,'clients',len(C),'home->clients km median',np.median(dist([home],C)))
    print('calibrate: want typical repeaters-on-path ~3-4 and nearly all heard (min path <= flood path)')
    for nexp in(3.0,3.5,4.0):
        for site in(6,10):
            for L in(5,10,15,20,25,30,35):
                a=[];f=[];cc=[]
                for k in range(4):
                    w=world(np.random.default_rng(k),L,nexp,6,site);h=msghops(w);a+=h;f.append(len(h)/len(C));cc.append(len(comp(w[0]<EIRP+127.5-3))/n)
                if a and 2.3<=np.mean(a)<=5.2: print(nexp,site,L,'path mean %.2f med %d'%(np.mean(a),np.median(a)),'clients heard %.2f'%np.mean(f),'repeaters joined %.2f'%np.mean(cc))

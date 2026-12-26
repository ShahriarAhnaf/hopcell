import sim2 as Z
from sim import *
for nm,nexp,site,L in Z.W:
  mx=[];md=[]
  for seed in range(8):
    rr,cr,hr=world(np.random.default_rng(seed),L,nexp,6,site);a=rr<27+6+6+106-10
    q=comp(a);D=np.array([bfs(a,[int(x)])[q] for x in q]);mx.append(D.max());md.append(np.median(D[D>0]))
  print('WORLD',nm,'biggest HaLow cluster: typical links',np.mean(md),'longest',np.mean(mx))

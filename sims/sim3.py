import sim2 as Z
from sim import *
from math import ceil
def air(sf,pl): return (8+4.25+8+ceil(max(8*pl+16-4*sf+28,0)/(4*sf))*5)*2**sf/500
print('480ms frame, 1200bps: 72+20=92B  L7 %.1f L8 %.1f L9 %.1f ms ; 1600bps 96+20=116B L8 %.1f'%(air(7,92),air(8,92),air(9,92),air(8,116)))
opts=[('spec 0.4',0,0,{}),('1 W towers, 6 dBi',14,3,{}),('same + slow voice L8/L9',14,3,{'L8':(-121,9),'L9':(-123.5,17)})]
base=dict(S)
for nm,nexp,site,L in Z.W:
  print('WORLD',nm)
  for on,a,b,ex in opts:
    Z.S.clear();Z.S.update(base);Z.TK.clear();Z.TK.update({'L5':3,'L6':5,'L7':8})
    for k,(x,y) in ex.items(): Z.S[k]=x;Z.TK[k]=y
    order=['L5','L6','L7']+list(ex)
    Z.mode=lambda pl,mar=10:next((m for m in order if pl<=EIRP-Z.S[m]-mar),None)
    low=Z.S[order[-1]]
    J=[];O={True:[],False:[]};H={30:[],60:[],100:[]}
    for seed in range(6):
        rr,cr,hr=world(np.random.default_rng(seed),L,nexp,6,site);w=(rr-a,cr-b,hr)
        for mar in(3,10):
            q=comp(w[0]<EIRP-low-mar);J.append((mar,len(q)/n,np.mean([(w[1][i,q]<EIRP-low-mar).any() for i in range(len(C))])))
        Z.S['L7']=low if ex else base['L7']  # cds() uses the slowest voice mode
        sets={N:Z.cds(w,N) for N in H}
        Z.S['L7']=base['L7']
        for N in H: H[N].append(sets[N][1]/len(C))
        for two in O: O[two].append(Z.cap(w,np.random.default_rng(50+seed),two,sets[100][0]))
    J=np.array(J);f=lambda m:'joined %.0f%% clients %.0f%%'%tuple(100*J[J[:,0]==m][:,1:].mean(0))
    print(' %-26s margin3: %s | margin10: %s | best 30/60/100 towers cover %s%%'%(on,f(3),f(10),'/'.join('%.0f'%(100*np.mean(H[N])) for N in H)))
    for two in(True,False):
        o=np.array(O[two],float);print('    %s: first blocked call after %.0f (min %.0f), placed %.0f/60, towers/route %.1f max %.0f'%('2 independent radios' if two else '1 radio time      ',o[:,1].mean(),o[:,1].min(),o[:,0].mean(),o[:,2].mean(),o[:,3].max()))
rng=np.random.default_rng(1);N=400000
print('fade deeper than margin, then retry after same fade vs other channel')
for K in(0,4):
    for m in(6,10,15):
        g=lambda:(np.abs(np.sqrt(K/(K+1))+np.sqrt(1/(2*(K+1)))*(rng.normal(size=N)+1j*rng.normal(size=N)))**2)
        p=(g()<10**(-m/10)).mean();print(' K',K,'margin',m,'burst loss %.2f%%  independent retry %.3f%%  5 legs %.1f%% -> %.1f%%'%(100*p,100*p*p,100*(1-(1-p)**5),100*(1-(1-p*p)**5)))
print('PSD 1 W over 500 kHz: %.1f dBm/3kHz'%(30-10*math.log10(500/3)))
print('budgets dB: L5 22dBm 3dBi %.1f; L5 30dBm 6dBi %.1f; HaLow 27dBm 6dBi MCS10(-107) %.1f MCS0(-106) %.1f; ref mesh 22/3 %.1f'%(28+113.5,42+113.5,39+107,39+106,28+127.5))

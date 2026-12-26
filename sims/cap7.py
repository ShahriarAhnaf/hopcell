def t(by,rate): return .6+by*8/rate*1e3+.16+.7+1.0
print('calls at 50% channel use; transmissions = tower links+2, capped at 7 for reuse on long chains')
for lab,by,ms in(('basic 1.6k/240ms',48+70,240),('clear 16k/120ms',240+70,120)):
  for rn,rate in(('weak link 0.33M',333e3),('good link 1.0M',1e6)):
    a=t(by,rate);print(lab,rn,'%.1f ms/tx'%a,{h:int(.5*ms/(a*min(h+2,7))) for h in(0,1,2,3,5,8,10)},'no reuse',{h:int(.5*ms/(a*(h+2))) for h in(5,8,10)})
for h in(1,3,5,10):print('links',h,'delay basic ms ~',240+(h+2)*10,'to',240+(h+2)*30,'| end loss if 1% per tx left after resends: %.0f%%'%(100*(1-.99**(h+2))))

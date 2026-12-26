"""The sines before (b4, image e5e445d6) and after (b5, 6cb823c) the current's weighted mid samples: per 25 us period the
current reading's scatter against its neighbours, the bridge reference's jitter, the output's error; the trip's current."""
import numpy as np
O='bringup/measurements/2026-12-26_power_stage/'; fs=1562500.; vf=lambda r:(8153.273-r)/16.327; amp=lambda r:(r+331.6)/-256
def fig(f):
    s=np.load(f)['samples'].astype(float); t=np.arange(len(s))/fs; o=vf(s[:,3]); u=s[:,4]/64; i=amp(s[:,5])
    A=np.c_[np.sin(2*np.pi*50*t),np.cos(2*np.pi*50*t),np.ones_like(t)]; e=o-A@np.linalg.lstsq(A,o,rcond=None)[0]
    ph=np.median(np.flatnonzero(np.diff(s[:,5]))%39.0625); x=np.arange(20+ph,len(s)-1,39.0625).astype(int)
    d=lambda q:q[1:-1]-(q[:-2]+q[2:])/2
    w=np.convolve(e,np.ones(312)/312,'valid')
    return dict(scatter=d(i[x]).std(),jump=abs(np.diff(i[x])).max(),lo=i.min(),hi=i.max(),jitter=d(u[x]).std(),err=e.std(),slow=abs(w).max(),u=abs(u).max()),s
for b,a in (('b4_50v_u89','b5_50v'),('b4_75v_u115','b5_75v'),('b4_90v_u115','b5_90v'),('b4_100v_u115','b5_100v')):
    for k in ('off','on'):
        for n in (b,a):
            r,s=fig(O+n+'_sync_'+k+'.npz')
            line=f"{n:13} sync {k:3} current {r['lo']:+.2f}..{r['hi']:+.2f} A, scatter {r['scatter']:.2f}, jump {r['jump']:.2f}; u_ref jitter {r['jitter']:.2f} V, max {r['u']:.0f}; output error {r['err']:.2f} V rms, 200 us mean {r['slow']:.1f} V"
            if n==a:
                p=amp(s[:,7]); c=np.r_[0,np.flatnonzero(np.diff(s[:,7]))+1]; q=abs(p[c]); m3=np.minimum(np.minimum(q[:-2],q[1:-1]),q[2:]).max()
                line+=f"; trip's current {p.min():+.2f}..{p.max():+.2f} A, three in a row over {m3:.2f}"
            print(line)

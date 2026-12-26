import sys,numpy as np
link=lambda r:(r+15.197)/16.857480; vf=lambda r:(8153.273-r)/16.327; worst=0; fs=1562500.
for f in sys.argv[1:]:
    s=np.load(f)['samples'].astype(float); fr=link(s[:,1]); u=s[:,4]/64
    ch=np.r_[0,np.flatnonzero(np.diff(s[:,1]))+1]; v=fr[ch]; run=best=0
    for x in v: run=run+1 if x>150 else 0; best=max(best,run)
    worst=max(worst,best); w=312; o=vf(s[:,3]); m=np.convolve(o,np.ones(w)/w,'valid')
    t=np.arange(len(s))/fs; A=np.c_[np.sin(2*np.pi*50*t),np.cos(2*np.pi*50*t),np.ones_like(t)]
    c=np.linalg.lstsq(A,o,rcond=None)[0]; e=np.convolve(o-A@c,np.ones(w)/w,'valid'); i=s[:,5]
    print(f.split('b4_')[-1],f'u_ref {u.min():.1f}..{u.max():.1f} V, over 114.5 V in {np.mean(abs(u)>114.5)*100:.2f} %; output tops (200 us mean) {m.min():.1f}..{m.max():.1f} V, slow error {abs(e).max():.1f} V; over 150 V: {np.sum(v>150)} readings, {best} in a row; iac raw {i.min():.0f}..{i.max():.0f}')
sys.exit(worst>=6)

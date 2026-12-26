import sys,re,subprocess
pre,volts=sys.argv[1],float(sys.argv[2]); log=open(pre+'.txt').read(); bad=[]
if re.search(r'trips [1-9]', '\n'.join(l for l in log.splitlines() if ' s  off' not in l)) or 'not run' in log or 'NO STATUS' in log or 'no capture' in log: bad.append('trip or missing run')
t=subprocess.run([sys.executable,'bringup/bench/sine_summary.py',pre+'_sync_off.npz',pre+'_sync_on.npz'],capture_output=True,text=True).stdout; print(t)
on=t.split('sync_on.npz')[-1]; a=float(re.search(r'amplitude ([\d.]+)',on)[1]); r=float(re.search(r'residual ([\d.]+)',on)[1]); m=re.search(r'sec sync: ([\d.]+) \.\. ([\d.]+)',on)
if abs(a/volts-1)>0.04: bad.append(f'amplitude {a}')
if r>3.5: bad.append(f'residual {r}')
if not m or float(m[1])<125 or float(m[2])>135: bad.append('secondary link')
print('STEP',volts,'V:', 'as expected' if not bad else 'LOOK '+str(bad)); sys.exit(bool(bad))

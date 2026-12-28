#!/usr/bin/env python3
"""Grandpa: the original CorpseGPS narrator (a blend of licensed Kokoro voices, not a real person).

  python3 grandpa_voice.py lines.csv out/            CSV or TSV with columns id,text -> out/<id>.wav (48 kHz mono)
  python3 grandpa_voice.py lines.csv out/ --shard 2/8   render one eighth of the list (for parallel cloud jobs)
  python3 grandpa_voice.py --say "Some text." test.wav

Existing files are skipped, so a stopped run can continue. Models download on first use to $KOKORO_DIR (default ./models).
Kokoro-82M is Apache 2.0; include its license when sharing the model itself.
In text, {Name} keeps standard pronunciation: use it for names that sound muddy with the accent."""
import csv,os,pathlib,re,sys,urllib.request
import numpy as np,parselmouth,soundfile as sf,soxr
from parselmouth.praat import call
from scipy.ndimage import maximum_filter1d,minimum_filter1d,uniform_filter1d
from scipy.signal import butter,sosfiltfilt
SR,RATE=24000,48000
URL="https://github.com/thewh1teagle/kokoro-onnx/releases/download/model-files-v1.0/"
REF=101.0      # his pitch before deepening, Hz (measured on whole stories; keeps every line at the same depth)
TARGET=70      # median pitch after deepening
CFG=dict(voices={"am_onyx":.62,"am_santa":.28,"bm_lewis":.10},speed=.92,
 tremor_semitones=.26,wander_semitones=.34,shimmer_db=.9,rasp=0,breath_db=None,
 warmth_db=1.2,presence_db=.3,treble_db=-3,lufs=-23,rate=48000,seed=11)
def noise(n,lo,hi,sr,rng):
    """Slow random curve, unit variance."""
    fs=max(20*hi,200);m=int(n/sr*fs)+400
    v=sosfiltfilt(butter(2,[lo,hi],'band',fs=fs,output='sos'),rng.standard_normal(m))[200:]
    v/=v.std();return np.interp(np.arange(n)/sr,np.arange(len(v))/fs,v)
def trim(a):
    n=SR//100;env=np.array([np.sqrt((a[i:i+n]**2).mean()) for i in range(0,len(a),n)])
    on=np.where(env>env.max()*.008)[0]
    a=a[max(0,on[0]*n-int(.03*SR)):(on[-1]+1)*n+int(.06*SR)].astype(float)   # keeps final t, d, ts
    m=int(.004*SR);a[:m]*=np.linspace(0,1,m);f=int(.02*SR);a[-f:]*=np.linspace(1,0,f);return a
def style(k,c):
    t=sum(c['voices'].values());return sum(k.get_voice_style(v)*(w/t) for v,w in c['voices'].items()).astype(np.float32)
def accent(p):
    """Older Southern African American pronunciation, kept light: sounds only, never spelling or grammar."""
    p=re.sub(r'aɪ(?=[bdɡvðzʒmnŋlɹ])','aː',p)                # mind, smiling (not life, night, right)
    p=re.sub(r'aɪ(?=[ ,.?!]|$)','aː',p)                      # my, why
    p=re.sub(r'ɪŋ(?=[ ,.?!]|$)','ɪn',p)                       # mornin', watchin'
    p=re.sub(r'ɚ(?=[ ,.?!]|$|z|d)','ə',p)                     # grandmother, quarter
    p=re.sub(r'(ɔː?|ɑː|oː|ʊ)ɹ(?=[ ,.?!bdfklmnpstvzʃʒθð]|$)',lambda m:{'ʊ':'ɔː','oː':'oː','ɔ':'ɔː'}.get(m[1],m[1]),p)
    return re.sub(r'ɛ(?=[nm])','ɪ',p)                         # fence, ten
NAMES={'wˈɛlɛsli':'wˈɛlzli','nˈiːdæm':'nˈiːdəm'}
def phon(k,text,soft=True):
    """*word* = let its stressed vowel linger slightly;  {word} = Southern pronunciation."""
    out=[]
    for part in re.split(r'(\*[^*]+\*|\{[^}]+\})',text):
        if not part.strip():continue
        mark=part[0] if part[0] in'*{' else ''
        p=k.tokenizer.phonemize(part.strip('*{}').strip(),'en-us').strip()
        for x,y in NAMES.items():p=p.replace(x,y)
        if mark=='*':
            p=re.sub(r'(ˈ(?:[iuɔɑɜ]|[eo]ɪ|oʊ|[aɛɪʊʌæ]+))(?!ː)',r'\1ː',p,count=1)
        out.append(accent(p) if soft and mark!='{' else p)      # {names} keep standard pronunciation
    s=' '.join(out);s=re.sub(r'\s+([,.?!…])',r'\1',s);return s
def say(k,ph,c,speed,st):
    # Kokoro picks style by input length and its short-input rows are unreliable, so use a longer row
    row=min(max(len(ph),70),509);st=np.repeat(st[row:row+1],510,0)
    a,_=k.create(ph,voice=st,speed=float(speed),is_phonemes=True,trim=False);return trim(a)
def age(x,c,rng):
    n=len(x);t=np.arange(n)
    # pitch unsteadiness by tiny playback-rate drift (well under 2%, so timing is unchanged to the ear)
    st=c['tremor_semitones']*noise(n,3.5,7,SR,rng)+c['wander_semitones']*noise(n,.3,1.5,SR,rng)
    pos=np.cumsum(2**(np.clip(st,-.8,.8)/12));pos*=(n-1)/pos[-1];x=np.interp(pos,t,x)
    env=np.sqrt(np.maximum(uniform_filter1d(x**2,int(.02*SR)),0))
    if c['rasp']:
        body=bp(x,90,2600,SR);x=x+c['rasp']*body*np.clip(noise(n,28,75,SR,rng),-2,2)*.8
    x*=10**(c['shimmer_db']*noise(n,2,9,SR,rng)/20)
    if c['breath_db'] is None:return x      # no added noise of any kind
def eq(x,sr,kind,f0,db,q=.8):
    X=np.fft.rfft(x);f=np.fft.rfftfreq(len(x),1/sr)+1e-9
    g=np.exp(-.5*(np.log2(f/f0)/q)**2) if kind=='peak' else 1/(1+(f0/f)**4)
    return np.fft.irfft(X*10**(db*g/20),len(x))
def deepen(x,r,ref=REF,target=TARGET,size=.95,spread=.8,lo=57,hi=88):
    """Lower the voice without stretching: slight larger-throat shift + pitch remap, original length kept."""
    n=len(x);y=soxr.resample(x,int(r*size),r,'VHQ') if size!=1 else x
    s=parselmouth.Sound(y,r);m=call(s,'To Manipulation',.005,50,280);t=call(m,'Extract pitch tier');N=call(t,'Get number of points')
    if N:
        o=call('Create PitchTier','p',0,s.duration)
        for i in range(1,N+1):
            h=call(t,'Get value at index',i)/size
            v=target*(h/ref)**spread
            v=lo+2.5*np.log1p(np.exp((v-lo)/2.5)) ; v=hi-3*np.log1p(np.exp((hi-v)/3))
            call(o,'Add point',call(t,'Get time from index',i),float(v))
        call([m,o],'Replace pitch tier')
    d=call('Create DurationTier','d',0,s.duration);call(d,'Add point',0,n/len(y));call([m,d],'Replace duration tier')
    z=call(m,'Get resynthesis (overlap-add)').values[0];z=z[:n];return np.pad(z,(0,n-len(z)))

def load():
    from kokoro_onnx import Kokoro
    d=pathlib.Path(os.environ.get('KOKORO_DIR','models'));d.mkdir(parents=True,exist_ok=True)
    for f in('kokoro-v1.0.onnx','voices-v1.0.bin'):
        if not (d/f).exists():
            urllib.request.urlretrieve(URL+f,d/(f+'.part'));(d/(f+'.part')).rename(d/f)
    return Kokoro(str(d/'kokoro-v1.0.onnx'),str(d/'voices-v1.0.bin'))

def line(k,st,text,seed):
    """One finished line: clauses joined with real pauses, aged, deepened, levelled. Returns 48 kHz mono."""
    c,rng=CFG,np.random.default_rng(seed);parts=[p for p in re.split(r'(?<=[,;:])\s+',text.strip()) if p]
    merged=[]
    for p in parts:                                   # never speak a one-word scrap by itself
        if merged and (len(p.split())<3 or len(merged[-1].split())<3):merged[-1]+=' '+p
        else:merged.append(p)
    o=[]
    for i,p in enumerate(merged):
        o.append(age(say(k,phon(k,p),c,c['speed'],st),c,rng))
        if i<len(merged)-1:o.append(np.zeros(int(rng.uniform(.16,.30)*SR)))
    x=soxr.resample(np.concatenate(o),SR,RATE,'VHQ')
    z=deepen(x,RATE)
    for q in(('peak',190,c['warmth_db']),('peak',2700,c['presence_db']),('high',6500,c['treble_db']-1.5)):z=eq(z,RATE,*q)
    live=maximum_filter1d((np.abs(x)>2e-4).astype(float),int(.03*RATE));g=uniform_filter1d(live,int(.012*RATE));g[g<1e-6]=0;z=z*g
    n=480;e=np.array([np.sqrt((z[i:i+n]**2).mean()) for i in range(0,len(z),n)]);z*=.1/np.sqrt((e[e>e.max()*.1]**2).mean())
    a=minimum_filter1d(np.minimum(1,.84/np.maximum(np.abs(z),1e-9)),385);return z*uniform_filter1d(a,192)

def main():
    a=sys.argv[1:]
    if len(a)<2:sys.exit(__doc__)
    k=load();st=style(k,CFG)
    if a[0]=='--say':sf.write(a[2],line(k,st,a[1],1),RATE,subtype='PCM_16');return
    raw=open(a[0],encoding='utf-8').read().lstrip('# ');rows=list(csv.DictReader(raw.splitlines(),delimiter='\t' if '\t' in raw.split('\n')[0] else ',',quoting=csv.QUOTE_NONE if '\t' in raw.split('\n')[0] else csv.QUOTE_MINIMAL))
    if '--shard' in a:
        i,n=map(int,a[a.index('--shard')+1].split('/'));rows=rows[i-1::n]
    out=pathlib.Path(a[1]);out.mkdir(parents=True,exist_ok=True);bad=0
    for r in rows:
        f=out/(re.sub(r'[^\w.-]','_',r['id'])+'.wav')
        if f.exists():continue
        try:
            z=line(k,st,r['text'],sum(map(ord,r['id'])));t=f.with_suffix('.part.wav');sf.write(t,z,RATE,subtype='PCM_16');t.rename(f)
        except Exception as e:bad+=1;print('FAILED',r['id'],e,file=sys.stderr)
    print(len(rows),'lines,',bad,'failed');sys.exit(bool(bad))
if __name__=='__main__':main()

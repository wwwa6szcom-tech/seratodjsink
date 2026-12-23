"""Read-only metadata and bounded spectral analysis; never alters audio."""
from __future__ import annotations
import json, re, shutil, subprocess, sys
from pathlib import Path
import numpy as np
from .core import Track, UNKNOWN, camelot, classify_text, classify_many, positive_bpm, path_key, MAJOR, MINOR

def executable(name):
    if getattr(sys,"frozen",False):
        # The PyInstaller helper is relocatable and never relies on PATH/Homebrew.
        bundled=Path(sys._MEIPASS)/name
        if bundled.is_file():
            return str(bundled)
        raise RuntimeError(f"DJ NB 安装包缺少 {name}，请重新下载完整安装包")
    found=shutil.which(name)
    if found: return found
    for base in ("/opt/homebrew/bin","/usr/local/bin","/opt/local/bin"):
        p=Path(base)/name
        if p.is_file(): return str(p)
    raise RuntimeError(f"没有找到 {name}；请安装 FFmpeg (brew install ffmpeg)")

def run(args,timeout=60):
    p=subprocess.run(args,stdout=subprocess.PIPE,stderr=subprocess.PIPE,timeout=timeout,check=False)
    if p.returncode: raise RuntimeError(p.stderr.decode("utf-8",errors="replace")[-400:].strip() or "音频读取失败")
    return p.stdout

def metadata(path):
    data=json.loads(run([executable("ffprobe"),"-v","error","-show_format","-show_streams","-of","json",str(path)],25))
    tags={}
    for stream in data.get("streams",[]):
        if stream.get("codec_type")=="audio": tags.update({k.lower():str(v) for k,v in stream.get("tags",{}).items()})
    tags.update({k.lower():str(v) for k,v in data.get("format",{}).get("tags",{}).items()})
    try: duration=max(0.,float(data.get("format",{}).get("duration",0)))
    except (ValueError,TypeError): duration=0.
    return tags,duration

def decode(path,duration=60,sr=22050,start=0):
    raw=run([executable("ffmpeg"),"-nostdin","-v","error","-ss",str(start),"-i",str(path),"-t",str(duration),"-vn","-ac","1","-ar",str(sr),"-f","f32le","pipe:1"],100)
    return np.frombuffer(raw,dtype="<f4").copy()

def features(y,sr=22050):
    # Bounded STFT, spectral flux onset, tempo autocorrelation, chroma template.
    y=np.nan_to_num(np.asarray(y,dtype=np.float32))
    if len(y)<sr*4 or float(np.max(np.abs(y)))<1e-5: return 0.,"",-1.
    frame=2048; hop=256
    chunks=np.lib.stride_tricks.sliding_window_view(y,frame)[::hop]
    spec=np.abs(np.fft.rfft(chunks*np.hanning(frame),axis=1)).astype(np.float32)
    freqs=np.fft.rfftfreq(frame,1/sr)
    bands=np.log1p(spec[:,(freqs>=40)&(freqs<=8500)])
    onset=np.maximum(0,np.diff(bands,axis=0)).mean(axis=1)
    onset=onset-float(onset.mean())
    bpm=0.
    if float(np.std(onset))>1e-5:
        n=len(onset)
        f=np.fft.rfft(onset,n=2*n)
        ac=np.fft.irfft(f*f.conjugate())[:n]
        ac=ac/np.maximum(1,np.arange(n,0,-1)); ac/=max(1e-9,ac[0])
        lo=max(2,int(sr/hop*60/190)); hi=min(n-2,int(sr/hop*60/58))
        candidates=[i for i in range(lo,hi+1) if ac[i]>=ac[i-1] and ac[i]>=ac[i+1]]
        if candidates:
            def quality(i):
                tempo=60*sr/hop/i
                return ac[i]*(1+0.07*(80<=tempo<=155)) + (.12*max(0,ac[2*i]) if 2*i<n else 0)
            i=max(candidates,key=quality)
            if ac[i]>=.12:
                left,mid,right=ac[i-1:i+2]; denom=left-2*mid+right
                interp=float(np.clip(.5*(left-right)/denom,-.5,.5)) if abs(denom)>1e-9 else 0
                bpm=round(60*sr/hop/(i+interp),1)
    # Aggregate prominent local spectral peaks; skip percussion-heavy frames by using median spectra.
    tone=np.median(spec,axis=0)
    chroma=np.zeros(12,dtype=float)
    for j in range(2,len(freqs)-1):
        if not 65<=freqs[j]<=3500 or tone[j]<=tone[j-1] or tone[j]<tone[j+1]: continue
        a,b,c=np.log(np.maximum(tone[j-1:j+2],1e-9)); denom=a-2*b+c
        shift=np.clip(.5*(a-c)/denom,-.5,.5) if abs(denom)>1e-9 else 0
        hz=(j+shift)*sr/frame
        pitch=int(round(69+12*np.log2(hz/440)))%12
        chroma[pitch]+=float(tone[j])**.8
    key=""
    if chroma.sum()>1e-5 and np.std(chroma)>1e-6:
        # Krumhansl-Schmuckler profiles; pitch class 0 = C.
        pmaj=np.array([6.35,2.23,3.48,2.33,4.38,4.09,2.52,5.19,2.39,3.66,2.29,2.88])
        pmin=np.array([6.33,2.68,3.52,5.38,2.60,3.53,2.54,4.75,3.98,2.69,3.34,3.17])
        scores=sorted([(float(np.corrcoef(chroma,np.roll(profile,i))[0,1]), codes[i]) for profile,codes in [(pmaj,MAJOR),(pmin,MINOR)] for i in range(12)],reverse=True)
        if scores[0][0]>.55 and scores[0][0]-scores[1][0]>.025: key=scores[0][1]
    rms=float(np.sqrt(np.mean(y*y)))
    # Relative intensity proxy only (not perceptual loudness).
    energy=round(float(np.clip((20*np.log10(max(rms,1e-6))+45)/40,0,1)),3)
    return bpm,key,energy

def analyze(path,source="本地",hints=None,previous=None,model=None):
    p=Path(path); hints=hints or {}
    s=p.stat()
    t=Track(path_key(p),title=p.stem,source=source,mtime=s.st_mtime_ns,size=s.st_size)
    if previous and previous.manual_genre:
        t.genre,t.genre_source,t.manual_genre=previous.genre,previous.genre_source,True
        t.genre_tags=previous.genre_tags or [previous.genre]
    try:
        tags,duration=metadata(p)
    except Exception as e:
        tags,duration={},0.; t.error=f"标签读取失败：{e}"
    def get(*keys):
        return next((str(tags[k]) for k in keys if tags.get(k)), "")
    t.title=get("title") or str(hints.get("title") or p.stem)
    t.artist=get("artist","album_artist") or str(hints.get("artist") or "")
    t.bpm=positive_bpm(get("bpm","tbpm","tempo","tmpo"))
    if t.bpm: t.bpm_source="文件标签"
    if not t.bpm:
        t.bpm=positive_bpm(hints.get("bpm"))
        if t.bpm: t.bpm_source="Serato"
    t.key=camelot(get("initialkey","key","tkey"))
    if t.key: t.key_source="文件标签"
    if not t.key:
        t.key=camelot(hints.get("key"))
        if t.key: t.key_source="Serato"
    if not t.manual_genre:
        for label,origin in [(get("genre"),"文件标签"),(str(hints.get("genre") or ""),"Serato"),(" / ".join(p.parts[-4:-1]),"文件夹推断")]:
            genre=classify_text(label)
            if genre!=UNKNOWN:
                t.genre,t.genre_source=genre,origin
                t.genre_tags=classify_many(label)
                break
    try:
        start=min(45.,max(0.,duration*.15))
        samples=decode(p,60,22050,start)
        b,k,e=features(samples)
        if not t.bpm and b: t.bpm,t.bpm_source=b,"音频估算"
        if not t.key and k: t.key,t.key_source=k,"音频估算"
        t.energy=e
        if not t.manual_genre and model and t.genre==UNKNOWN:
            label,prob=model.predict(p,duration)
            if label!=UNKNOWN:
                t.genre,t.genre_source=label,f"AI 预测 {prob:.0%}"
                t.genre_tags=[label]
    except Exception as e:
        t.error=(t.error+"；" if t.error else "")+f"音频/模型分析失败：{str(e)[:180]}"
    return t

def bundled_model():
    if getattr(sys,"frozen",False):
        # The model is an optional signed resource outside the frozen Python runtime.
        model=Path(sys.executable).parent.parent/"Resources"/"AIModel"
        if (model/"model.safetensors").is_file() and (model/"config.json").is_file():
            return str(model)
    return None

class LocalGenreModel:
    """Local model folder only. No download, remote code or audio transmission."""
    def __init__(self, folder):
        import torch
        from transformers import AutoFeatureExtractor, AutoModelForAudioClassification
        self.torch=torch
        self.extractor=AutoFeatureExtractor.from_pretrained(str(folder),local_files_only=True,trust_remote_code=False)
        self.model=AutoModelForAudioClassification.from_pretrained(str(folder),local_files_only=True,trust_remote_code=False,use_safetensors=True)
        self.model.eval()
        torch.set_num_threads(min(2,torch.get_num_threads()))
    def predict(self,path,duration):
        scores={}
        for start in [max(0.,duration*.25),max(0.,duration*.55)]:
            y=decode(path,10,16000,start)
            if not len(y): continue
            inputs=self.extractor(y,sampling_rate=16000,return_tensors="pt")
            with self.torch.inference_mode():
                logits=self.model(**inputs).logits[0]
                probs=self.torch.sigmoid(logits).tolist()
            section={}
            for idx,prob in enumerate(probs):
                label=classify_text(self.model.config.id2label.get(idx,""))
                if label!=UNKNOWN: section[label]=max(section.get(label,0.),prob)
            for label,prob in section.items(): scores[label]=scores.get(label,0.)+prob/2
        if not scores: return UNKNOWN,0.
        label,prob=max(scores.items(),key=lambda item:item[1])
        return (label,prob) if prob>=.35 else (UNKNOWN,prob)

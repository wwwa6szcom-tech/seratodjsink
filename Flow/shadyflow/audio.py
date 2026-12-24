"""Read-only metadata and bounded spectral analysis; never alters audio."""
from __future__ import annotations
import hashlib, json, re, shutil, subprocess, sys
from dataclasses import replace
from pathlib import Path
import numpy as np
from .core import Track, GENRES, UNKNOWN, camelot, classify_text, classify_many, positive_bpm, path_key, MAJOR, MINOR, pack_embedding, unpack_embedding, same_audio_model

from .genre import ast_label, ast_choice, style_evidence, STYLE_VERSION, style_analysis_complete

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
    if previous and previous.mtime==s.st_mtime_ns and previous.size==s.st_size:
        t.audio_embedding,t.embedding_model,t.ai_error=previous.audio_embedding,previous.embedding_model,previous.ai_error
        t.style_analysis_version,t.style_model_genre,t.style_model_score=previous.style_analysis_version,previous.style_model_genre,previous.style_model_score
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
        for label,origin in [(get("genre"),"文件标签"),(str(hints.get("genre") or ""),"Serato")]:
            genre=classify_text(label)
            if genre!=UNKNOWN:
                t.genre,t.genre_source=genre,origin
                t.genre_tags=classify_many(label)
                break
        if t.genre==UNKNOWN:
            evidence=style_evidence(t)
            if evidence.genre!=UNKNOWN:
                t.genre,t.genre_source,t.genre_tags=evidence.genre,evidence.source,list(evidence.tags)
    try:
        start=min(45.,max(0.,duration*.15))
        samples=decode(p,60,22050,start)
        b,k,e=features(samples)
        if not t.bpm and b: t.bpm,t.bpm_source=b,"音频估算"
        if not t.key and k: t.key,t.key_source=k,"音频估算"
        t.energy=e
    except Exception as e:
        t.error=(t.error+"；" if t.error else "")+f"音频分析失败：{str(e)[:180]}"
    if model:
        t=analyze_ai(t,model,duration)
    return t

def analyze_ai(track,model,duration=None):
    """Add local audio-model analysis without overwriting existing/user-edited metadata."""
    t=replace(track)
    identity=getattr(model,"identity","")
    if style_analysis_complete(t,identity): return t
    try:
        if duration is None:
            try: _,duration=metadata(t.path)
            except Exception: duration=0.
        if not hasattr(model,"analyze_content"):
            # Compatibility with a legacy classification-only model.
            if not t.manual_genre and (t.genre==UNKNOWN or "文件夹" in t.genre_source):
                label,prob=model.predict(t.path,duration)
                if label!=UNKNOWN:
                    t.genre,t.genre_source=label,f"AI AudioSet 模型分数 {prob:.0%}"
                    t.genre_tags=[label]
            return t
        label,prob,embedding=model.analyze_content(t.path,duration)
        if not unpack_embedding(embedding) or not identity: raise RuntimeError("模型未生成可用的音频特征 / no usable audio feature")
        if label not in GENRES: label=UNKNOWN
        if not np.isfinite(prob) or not 0<=prob<=1:label,prob=UNKNOWN,0.
        t.style_analysis_version,t.style_model_genre,t.style_model_score=STYLE_VERSION,label,float(prob)
        if not t.manual_genre and (t.genre==UNKNOWN or "文件夹" in t.genre_source or t.genre_source.startswith("AI")):
            if label!=UNKNOWN:
                t.genre,t.genre_source=label,f"AI AudioSet 模型分数 {prob:.0%}"
                t.genre_tags=[label]
            elif t.genre_source.startswith("AI"):
                t.genre,t.genre_source,t.genre_tags=UNKNOWN,"待识别",[]

        t.audio_embedding,t.embedding_model,t.ai_error=embedding,identity,""
    except Exception as e:
        # Old features are retained if present, but never attributed to the new model.
        t.ai_error=f"AI 分析失败 / AI analysis failed: {str(e)[:180]}"
    return t

def model_fingerprint(folder):
    """Use the actual local weight and configuration bytes, not the folder name."""
    folder=Path(folder)
    weights=sorted(folder.glob("*.safetensors"))
    if not weights: raise ValueError("Local safetensors model weights not found")
    h=hashlib.sha256(b"djnb-ast-clip-embedding-v1")
    for p in [folder/"config.json",folder/"preprocessor_config.json",*weights]:
        if not p.is_file(): raise ValueError(f"Local model file missing: {p.name}")
        h.update(p.name.encode("utf-8")+b"\0")
        with p.open("rb") as f:
            for block in iter(lambda:f.read(1024*1024),b""): h.update(block)
        h.update(b"\0")
    return "ast-clip-v1:"+h.hexdigest()

def bundled_model():
    if getattr(sys,"frozen",False):
        # The model is an optional signed resource outside the frozen Python runtime.
        model=Path(sys.executable).parent.parent/"Resources"/"AIModel"
        if (model/"model.safetensors").is_file() and (model/"config.json").is_file():
            return str(model)
    return None

class LocalGenreModel:
    """Local AST: same two passes for genre scores and content embeddings.

    No download, remote code or audio transmission. The generic AudioSet model
    provides a learned sound representation, not a dedicated DJ transition model.
    """
    def __init__(self, folder):
        import torch
        from transformers import AutoFeatureExtractor, AutoModelForAudioClassification
        self.torch=torch
        self.identity=model_fingerprint(folder)
        self.extractor=AutoFeatureExtractor.from_pretrained(str(folder),local_files_only=True,trust_remote_code=False)
        self.model=AutoModelForAudioClassification.from_pretrained(str(folder),local_files_only=True,trust_remote_code=False,use_safetensors=True)
        if self.model.config.model_type!="audio-spectrogram-transformer":
            raise ValueError("Content recommendation requires a local AST checkpoint")
        self.model.eval()
        torch.set_num_threads(min(2,torch.get_num_threads()))
    def analyze_content(self,path,duration):
        scores={}; vectors=[]; count=0
        duration=max(0.,float(duration or 0.))
        # Use two bounded excerpts, clamped for short audio. No full-track model pass.
        starts=sorted({max(0.,min(duration-10.,duration*f)) for f in (.25,.55)})
        for start in starts:
            y=decode(path,10,16000,start)
            if len(y)<8000 or not np.isfinite(y).all() or np.max(np.abs(y))<1e-5: continue
            inputs=self.extractor(y,sampling_rate=16000,return_tensors="pt")
            with self.torch.inference_mode():
                out=self.model(**inputs,output_hidden_states=True,return_dict=True)
                probs=self.torch.sigmoid(out.logits[0]).tolist()
                # Average AST's two special tokens from the final encoder
                # hidden layer; these are learned audio features, not genre probabilities.
                vector=out.hidden_states[-1][0,:2].mean(dim=0).detach().cpu().float().numpy()
                del out
            norm=float(np.linalg.norm(vector))
            if np.isfinite(vector).all() and norm>1e-12: vectors.append(vector/norm)
            section={};count+=1
            for idx,prob in enumerate(probs):
                label=ast_label(self.model.config.id2label.get(idx,""))
                if label!=UNKNOWN: section[label]=max(section.get(label,0.),prob)
            for label,prob in section.items(): scores[label]=scores.get(label,0.)+prob
        embedding=pack_embedding(np.mean(vectors,axis=0)) if vectors else ""
        label,prob=ast_choice(scores,count)
        return label,prob,embedding
    def predict(self,path,duration):
        # Retain the old two-value API for existing callers.
        label,prob,_=self.analyze_content(path,duration)
        return label,prob

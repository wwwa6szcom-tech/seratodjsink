"""Pure data, harmonic-mixing rules and local persistence."""
from __future__ import annotations
from dataclasses import dataclass, asdict, field
from pathlib import Path
import base64, binascii, json, math, os, re, tempfile, unicodedata
from array import array

EXTS = {".mp3", ".wav", ".aif", ".aiff", ".flac", ".m4a", ".aac", ".ogg", ".opus", ".alac"}
UNKNOWN = "待确认"
GENRE_RULES = [
    ("Brazilian Funk", r"\b(?:baile[ -]?funk|brazilian[ -]?funk|funk carioca|funk brasileiro|favela funk|mandel[aã]o)\b"),
    ("Latin Trap", r"\b(?:latin[ -]?trap|trap latino|trap en espa[nñ]ol)\b"),
    ("Afro House", r"\bafro[ -]?house\b"),
    ("Afro Trap", r"\bafro[ -]?trap\b"),
    ("Moombahton", r"\bmoombah[ -]?ton\b"),
    ("K-pop", r"\bk[ -]?pop\b|\bkorean[ -]?pop\b|韩流|韩语流行"),
    ("Commercial Hip-Hop", r"\b(?:commercial|mainstream|club|pop)[ -]?(?:hip[ -]?hop|rap)\b"),
    ("G-Funk", r"\bg[ -]?funk\b"), ("Boom Bap", r"\bboom[ -]?bap\b"),
    ("Trap", r"\btrap\b"), ("Drill", r"\bdrill\b"),
    ("Jersey Club", r"\bjersey(?:[ -]club)?\b"), ("Baltimore Club", r"\bbaltimore[ -]club\b"),
    ("Afrobeats", r"\bafro[ -]?beats?\b|\bafropop\b"),
    ("Amapiano", r"\bamapiano\b"), ("Dancehall", r"\bdancehall\b|\bragga\b"),
    ("Reggaeton", r"\breggaet[oó]n\b|\bdembow\b"), ("Latin", r"\blatin\b|\bsalsa\b|\bbachata\b|\bmerengue\b"),
    ("R&B", r"\br\s*&\s*b\b|\brnb\b|rhythm and blues|\bneo[ -]?soul\b"),
    ("Hip-Hop", r"\bhip[ -]?hop\b|\brap\b|\bnew[ -]?school\b|\bold[ -]?school\b|嘻哈"),
    ("UK Garage", r"\buk garage\b|\b2[ -]?step\b|\bukg\b"),
    ("Drum & Bass", r"\bdrum (?:and|&) bass\b|\bdnb\b|\bd&b\b|\bjungle\b"),
    ("Techno", r"\btechno\b"), ("House", r"\bhouse\b"),
    ("Dubstep", r"\bdubstep\b"), ("EDM", r"\bedm\b|\belectronic\b|\bdance music\b|\btrance\b"),
    ("Disco / Funk", r"\bdisco\b|\bfunk\b"), ("Reggae", r"\breggae\b"),
    ("Soul", r"\bsoul\b"), ("Jazz", r"\bjazz\b"), ("Blues", r"\bblues\b"),
    ("Rock", r"\brock\b"), ("Metal", r"\bmetal\b"), ("Pop", r"\bpop\b"),
    ("Country", r"\bcountry\b"), ("Classical", r"\bclassical\b"),
]
GENRES = [g for g,_ in GENRE_RULES] + [UNKNOWN]
def classify_many(text: str) -> list[str]:
    value=unicodedata.normalize("NFKC",str(text or "")).replace("_"," ").casefold()
    result=[genre for genre,pattern in GENRE_RULES if re.search(pattern,value)]
    # Compound scene names must not accidentally become a different style.
    if any(g in result for g in ("Brazilian Funk","G-Funk")) and "Disco / Funk" in result:
        result.remove("Disco / Funk")
    if "Afro House" in result and "House" in result:result.remove("House")
    if any(g in result for g in ("Afro Trap","Latin Trap")) and "Trap" in result:result.remove("Trap")
    if "K-pop" in result and "Pop" in result:result.remove("Pop")
    if "Commercial Hip-Hop" in result and "Pop" in result:result.remove("Pop")
    return result

def classify_text(text: str) -> str:
    return next(iter(classify_many(text)), UNKNOWN)

# Related grooves, not simply a common umbrella like "dance music".
FAMILIES = [
    {"Hip-Hop","Commercial Hip-Hop","G-Funk","Boom Bap","Trap","Drill","R&B","Latin Trap"},
    {"Jersey Club","Baltimore Club","Commercial Hip-Hop"},
    {"Jersey Club","Baltimore Club","UK Garage"},
    {"Afrobeats","Amapiano","Afro House"},
    {"Afro Trap","Afrobeats","Dancehall","Hip-Hop","Trap","Latin Trap"},
    {"Moombahton","Dancehall","Reggaeton","Latin","Brazilian Funk"},
    {"Moombahton","EDM","House"},
    {"K-pop","Pop","R&B","Commercial Hip-Hop"},
    {"Afrobeats","Dancehall","Reggaeton","Reggae"},
    {"Reggaeton","Latin","Latin Trap","Brazilian Funk"},
    {"Brazilian Funk","Jersey Club"},
    {"Afro House","House","EDM"},
    {"House","Techno"},
    {"UK Garage","House"},
    {"Drum & Bass","Dubstep"},
    {"R&B","Soul","Disco / Funk","Jazz","Pop"},
]
MAJOR = "8B 3B 10B 5B 12B 7B 2B 9B 4B 11B 6B 1B".split()
MINOR = "5A 12A 7A 2A 9A 4A 11A 6A 1A 8A 3A 10A".split()
NOTES = {"C":0,"C#":1,"DB":1,"D":2,"D#":3,"EB":3,"E":4,"F":5,"F#":6,"GB":6,"G":7,"G#":8,"AB":8,"A":9,"A#":10,"BB":10,"B":11,"CB":11,"FB":4,"E#":5,"B#":0}
def camelot(value: str) -> str:
    s = str(value or "").strip().replace("♯","#").replace("♭","b")
    if re.fullmatch(r"(?:[1-9]|1[0-2])[ABab]",s): return s.upper()
    match = re.fullmatch(r"([A-Ga-g][#bB]?)\s*(major|maj|minor|min|m|M)?",s)
    if not match: return ""
    note, mode = match.groups()
    n = NOTES.get(note.upper())
    return (MINOR if mode in ("m","min","minor") else MAJOR)[n] if n is not None else ""

def harmonic(a,b):
    a,b = camelot(a),camelot(b)
    if not a or not b: return 0.0,"调性未知"
    na,nb=int(a[:-1]),int(b[:-1])
    if a == b: return 1.0,"同调"
    if na == nb: return .95,"关系大小调"
    if a[-1] == b[-1] and (na-nb)%12 in (1,11): return .9,"相邻调"
    return 0.0,"非标准和声衔接"

def path_key(path):
    return unicodedata.normalize("NFC", os.path.abspath(os.path.expanduser(str(path))))

@dataclass
class Track:
    path: str
    title: str = ""
    artist: str = ""
    bpm: float = 0.
    key: str = ""
    genre: str = UNKNOWN
    genre_source: str = "未分类"
    bpm_source: str = ""
    key_source: str = ""
    energy: float = -1.
    source: str = "本地"
    mtime: int = 0
    size: int = 0
    manual_genre: bool = False
    error: str = ""
    genre_tags: list[str] = field(default_factory=list)
    # The optional model fingerprint prevents comparing different embedding spaces.
    audio_embedding: str = ""
    embedding_model: str = ""
    ai_error: str = ""
    style_analysis_version: str = ""
    style_model_genre: str = UNKNOWN
    style_model_score: float = 0.0
    @property
    def label(self): return f"{self.artist} – {self.title}" if self.artist else self.title

@dataclass
class Match:
    track: Track
    score: int
    delta: float | None
    speed: str
    reason: str
    ai_similarity: float | None = None

def positive_bpm(value):
    try:
        v = float(value)
        return v if math.isfinite(v) and 30 <= v <= 300 else 0.
    except (ValueError, TypeError): return 0.

def fit_bpm(current, candidate, double=True):
    if not positive_bpm(current) or not positive_bpm(candidate): return None, 1.
    factors = [1., .5, 2.] if double else [1.]
    factor = min(factors, key=lambda f: abs(candidate*f-current))
    return candidate*factor-current, factor

def genre_match(a,b):
    if UNKNOWN in (a,b) or not a or not b: return 0., "风格待确认"
    if a == b: return 1., "同风格"
    if any(a in group and b in group for group in FAMILIES): return .65, "近似风格"
    return .0, "跨风格"

def pack_embedding(values):
    """Quantize a finite audio feature vector to signed int8, preserving direction.

    One AST vector uses about 1 KB of base64 storage, not a large JSON float array.
    Cosine comparison normalizes the direction again after quantization.
    """
    try: vals = [float(x) for x in values]
    except (TypeError, ValueError, OverflowError): return ""
    if not (2 <= len(vals) <= 2048) or not all(math.isfinite(x) for x in vals): return ""
    scale=max(abs(x) for x in vals)
    if scale<=1e-12: return ""
    raw=array("b",[max(-127,min(127,round(127*(x/scale)))) for x in vals]).tobytes()
    return base64.b64encode(raw).decode("ascii")

def decode_embedding(encoded):
    if not isinstance(encoded,str) or not 4 <= len(encoded) <= 2732: return None
    try: raw=base64.b64decode(encoded,validate=True)
    except (binascii.Error, ValueError, TypeError): return None
    if not 2 <= len(raw) <= 2048 or raw.count(0)==len(raw): return None
    return raw

def unpack_embedding(encoded):
    raw=decode_embedding(encoded)
    if raw is None:return None
    vector=array("b",raw); norm=math.sqrt(sum(x*x for x in vector))
    return (vector,norm) if norm>0. else None

def same_audio_model(track, identity):
    """True only for a usable cached vector in the selected, exact model space."""
    return bool(identity and track.embedding_model==identity and unpack_embedding(track.audio_embedding))

def audio_similarity(current_vector, candidate_vector):
    """Angular similarity in [0,1]; not a probability or a beatmatch guarantee."""
    if not current_vector or not candidate_vector: return None
    a,an=current_vector; b,bn=candidate_vector
    if len(a)!=len(b): return None
    return max(0.,min(1.,sum(x*y for x,y in zip(a,b))/(an*bn)))

def recommend(current, tracks, limit=15, mode="平稳", tolerance=8., allow_double=True, played=(), use_ai=True, history_counts=None, check_files=True):
    out=[]; played=set(played)
    ref=unpack_embedding(current.audio_embedding) if use_ai and current.embedding_model else None
    for t in tracks:
        if t.path == current.path or t.path in played or (check_files and not os.path.isfile(t.path)): continue
        delta, factor=fit_bpm(current.bpm,t.bpm,allow_double)
        if delta is not None and abs(delta)>tolerance: continue
        if mode=="升速" and delta is not None and delta < -1.0: continue
        tempo=0. if delta is None else max(0.,1-abs(delta)/max(1.,tolerance))
        h,hr=harmonic(current.key,t.key); g,gr=genre_match(current.genre,t.genre)
        if mode=="跨风格": g=0.2 if gr=="同风格" else .75 if gr=="近似风格" else .5 if gr=="跨风格" else 0.
        energy=0.
        if current.energy>=0 and t.energy>=0:
            target=max(0.,min(1.,current.energy + (.16 if mode in ("升速","升能") else -.16 if mode=="降能" else 0.)))
            energy=max(0.,1.-abs(target-t.energy))
        # Tempo gating stays hard. Audio similarity re-ranks compatible choices,
        # including songs that have never been played. History is only a bounded auxiliary preference.
        base=(.40*tempo+.30*h+.15*g+.15*energy) if mode in ("升能","降能") else (.43*tempo+.32*h+.20*g+.05*energy)
        ai=None
        if ref and t.embedding_model==current.embedding_model:
            ai=audio_similarity(ref,unpack_embedding(t.audio_embedding))
        score=round(100*(.60*base+.40*ai if ai is not None else base))
        if not (delta is not None or h or g or (ai is not None and ai>0.)): continue
        speed = "半拍" if factor==.5 else "双拍" if factor==2 else "原速"
        reason = " · ".join(([f"Δ {delta:+.1f} BPM（{speed}）"] if delta is not None else ["BPM 未知"])+[hr,gr])
        if ai is not None:
            reason+=f" · AI 音频相似度 / audio similarity {ai:.0%}"
        else:
            reason+=" · 规则推荐 / rule-based"
        if mode in ("升能","降能") and current.energy>=0 and t.energy>=0:
            reason+=f" · 音量能量估计 {t.energy-current.energy:+.2f}"
        # Recent confirmed plays may break near-ties, never rescue a poor
        # musical match or bypass the tempo gate. Unplayed songs are not penalized.
        count=(history_counts or {}).get(t.path,0)
        if delta is not None and score>=60 and type(count) is int and count>0:
            bonus=min(100-score,min(3,count))
            if bonus:
                score+=bonus
                reason+=f" · 历史播放偏好 +{bonus}（辅助）"
        out.append(Match(t,score,delta,speed,reason,ai))
    return sorted(out,key=lambda m:(-m.score, 0 if m.ai_similarity is not None else 1, abs(m.delta) if m.delta is not None else 1000,m.track.label.casefold(),m.track.path))[:limit]

def discover(root):
    root=Path(root).expanduser()
    if root.is_file(): return [path_key(root)] if root.suffix.lower() in EXTS else []
    all_paths=[]
    for folder, dirs, files in os.walk(root,followlinks=False):
        dirs[:]=[d for d in dirs if not d.startswith(".") and d not in {"_Serato_","_Serato_Backup","node_modules"}]
        all_paths.extend(path_key(Path(folder)/f) for f in files if not f.startswith(".") and Path(f).suffix.lower() in EXTS)
    return sorted(set(all_paths))

def state_dir():
    return Path.home()/"Library"/"Application Support"/"SHADY DJ"/"Flow"

class Store:
    def __init__(self, folder=None):
        self.folder=Path(folder or state_dir()); self.file=self.folder/"library.json"
    def load(self):
        if not self.file.exists(): return {}
        data=json.loads(self.file.read_text(encoding="utf-8"))
        if data.get("schema")!=1: raise ValueError("缓存格式不兼容")
        tracks={d["path"]: Track(**d) for d in data["tracks"]}
        # Keep old schema-1 track records readable by earlier releases.
        # An optional side table holds the new AI values; an old reader ignores it.
        ai=data.get("audio_ai",{})
        for p,value in (ai.items() if isinstance(ai,dict) else ()):
            if p not in tracks or not isinstance(value,list) or len(value)!=3: continue
            model,embedding,error=value
            if isinstance(model,str) and isinstance(embedding,str) and isinstance(error,str):
                if model and decode_embedding(embedding):
                    tracks[p].embedding_model,tracks[p].audio_embedding=model,embedding
                tracks[p].ai_error=error
        styles=data.get("audio_style",{})
        for p,value in (styles.items() if isinstance(styles,dict) else ()):
            if p not in tracks or not isinstance(value,list) or len(value)!=3:continue
            version,label,score=value
            if isinstance(version,str) and label in GENRES and type(score) in (int,float) and math.isfinite(score) and 0<=score<=1:
                tracks[p].style_analysis_version=version
                tracks[p].style_model_genre=label
                tracks[p].style_model_score=float(score)
        return tracks
    def save(self, tracks):
        self.folder.mkdir(parents=True,exist_ok=True)
        with tempfile.NamedTemporaryFile(mode="w",encoding="utf-8",dir=self.folder,delete=False) as f:
            temporary=f.name
            try:
                records=[]; ai={}; styles={}
                for t in tracks.values():
                    d=asdict(t)
                    model=d.pop("embedding_model"); embedding=d.pop("audio_embedding"); error=d.pop("ai_error")
                    if (model and embedding) or error: ai[t.path]=[model,embedding,error]
                    version=d.pop("style_analysis_version"); label=d.pop("style_model_genre"); score=d.pop("style_model_score")
                    if version: styles[t.path]=[version,label,score]
                    records.append(d)
                json.dump({"schema":1,"tracks":records,"audio_ai":ai,"audio_style":styles},f,ensure_ascii=False,allow_nan=False)
                f.flush(); os.fsync(f.fileno())
            except BaseException:
                Path(temporary).unlink(missing_ok=True); raise
        try: os.replace(temporary,self.file)
        finally: Path(temporary).unlink(missing_ok=True)

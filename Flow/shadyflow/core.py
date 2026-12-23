"""Pure data, harmonic-mixing rules and local persistence."""
from __future__ import annotations
from dataclasses import dataclass, asdict, field
from pathlib import Path
import json, math, os, re, tempfile, unicodedata

EXTS = {".mp3", ".wav", ".aif", ".aiff", ".flac", ".m4a", ".aac", ".ogg", ".opus", ".alac"}
UNKNOWN = "待确认"
GENRE_RULES = [
    ("G-Funk", r"\bg[ -]?funk\b"), ("Boom Bap", r"\bboom[ -]?bap\b"),
    ("Trap", r"\btrap\b"), ("Drill", r"\bdrill\b"),
    ("Jersey Club", r"\bjersey(?: club)?\b"), ("Baltimore Club", r"\bbaltimore club\b"),
    ("Afrobeats", r"\bafro[ -]?beats?\b|\bafropop\b"),
    ("Amapiano", r"\bamapiano\b"), ("Dancehall", r"\bdancehall\b"),
    ("Reggaeton", r"\breggaet[oó]n\b"), ("Latin", r"\blatin\b|\bsalsa\b|\bbachata\b"),
    ("R&B", r"\br\s*&\s*b\b|\brnb\b|rhythm and blues|\bneo[ -]?soul\b"),
    ("Hip-Hop", r"\bhip[ -]?hop\b|\brap\b|\bnew[ -]?school\b|\bold[ -]?school\b|嘻哈"),
    ("UK Garage", r"\buk garage\b|\b2[ -]?step\b|\bukg\b"),
    ("Drum & Bass", r"\bdrum (?:and|&) bass\b|\bdnb\b|\bd&b\b"),
    ("Techno", r"\btechno\b"), ("House", r"\bhouse\b"),
    ("Dubstep", r"\bdubstep\b"), ("EDM", r"\bedm\b|\belectronic\b|\bdance music\b|\btrance\b"),
    ("Disco / Funk", r"\bdisco\b|\bfunk\b"), ("Reggae", r"\breggae\b"),
    ("Soul", r"\bsoul\b"), ("Jazz", r"\bjazz\b"), ("Blues", r"\bblues\b"),
    ("Rock", r"\brock\b"), ("Metal", r"\bmetal\b"), ("Pop", r"\bpop\b"),
    ("Country", r"\bcountry\b"), ("Classical", r"\bclassical\b"),
]
GENRES = [g for g,_ in GENRE_RULES] + [UNKNOWN]
def classify_many(text: str) -> list[str]:
    return [genre for genre, pattern in GENRE_RULES if re.search(pattern, text.replace("_"," ").casefold())]

def classify_text(text: str) -> str:
    return next(iter(classify_many(text)), UNKNOWN)

FAMILIES = [
    {"Hip-Hop","G-Funk","Boom Bap","Trap","Drill","R&B"},
    {"Jersey Club","Baltimore Club","UK Garage","House","EDM"},
    {"Afrobeats","Amapiano","Dancehall","Reggaeton","Latin","Reggae"},
    {"House","EDM","Techno","Dubstep","Drum & Bass","UK Garage"},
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
    @property
    def label(self): return f"{self.artist} – {self.title}" if self.artist else self.title

@dataclass
class Match:
    track: Track
    score: int
    delta: float | None
    speed: str
    reason: str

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

def recommend(current, tracks, limit=15, mode="平稳", tolerance=8., allow_double=True, played=()):
    out=[]; played=set(played)
    for t in tracks:
        if t.path == current.path or t.path in played or not os.path.isfile(t.path): continue
        delta, factor=fit_bpm(current.bpm,t.bpm,allow_double)
        if delta is not None and abs(delta)>tolerance: continue
        if mode=="升速" and delta is not None and delta < -1.0: continue
        tempo=0. if delta is None else max(0.,1-abs(delta)/max(1.,tolerance))
        h,hr=harmonic(current.key,t.key); g,gr=genre_match(current.genre,t.genre)
        if mode=="跨风格": g=0.2 if gr=="同风格" else .75 if gr=="近似风格" else .5 if gr=="跨风格" else 0.
        energy=0.
        if current.energy>=0 and t.energy>=0:
            target=min(1.,current.energy + (.10 if mode=="升速" else 0.))
            energy=max(0.,1.-abs(target-t.energy))
        score=round(100*(.43*tempo+.32*h+.20*g+.05*energy))
        if not (delta is not None or h or g): continue
        speed = "半拍" if factor==.5 else "双拍" if factor==2 else "原速"
        reason = " · ".join(([f"Δ {delta:+.1f} BPM（{speed}）"] if delta is not None else ["BPM 未知"])+[hr,gr])
        out.append(Match(t,score,delta,speed,reason))
    return sorted(out,key=lambda m:(-m.score, abs(m.delta) if m.delta is not None else 1000,m.track.label.casefold()))[:limit]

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
        return {d["path"]: Track(**d) for d in data["tracks"]}
    def save(self, tracks):
        self.folder.mkdir(parents=True,exist_ok=True)
        with tempfile.NamedTemporaryFile(mode="w",encoding="utf-8",dir=self.folder,delete=False) as f:
            temporary=f.name
            try:
                json.dump({"schema":1,"tracks":[asdict(t) for t in tracks.values()]},f,ensure_ascii=False,allow_nan=False)
                f.flush(); os.fsync(f.fileno())
            except BaseException:
                Path(temporary).unlink(missing_ok=True); raise
        try: os.replace(temporary,self.file)
        finally: Path(temporary).unlink(missing_ok=True)

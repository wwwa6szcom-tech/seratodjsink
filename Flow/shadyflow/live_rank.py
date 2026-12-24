"""Music-first native live ranking, using metadata and *cached* audio evidence.

Scores are compatibility estimates, not probabilities or a measured mix.
No audio is decoded or analyzed during a live set; no files are fetched.
"""
from __future__ import annotations
import math
import re
import unicodedata
from collections import Counter, deque
from functools import lru_cache
from dataclasses import dataclass

from .core import (Match, UNKNOWN, GENRES, fit_bpm, positive_bpm, camelot,
                   harmonic, genre_match, unpack_embedding, audio_similarity, classify_many)

# Explicit edition labels only when separated from the song title. Do not
# strip arbitrary parentheses or conflate unrelated songs with the same name.
_EDITION = re.compile(
    r"\b(?:remix|edit|version|mix|mashup|bootleg|rework|refix|remaster(?:ed)?|"
    r"instrumental|acapella|a cappella|extended|radio|clean|dirty|"
    r"intro|outro|original|club|transition|quick hit|short edit|"
    r"re-drum|redrum|re-dub|dub)\b|\b\d{2,3}\s*bpm\b", re.I
)
_SUFFIX = re.compile(r"\s*(?:\(([^()]*)\)|\[([^\[\]]*)\]|\{([^{}]*)\}|\s[-–—]\s+(.+))\s*$")
_FEAT_SUFFIX = re.compile(r"\s*[\[(](?:feat\.?|ft\.?|featuring)\s+[^)\]]+[\])]\s*$", re.I)
_ARTISTS = re.compile(r"\s*(?:/|;|\b(?:feat\.?|ft\.?|featuring|with|vs\.?)\s+|\s+[x×&+]\s+)\s*",re.I)
_NON_WORD = re.compile(r"[^\w]+",re.UNICODE)
_KNOWN_GENRES=frozenset(GENRES)-{UNKNOWN}


def normalized(value):
    return " ".join(_NON_WORD.sub(" ",unicodedata.normalize("NFKC",str(value or "")).casefold()).split())


def recording_identity(track):
    return _recording(str(track.title or ""),str(track.artist or ""))

def _recording(raw_title,raw_artist):
    title=unicodedata.normalize("NFKC",raw_title).strip().casefold()
    # Limit suffix stripping to a few explicit labels; no fuzzy title matching.
    for _ in range(4):
        previous=title
        title=_FEAT_SUFFIX.sub("",title)
        m=_SUFFIX.search(title)
        if m and _EDITION.search(next(part for part in m.groups() if part is not None)):
            title=title[:m.start()].rstrip()
        if title==previous: break
    title=normalized(title)
    return title,_artist_keys(raw_artist)

@lru_cache(maxsize=4096)
def _artist_keys(raw_artist):
    return frozenset(filter(None,map(normalized,_ARTISTS.split(raw_artist))))


def same_recording(a,b):
    # Unknown artists are not proof of sameness: require positive overlap, or
    # the exact normalized nonempty title plus both untagged artist fields.
    return bool(a[0] and a[0]==b[0] and ((a[1] & b[1]) or not a[1] and not b[1]))


def valid_energy(value):
    try:
        f=float(value)
        return f if math.isfinite(f) and 0<=f<=1 else None
    except (TypeError,ValueError):
        return None


def genres(track):
    primary=track.genre if isinstance(track.genre,str) and track.genre in _KNOWN_GENRES else ""
    raw=track.genre_tags if isinstance(track.genre_tags,list) else []
    tags=set(g for g in raw if isinstance(g,str) and g in _KNOWN_GENRES)
    if primary: tags.add(primary)
    # Explicit edit labels occasionally communicate more than an empty
    # genre tag: "(Amapiano Edit)" is useful, a title merely containing
    # "House" is not. Never classify from artist names or arbitrary titles.
    labelled=False
    if not tags:
        suffix=_SUFFIX.search(str(track.title or ""))
        if suffix:
            label=next(part for part in suffix.groups() if part is not None)
            if _EDITION.search(label):
                named=classify_many(label)
                if named:
                    primary=named[0];tags.update(named);labelled=True
    return primary,frozenset(tags),labelled


@lru_cache(maxsize=1024)
def _genre_score(a,b):
    x,xt,xlabel=a; y,yt,ylabel=b
    if not xt or not yt: return None,"风格待确认"
    peak=max(genre_match(i,j)[0] for i in xt for j in yt)
    primary=genre_match(x,y)[0] if x and y else peak
    # Explicit primary genre matters more than a noisy secondary tag.
    score=.7*primary+.3*peak
    reason=("同风格" if score>=.95 else "近似风格" if score>=.55 else "风格有差异" if score>0 else "跨风格")
    if xlabel or ylabel:
        score*=.82
        reason+="（显式 Edit 标签，待试听）"
    return score,reason


@lru_cache(maxsize=4096)
def _tempo_fit(current,candidate):
    return fit_bpm(current,candidate)

@lru_cache(maxsize=512)
def _key_fit(reference,value):
    key=camelot(value)
    if not reference or not key:return None,"调性未知"
    return harmonic(reference,key)


@dataclass
class Candidate:
    track: object
    identity: tuple
    delta: float | None
    factor: float
    pitch: float | None
    tempo: float
    key: float | None
    key_reason: str
    genre: float | None
    genre_reason: str
    energy: float | None
    energy_delta: float | None
    ai: float | None = None


def _cached_audio(current, candidates):
    ref=unpack_embedding(current.audio_embedding) if current.mtime and current.embedding_model else None
    if not ref: return
    usable=[c for c in candidates if c.track.mtime and c.track.embedding_model==current.embedding_model]
    if not usable: return
    # Only tempo-eligible candidates reach this point. Vectorized bounded
    # batches keep a 25k-entry local library responsive.
    try:
        import numpy as np
        from .core import decode_embedding
    except ImportError:
        for c in usable: c.ai=audio_similarity(ref,unpack_embedding(c.track.audio_embedding))
        return
    av,an=ref
    a=np.frombuffer(av,dtype=np.int8).astype(np.float32)
    for start in range(0,len(usable),512):
        rows=[]; members=[]
        for c in usable[start:start+512]:
            raw=decode_embedding(c.track.audio_embedding)
            if raw is not None and len(raw)==len(av):
                rows.append(np.frombuffer(raw,dtype=np.int8)); members.append(c)
        if not rows:continue
        mat=np.asarray(rows,dtype=np.float32)
        norms=np.sqrt(np.einsum("ij,ij->i",mat,mat))
        dots=np.einsum("ij,j->i",mat,a)
        values=np.clip(dots/(norms*an),0,1)
        for c,v in zip(members,values):
            # Match the old pure Python [0,1] cosine contract exactly.
            c.ai=float(v) if math.isfinite(float(v)) else None


def rank_live(current, tracks, mode="智能综合", history_counts=None):
    """Rank all eligible metadata first; caller verifies real local files."""
    reference_id=recording_identity(current)
    ref_genres=genres(current)
    ref_key=camelot(current.key)
    ref_bpm=positive_bpm(current.bpm)
    ref_energy=valid_energy(current.energy) if current.mtime else None
    energy_shift=.14 if mode=="升能" else -.14 if mode=="降能" else 0.
    target=max(0.,min(1.,ref_energy+energy_shift)) if ref_energy is not None else None
    history_counts=history_counts or {}
    prepared=[]
    for track in tracks:
        if track.path==current.path or not str(track.title or "").strip():continue
        candidate_bpm=positive_bpm(track.bpm)
        delta,factor=_tempo_fit(ref_bpm,candidate_bpm)
        pitch=None
        tempo=0.
        if delta is not None:
            pitch=(ref_bpm/(candidate_bpm*factor)-1)*100
            # The absolute BPM difference alone is misleading on half-tempo
            # music. Also bound the speed change actually required by the mix.
            if abs(delta)>8 or abs(pitch)>7.1:continue
            tempo=max(0.,1-abs(pitch)/7.5)
            if factor!=1.:tempo*=.78 # Beat-grid interpretation, not ordinary pitch match.
        identity=recording_identity(track)
        if same_recording(reference_id,identity):continue
        k,kr=_key_fit(ref_key,str(track.key or ""))
        g,gr=_genre_score(ref_genres,genres(track))
        energy_delta=energy=None
        e=valid_energy(track.energy) if track.mtime else None
        if target is not None and e is not None:
            energy_delta=e-ref_energy
            energy=max(0.,1-abs(e-target)/(.38 if mode=="平稳" else .48))
        prepared.append(Candidate(track,identity,delta,factor,pitch,tempo,k,kr,g,gr,energy,energy_delta))
    _cached_audio(current,prepared)
    matches=[]
    for c in prepared:
        # Preserve tempo/key safety and do not mistake semantic AST proximity
        # for a waveform beatmatch. Unknown evidence does not earn points.
        k,g,e=c.key or 0.,c.genre or 0.,c.energy or 0.
        # Reject metadata-free rows; AST alone can still be shown as
        # inspiration when tempo/key are unknown, with an explicit low cap.
        if c.delta is None and not (k or g or c.ai is not None and c.ai>.6):continue
        if c.ai is not None:
            # Raw embeddings can cluster: downweight middling similarity and
            # use it only alongside tempo, harmony, style and dynamics.
            audio=max(0.,min(1.,(c.ai-.40)/.60))
            score=28*c.tempo+23*k+16*g+9*e+24*audio
        else:
            # Rule-based is useful when no AST exists, but avoid scoring
            # unverified groove as strongly as fully analyzed music.
            score=.88*(39*c.tempo+29*k+22*g+10*e)
        if mode in ("升能","降能") and c.energy is not None:
            score-=6*(1-c.energy) # Closer to requested energy direction.
        cap=100
        if c.delta is None:cap=min(cap,43)
        if c.key is None:cap=min(cap,72)
        elif c.key==0:cap=min(cap,58)
        if c.genre is None:cap=min(cap,83)
        elif c.genre==0:cap=min(cap,68)
        if c.ai is not None and c.ai<.5:cap=min(cap,62)
        if c.factor!=1.:cap=min(cap,86)
        if c.energy is None:cap=min(cap,94)
        if c.pitch is not None and abs(c.pitch)>4:cap=min(cap,76)
        score=max(0,min(cap,round(score)))
        # A half/double-beat label alone is not support for matching groove.
        if c.factor!=1. and c.genre==0 and (c.ai is None or c.ai<.7):score=min(score,46)
        count=history_counts.get(c.track.path,0)
        bonus=min(cap-score,min(3,count)) if c.delta is not None and score>=60 and type(count) is int and count>0 else 0
        score+=bonus
        speed="半拍" if c.factor==.5 else "双拍" if c.factor==2 else "原速"
        if c.pitch is None: reason="BPM 未知，混合前核对"
        else:
            reason=f"Δ {c.delta:+.1f} BPM（{speed}） · 速度调整 {c.pitch:+.1f}%"
            if c.factor!=1.:reason+=" · 需确认半/双拍律动"
        reason+=" · "+c.key_reason+" · "+c.genre_reason
        if c.energy_delta is not None:reason+=f" · 音量能量估计 {c.energy_delta:+.2f}"
        if c.ai is None:reason+=" · 规则推荐 / rule-based（未比对音频）"
        else:reason+=f" · AI 音频相似度 / audio similarity {c.ai:.0%}"
        if bonus:reason+=f" · 历史播放偏好 +{bonus}（辅助）"
        if score<60:reason+=" · 备选，混合前试听"
        if score<40:continue
        matches.append((Match(c.track,score,c.delta,speed,reason,c.ai),c.identity))
    return sorted(matches,key=lambda pair:(-pair[0].score,0 if pair[0].ai_similarity is not None else 1,
        0 if pair[0].speed=="原速" else 1,abs(pair[0].delta) if pair[0].delta is not None else 1000,
        pair[0].track.label.casefold(),pair[0].track.path))


MAX_VERIFY_FILES=384

def verified_live_matches(ranked, verify, limit=24, stat_budget=MAX_VERIFY_FILES):
    """Verify unique recordings first, try alternative versions on failure.

    At most stat_budget real paths. A duplicate recording cannot crowd the
    shortlist. A small artist repeat penalty breaks near-ties, not musical
    suitability. Poor matches are not filler for an already useful list.
    """
    groups=[]
    group_keys={}
    for match,identity in ranked:
        title,artists=identity
        keys=[(title,a) for a in sorted(artists)] if artists else [(title,"")]
        existing=[group_keys[key] for key in keys if key in group_keys]
        idx=min(existing) if existing else None
        if idx is None:
            idx=len(groups); groups.append(deque())
        for key in keys:group_keys.setdefault(key,idx)
        groups[idx].append((match,identity))
    checks=0; accepted=[]; seen={}
    target=max(limit,limit*2)
    # Each group gets two immediate attempts, preventing a stale top copy
    # from hiding a valid remix/alternate copy. Remaining alternatives get
    # a second bounded pass only if useful choices are still insufficient.
    buckets={}
    for group in groups:
        buckets.setdefault(group[0][0].score,deque()).append(group)
    queue=deque(sorted(buckets,reverse=True))
    # Files may be offline in a cluster (one high-scoring genre/volume).
    # After 24 consecutive failures in a score tier, move to the next
    # tier. Retry deferred higher tiers only within the same total cap.
    while queue and checks<stat_budget and len(accepted)<target:
        score=queue.popleft();tier=buckets[score];fail_streak=0
        while tier and checks<stat_budget and len(accepted)<target and fail_streak<24:
            alternatives=tier.popleft();success=False;known_duplicate=False
            for _ in range(2):
                if not alternatives or checks>=stat_budget:break
                match,identity=alternatives.popleft()
                title,artists=identity
                known=seen.get(title,set())
                if known.intersection(artists or {""}):
                    known_duplicate=True;break
                checks+=1
                if verify(match.track):
                    accepted.append((match,identity))
                    seen.setdefault(title,set()).update(artists or {""})
                    success=True;fail_streak=0;break
                fail_streak+=1
            if not success and not known_duplicate and alternatives:
                # Remaining versions may have lower score; retry in their own tier.
                next_score=alternatives[0][0].score
                if next_score not in buckets:buckets[next_score]=deque()
                buckets[next_score].append(alternatives)
                if next_score!=score and next_score not in queue:queue.append(next_score)
        if tier:queue.append(score)
    # Avoid pushing incompatible/uncertain tracks when a workable set is
    # available. Sparse libraries still get clearly marked fallback options.
    good=[p for p in accepted if p[0].score>=60]
    if len(good)>=8:accepted=good
    counts=Counter(); selected=[]
    while accepted and len(selected)<limit:
        def adjusted(pair):
            m,identity=pair
            repeats=max((counts[a] for a in identity[1]),default=0)
            return m.score-min(8,4*repeats)
        index=max(range(len(accepted)),key=lambda i:(adjusted(accepted[i]),accepted[i][0].score,-i))
        match,identity=accepted.pop(index)
        selected.append(match)
        counts.update(identity[1])
    return selected

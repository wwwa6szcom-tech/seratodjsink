"""Music-first native live ranking, using metadata and *cached* audio evidence.

Scores are compatibility estimates, not probabilities or a measured mix.
No audio is decoded or analyzed during a live set; no files are fetched.
"""
from __future__ import annotations
import math
import re
import unicodedata
from collections import Counter, deque, defaultdict
from functools import lru_cache
from dataclasses import dataclass, replace

from .genre import style_evidence, edition_evidence, folder_tags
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

@lru_cache(maxsize=32768)
def _recording(raw_title,raw_artist):
    title=unicodedata.normalize("NFKC",raw_title).strip().casefold()
    # A trailing BPM can hide a real edition marker; remove it only if an
    # actual labeled suffix exists (never strip a plain numeric song title).
    trimmed=re.sub(r"\s+\d{2,3}(?:\.\d+)?(?:\s*bpm)?$","",title)
    if _SUFFIX.search(trimmed) and edition_evidence(raw_title).kind:title=trimmed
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
    return style_evidence(track)

@lru_cache(maxsize=4096)
def _genre_score(a,b):
    if not a.tags or not b.tags:return None,"风格待确认"
    x,xt=a.genre,a.tags;y,yt=b.genre,b.tags
    peak=max(genre_match(i,j)[0] for i in xt for j in yt)
    primary=genre_match(x,y)[0]
    score=.80*primary+.20*peak
    reason=("同风格" if score>=.95 else "近似风格" if score>=.55 else "风格有差异" if score>0 else "跨风格")
    if a.confidence=="low" or b.confidence=="low":
        score*=.65;reason+="（文件夹标签推断，待试听）"
    elif a.confidence=="medium" or b.confidence=="medium":
        score*=.88
        if "Edit" in a.source or "Edit" in b.source:reason+="（显式 Edit 标签，待试听）"
        else:reason+="（本地音频宽泛分类，待试听）"
    return score,reason

@lru_cache(maxsize=4096)
def _tempo_fit(current,candidate):
    return fit_bpm(current,candidate)

@lru_cache(maxsize=512)
def _key_fit(reference,value):
    key=camelot(value)
    if not reference or not key:return None,"调性未知"
    return harmonic(reference,key)


@dataclass(frozen=True)
class SetContext:
    # Newest first, positively qualified historical items. This is a style
    # and tempo hint, not a transport/master-output assertion.
    styles:tuple=()
    tempos:tuple=()
    crate_style:str=""
    count:int=0
    tempo_trend:int=0

def make_context(current,recent=(),crate=""):
    styles=[];tempos=[];seen=set();count=0
    reference=recording_identity(current)
    for t in recent:
        identity=recording_identity(t)
        # Keep genuine history elsewhere, but never let reloaded copies or
        # current-reference duplicates dominate the recent style window.
        key=(normalized(t.title),normalized(t.artist))
        if t.path==current.path or same_recording(reference,identity) or key in seen:continue
        if count>=5:break
        seen.add(key);count+=1
        style=genres(t)
        if style.tags:styles.append((count,style))
        bpm=positive_bpm(t.bpm)
        if bpm:tempos.append(bpm)
    # Accept only a positively supplied exact scene label. No membership
    # claim, no fuzzy crate name / directory inference.
    crate_hint=folder_tags(crate[:128]) if isinstance(crate,str) else ()
    ref=positive_bpm(current.bpm);trend=0
    # Trend is secondary; normalize a recent coherent tempo band onto the
    # current beat grid, abstain across abrupt tempo changes.
    if ref and len(tempos)>=3:
        v=[]
        for b in tempos[:4]:
            delta,factor=fit_bpm(ref,b);value=b*factor
            if abs(delta)/ref>.15:break
            v.append(value)
        if len(v)>=3:
            movement=v[0]-v[-1]
            # NEWEST first: increasing movement means set was building.
            if abs(movement)/ref>=.025:
                trend=1 if movement>0 else -1
    return SetContext(tuple(styles),tuple(tempos),crate_hint[0] if crate_hint else "",count,trend)

@lru_cache(maxsize=8192)
def _context_style(context,style):
    if not style.tags:return 0.,0,False
    numerator=denominator=0.;strong=0
    for age,recent in context.styles:
        weight=1./(1+.25*(age-1))
        if recent.confidence=="low":weight*=.55
        value=genre_match(recent.genre,style.genre)[0]
        numerator+=value*weight;denominator+=weight
        if value>=.65 and recent.confidence!="low" and style.confidence!="low":strong+=1
    affinity=numerator/denominator if denominator else 0.
    crate=bool(context.crate_style and style.genre==context.crate_style and style.confidence!="low")
    if crate:affinity=max(affinity,.80)
    return affinity,strong,crate

def _blocked_recordings(played):
    by_title=defaultdict(set)
    for t in played:
        title,artists=recording_identity(t)
        if title:by_title[title].update(artists or {""})
    return by_title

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
    exploration: bool = False
    context_fit: float = 0.
    context_support: int = 0
    crate_match: bool = False
    bridge: bool = False
    transition_entry: float|None = None
    transition_exit: float|None = None
    version_kind: str = ""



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


def rank_live(current, tracks, mode="智能综合", history_counts=None, expanded=False, transition_counts=None, recent=(), crate="", avoid_recordings=()):
    """Rank all eligible metadata first; caller verifies real local files."""
    reference_id=recording_identity(current)
    blocked=_blocked_recordings(avoid_recordings)
    context=make_context(current,recent,crate)
    has_context=bool(context.count>=2 and context.styles or context.crate_style)
    ref_genres=genres(current)
    ref_key=camelot(current.key)
    ref_bpm=positive_bpm(current.bpm)
    ref_energy=valid_energy(current.energy) if current.mtime else None
    energy_shift=.14 if mode=="升能" else -.14 if mode=="降能" else 0.
    target=max(0.,min(1.,ref_energy+energy_shift)) if ref_energy is not None else None
    history_counts=history_counts or {}
    transition_counts=transition_counts or {}
    prepared=[]
    for track in tracks:
        if track.path==current.path or not str(track.title or "").strip():continue
        candidate_bpm=positive_bpm(track.bpm)
        edition=edition_evidence(str(track.title or ""))
        transition_entry=transition_exit=None
        # Explicit directional transition labels can bridge tempo sections.
        # Never compare the exit BPM or raw tag as if it were the entry.
        # The title is not analyzed audio and remains audition-only.
        if ref_bpm and edition.entry_bpm and edition.exit_bpm:
            candidate_bpm=transition_entry=edition.entry_bpm;transition_exit=edition.exit_bpm
        delta,factor=_tempo_fit(ref_bpm,candidate_bpm)
        pitch=None
        exploration=False
        tempo=0.
        if delta is not None:
            pitch=(ref_bpm/(candidate_bpm*factor)-1)*100
            # The absolute BPM difference alone is misleading on half-tempo
            # music. Also bound the speed change actually required by the mix.
            # Absolute BPM differences scale badly across half/double time;
            # real speed adjustment is primary. Session-backed choices can
            # tolerate the observed ~10% band, but only as audition options.
            if abs(delta)>8 or abs(pitch)>7.1:
                if not expanded or abs(pitch)>16 or (abs(delta)>18 and not has_context):continue
                exploration=True
            tempo=max(0.,1-abs(pitch)/(16.5 if exploration else 7.5))
            if factor!=1.:tempo*=.78 # Beat-grid interpretation, not ordinary pitch match.
        identity=recording_identity(track)
        if same_recording(reference_id,identity):continue
        if blocked.get(identity[0],set()).intersection(identity[1] or {""}):continue
        k,kr=_key_fit(ref_key,str(track.key or ""))
        candidate_genres=genres(track)
        g,gr=_genre_score(ref_genres,candidate_genres)
        cfit,support,crate_match=_context_style(context,candidate_genres) if has_context else (0.,0,False)
        bridge=False
        bridge_evidence=(pitch is not None and abs(pitch)<=7.1 and
            (support>=2 or crate_match or transition_entry is not None))
        if mode!="跨风格" and ref_genres.tags and candidate_genres.tags:
            # Do not mistake an umbrella or incidental secondary tag for
            # groove compatibility. Known distant *primary* styles belong
            # only in the explicit cross-style mode, never in the ordinary
            # expanded list merely because BPM/key or embeddings match.
            primary=genre_match(ref_genres.genre,candidate_genres.genre)[0]
            if primary==0 and ref_genres.confidence in ("high","medium") and candidate_genres.confidence in ("high","medium"):
                if not expanded or not bridge_evidence:continue
                bridge=True
            if g is not None and g<.35:
                if not bridge and bridge_evidence and expanded:bridge=True
                if not bridge:
                    if not expanded or not k or k<.65 or pitch is None or abs(pitch)>5:continue
                    exploration=True
        # In the observed tempo band, value style support and current beat
        # compatibility even when a larger actual speed adjustment is needed.
        if exploration and has_context and pitch is not None and abs(pitch)<=10 and (support>=2 or crate_match) and (g is None or g>=.55):
            exploration=False
            bridge=True
            tempo=max(0.,1-abs(pitch)/12)*(.78 if factor!=1. else 1.)
        if transition_entry is not None:bridge=True
        energy_delta=energy=None
        e=valid_energy(track.energy) if track.mtime else None
        if target is not None and e is not None:
            energy_delta=e-ref_energy
            energy=max(0.,1-abs(e-target)/(.38 if mode=="平稳" else .48))
        prepared.append(Candidate(track,identity,delta,factor,pitch,tempo,k,kr,g,gr,energy,energy_delta,
            exploration=exploration,context_fit=cfit,context_support=support,crate_match=crate_match,
            bridge=bridge,transition_entry=transition_entry,transition_exit=transition_exit,version_kind=edition.kind))
    _cached_audio(current,prepared)
    matches=[]
    for c in prepared:
        # Preserve tempo/key safety and do not mistake semantic AST proximity
        # for a waveform beatmatch. Unknown evidence does not earn points.
        k,g,e=c.key or 0.,c.genre or 0.,c.energy or 0.
        # Same genre is not permission to recommend a weak, key-clashing
        # cut that also requires substantial tempo adjustment.
        if not c.bridge and c.key==0 and c.pitch is not None and abs(c.pitch)>4 and (c.ai is None or c.ai<.5):
            if not expanded or not c.genre or c.genre<.55:continue
            c.exploration=True
        # Reject metadata-free rows; AST alone can still be shown as
        # inspiration when tempo/key are unknown, with an explicit low cap.
        if c.delta is None and not (k or g or c.ai is not None and c.ai>.6):continue
        if c.ai is not None:
            # Raw embeddings can cluster: downweight middling similarity and
            # use it only alongside tempo, harmony, style and dynamics.
            audio=max(0.,min(1.,(c.ai-.40)/.60))
            score=25*c.tempo+20*k+30*g+7*e+18*audio
        else:
            # Rule-based is useful when no AST exists, but avoid scoring
            # unverified groove as strongly as fully analyzed music.
            score=.82*(32*c.tempo+24*k+36*g+8*e)
        if mode=="跨风格":
            # Purposeful contrasts must still satisfy BPM/pitch and harmony.
            style=.8 if c.genre==0 else 1. if 0<g<.8 else .25 if c.genre is not None else 0.
            score=36*c.tempo+30*k+18*style+6*e+(10*max(0.,(c.ai-.4)/.6) if c.ai is not None else 0.)
        if mode in ("升能","降能") and c.energy is not None:
            score-=6*(1-c.energy) # Closer to requested energy direction.
        # Stage hints can lift supported groove continuity and explicit
        # bridges but never convert a random incompatible genre into a
        # confident recommendation. Current track remains dominant.
        if has_context and (c.genre is not None or c.context_support>=2 or c.crate_match) and mode!="跨风格":
            score=.85*score+15*c.context_fit
            if c.genre is None and c.context_support>=2:score+=8*c.context_fit
            if c.context_support>=2 and (c.genre or 0)>=.55:
                score+=4
            if c.bridge:
                score=max(score, 28*c.tempo+14*k+22*c.context_fit+8*e+
                          (8 if c.transition_entry is not None else 0))
            if mode in ("智能综合","平稳") and context.tempo_trend and c.delta is not None:
                if c.delta*context.tempo_trend>=0 and abs(c.delta)<=4:score+=2
        if c.transition_entry is not None:
            score=max(score, 30*c.tempo+15*k+18*c.context_fit+8*g)
        cap=100
        if c.delta is None:cap=min(cap,43)
        if c.key is None:cap=min(cap,72)
        elif c.key==0:cap=min(cap,58)
        if c.genre is None:cap=min(cap,58 if mode!="跨风格" else 72)
        elif c.genre==0:cap=min(cap,78 if mode=="跨风格" else 52)
        elif c.genre<.35 and mode!="跨风格":cap=min(cap,56)
        if c.ai is not None and c.ai<.5:cap=min(cap,62)
        if c.factor!=1.:cap=min(cap,86)
        if c.energy is None:cap=min(cap,94)
        if c.pitch is not None and abs(c.pitch)>4:cap=min(cap,76)
        if c.bridge:
            # An intentional rhythm/edition bridge is valid even with a
            # nonstandard key; still keep it under direct, high-confidence fits.
            if c.key is not None and c.key>0 and c.genre is not None and c.genre<.35:
                cap=max(cap,60)
            cap=min(cap,68 if c.key else 58)
            if c.genre is None and c.transition_entry is None:cap=min(cap,56)
            if c.factor!=1. and c.genre==0:cap=min(cap,46)
        # A verified directional transition is much stronger than generic
        # play count when the current track has no style embedding yet.
        # It supplements BPM/key evidence but never overrides known genre
        # incompatibility, a large pitch shift, or an unverified path.
        transitions=transition_counts.get(c.track.path,0)
        transition_bonus=0
        if (type(transitions) is int and transitions>=2 and not c.exploration
                and c.delta is not None and c.pitch is not None and abs(c.pitch)<=5
                and (c.genre is None or c.genre>=.55)):
            # Keep historical habits a bounded helper, not a replacement
            # for musical fit/discovery when the current set is known.
            transition_bonus=min(8 if has_context else 16,4+round(4*math.log2(transitions)))
            if c.genre is None and c.key is not None and c.key>0 and transitions>=5:
                cap=max(cap, min(65,58+transition_bonus//2))
            score+=transition_bonus
        score=max(0,min(cap,round(score)))
        # A half/double-beat label alone is not support for matching groove.
        if c.factor!=1. and c.genre==0 and (c.ai is None or c.ai<.7):score=min(score,46)
        count=history_counts.get(c.track.path,0)
        bonus=min(cap-score,min(3,count)) if not c.exploration and c.delta is not None and score>=60 and type(count) is int and count>0 else 0
        score+=bonus
        speed="半拍" if c.factor==.5 else "双拍" if c.factor==2 else "原速"
        if c.pitch is None: reason="BPM 未知，混合前核对"
        else:
            reason=f"Δ {c.delta:+.1f} BPM（{speed}） · 速度调整 {c.pitch:+.1f}%"
            if c.factor!=1.:reason+=" · 需确认半/双拍律动"
        reason+=" · "+c.key_reason+" · "+c.genre_reason
        if mode=="跨风格":reason+=" · 跨风格探索（需试听）"
        if c.energy_delta is not None:reason+=f" · 音量能量估计 {c.energy_delta:+.2f}"
        if c.version_kind:reason+=" · 版本："+c.version_kind
        if c.transition_entry is not None:
            reason+=f" · 标注过渡 {c.transition_entry:g}→{c.transition_exit:g} BPM（入场速度按标题推断，需试听）"
        if c.context_support>=2:reason+=f" · 最近 {context.count} 首已记录播放风格支持（{c.context_support} 首）"
        if c.crate_match:reason+=" · 已选歌单风格一致（不代表歌单成员）"
        if c.bridge:reason+=" · 节奏/曲风桥接，需试听"
        if c.ai is None:reason+=" · 规则推荐 / rule-based（未比对音频）"
        else:reason+=f" · AI 音频相似度 / audio similarity {c.ai:.0%}"
        if transition_bonus:reason+=f" · 实际相邻接歌 {transitions} 次（Serato 历史标记，辅助）"
        if bonus:reason+=f" · 历史播放偏好 +{bonus}（辅助）"
        if score<60:reason+=" · 备选，混合前试听"
        if score<40:
            # Broader, evidence-backed options are welcome at the end of
            # the list, not promoted above well-matched recommendations.
            if not expanded or score<27 or (not k and not g and not c.bridge and (c.ai is None or c.ai<.6)):continue
            c.exploration=True
        if c.exploration:
            score=min(score,39)
            reason="拓展推荐 · 需试听/必要时调速 · "+reason
        matches.append((Match(c.track,score,c.delta,speed,reason,c.ai),c.identity))
    return sorted(matches,key=lambda pair:(-pair[0].score,0 if pair[0].ai_similarity is not None else 1,
        0 if pair[0].speed=="原速" else 1,abs(pair[0].delta) if pair[0].delta is not None else 1000,
        pair[0].track.label.casefold(),pair[0].track.path))


MAX_VERIFY_FILES=384

def verified_live_matches(ranked, verify, limit=24, stat_budget=MAX_VERIFY_FILES, expanded=False, recent_recommendations=()):
    """Verify unique recordings first, try alternative versions on failure.

    At most stat_budget real paths. A duplicate recording cannot crowd the
    shortlist. A small artist repeat penalty breaks near-ties, not musical
    suitability. Poor matches are not filler for an already useful list.
    """
    # Session-only exposure is not play history. Lower recent recordings'
    # priority without changing the displayed musical fit score or hiding
    # strong choices in sparse libraries. Explicit alternate editions count
    # as the same recording; unknown paths never become a hard exclusion.
    exposed=_blocked_recordings(recent_recommendations)
    def was_recent(identity):
        title,artists=identity
        return bool(exposed.get(title,set()).intersection(artists or {""}))
    def priority(pair):
        return pair[0].score - (12 if was_recent(pair[1]) else 0)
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
        buckets.setdefault(priority(group[0]),deque()).append(group)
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
                next_score=priority(alternatives[0])
                if next_score not in buckets:buckets[next_score]=deque()
                buckets[next_score].append(alternatives)
                if next_score!=score and next_score not in queue:queue.append(next_score)
        if tier:queue.append(score)
    # Avoid pushing incompatible/uncertain tracks when a workable set is
    # available. Sparse libraries still get clearly marked fallback options.
    good=[p for p in accepted if p[0].score>=60]
    if len(good)>=8 and not expanded:accepted=good
    counts=Counter(); selected=[]
    while accepted and len(selected)<limit:
        def adjusted(pair):
            m,identity=pair
            repeats=max((counts[a] for a in identity[1]),default=0)
            return priority(pair)-min(8,4*repeats)
        index=max(range(len(accepted)),key=lambda i:(not accepted[i][0].reason.startswith("拓展推荐"),adjusted(accepted[i]),accepted[i][0].score,-i))
        match,identity=accepted.pop(index)
        if was_recent(identity):
            match=replace(match,reason=match.reason+" · 近期已推荐，保留为匹配备选")
        selected.append(match)
        counts.update(identity[1])
    return selected

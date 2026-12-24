"""Evidence-aware local style labels. No library IO or artist-name guessing."""
from __future__ import annotations
from dataclasses import dataclass
from pathlib import Path
import re
import unicodedata
from functools import lru_cache
from .core import GENRES, UNKNOWN, classify_many, genre_match, same_audio_model

STYLE_VERSION="style-v1"

def style_analysis_complete(track,identity):
    return bool(same_audio_model(track,identity) and track.style_analysis_version==STYLE_VERSION and not track.ai_error)

KNOWN=frozenset(GENRES)-{UNKNOWN}
_EDIT=re.compile(r"\b(?:edit|remix|refix|rework|bootleg|mix|mashup|version|transition|trans|acapella|a cappella|acap[ -]?out|instrumental)\b",re.I)
_TRAILING_BPM=re.compile(r"\s+\d{2,3}(?:\.\d+)?(?:\s*bpm)?\s*$",re.I)
_EDITION_RANGE=re.compile(r"(?<![\d.])(\d{2,3}(?:\.\d+)?)\s*(?:[-–—→]|to)\s*(\d{2,3}(?:\.\d+)?)(?![\d.])",re.I)
_TRANSITION=re.compile(r"\b(?:transition|trans)\b",re.I)
_VERSION_WORDS=(
    ("Transition Edit",_TRANSITION),
    ("Mashup",re.compile(r"\b(?:mash[ -]?up|bootleg)\b",re.I)),
    ("Acapella",re.compile(r"\b(?:acapella|a cappella|acap(?:[ -]?out)?)\b",re.I)),
    ("Instrumental",re.compile(r"\binstrumental\b",re.I)),
    ("Remix/Edit",_EDIT),
)

_SUFFIX=re.compile(r"\s*(?:\(([^()]*)\)|\[([^\[\]]*)\]|\{([^{}]*)\}|\s[-–—]\s+(.+))\s*$")
_BROAD={"Hip-Hop","EDM","Pop","Latin","House"}
# Exact AudioSet label mapping. Generic sound events (e.g. drum, bass,
# singing, music, beatboxing) are not reliable scene/subgenre evidence.
# Only labels actually exposed by the bundled model's config can be used.
_AST_NAMES={
    "hip hop music":"Hip-Hop","hip-hop":"Hip-Hop","rap":"Hip-Hop",
    "rhythm and blues":"R&B","soul music":"Soul","reggae":"Reggae",
    "dancehall":"Dancehall","reggaeton":"Reggaeton","latin music":"Latin",
    "pop music":"Pop","rock music":"Rock","heavy metal":"Metal",
    "jazz":"Jazz","blues":"Blues","country":"Country","classical music":"Classical",
    "electronic music":"EDM","electronic dance music":"EDM","dance music":"EDM",
    "house music":"House","techno":"Techno","dubstep":"Dubstep","drum and bass":"Drum & Bass",
    "disco":"Disco / Funk","funk":"Disco / Funk",
    "trap music":"Trap",
}
def ast_label(value):
    return _AST_NAMES.get(unicodedata.normalize("NFKC",str(value or "")).strip().casefold(),UNKNOWN)

def ast_choice(scores,sections):
    """Scores are sigmoid model outputs, NOT calibrated DJ genre probabilities."""
    if not scores or not sections:return UNKNOWN,0.
    ranked=sorted(((name,value/sections) for name,value in scores.items()),key=lambda p:-p[1])
    label,score=ranked[0]
    if score<.45:return UNKNOWN,score
    # Ambiguous high output from a genuinely unrelated genre: abstain.
    if any(score-other<.10 and genre_match(label,name)[0]==0 for name,other in ranked[1:]):
        return UNKNOWN,score
    return label,score

@dataclass(frozen=True)
class StyleEvidence:
    genre:str
    tags:tuple
    source:str
    confidence:str
    model_score:float|None=None

@dataclass(frozen=True)
class EditionEvidence:
    tags:tuple=()
    kind:str=""
    entry_bpm:float|None=None
    exit_bpm:float|None=None

@lru_cache(maxsize=4096)
def _label_styles(label):
    return tuple(classify_many(label))

@lru_cache(maxsize=32768)
def edition_evidence(title):
    # Only parse explicit trailing labels and version markers, never arbitrary
    # artist/song-name substrings. Metadata like "(Afro House Remix) 120" and
    # "(Remix) [Baile Funk]" describes the version on disk, not the original.
    title=unicodedata.normalize("NFKC",str(title or ""))[:1024]
    rest=_TRAILING_BPM.sub("",title)
    labels=[]
    for _ in range(6):
        m=_SUFFIX.search(rest)
        if not m:break
        label=next(part for part in m.groups() if part is not None)
        labels.append(label)
        rest=rest[:m.start()].rstrip()
    tagged=" ".join(reversed(labels))
    has_edition=bool(_EDIT.search(tagged))
    tags=[]
    for label in reversed(labels):
        if has_edition or _EDIT.search(label):
            tags.extend(_label_styles(label))
        elif label.strip().startswith("#"):
            tags.extend(folder_tags(label.strip()[1:]))
    # A clearly delimited bracket-only exact scene label is useful metadata
    # (e.g. "[Moombahton]"), never plain words in an ordinary song name.
    for label in re.findall(r"\[([^\[\]]{1,80})\]", title):
        tags.extend(folder_tags(label))
    # An explicit hashtag style is a version label, not a plain title word.
    # Keep the accepted scene tokens exact rather than scanning all words.
    for tag in re.findall(r"(?<!\w)#([\w-]{2,40})",title):
        tags.extend(folder_tags(tag))
    kind=next((name for name,pattern in _VERSION_WORDS if pattern.search(tagged)),"")
    entry=exit=None
    if kind=="Transition Edit":
        matches=list(_EDITION_RANGE.finditer(tagged))
        if not matches:
            # Some editors prefix the title with the explicitly named range.
            # Only use it if there is also a delimited transition marker.
            prefix=re.match(r"^\s*(\d{2,3}(?:\.\d+)?\s*[-–—→]\s*\d{2,3}(?:\.\d+)?)(?:\s|$)",rest)
            matches=list(_EDITION_RANGE.finditer(prefix[1])) if prefix else []
        pairs={(float(m[1]),float(m[2])) for m in matches}
        if len(pairs)==1:
            a,b=next(iter(pairs))
            if 30<=a<=300 and 30<=b<=300 and abs(a-b)>=5:
                entry,exit=a,b
    return EditionEvidence(tuple(dict.fromkeys(tags)),kind,entry,exit)

def edit_tags(title):
    return edition_evidence(title).tags

@lru_cache(maxsize=2048)
def folder_tags(folder):
    # Exact directory names only, or style + year. Do not infer from a
    # person's name, arbitrary song title, folder substrings or "New".
    value=re.sub(r"^(?:19|20)\d{2}\s+|\s+(?:19|20)\d{2}$","",folder.strip())
    norm=lambda s:re.sub(r"[^\w]+","",s.casefold())
    aliases={"bailefunk":"Brazilian Funk","funkcarioca":"Brazilian Funk","brazilianfunk":"Brazilian Funk",
             "afrotrap":"Afro Trap","kpop":"K-pop","koreanpop":"K-pop","moombahton":"Moombahton","moombahtoon":"Moombahton",
             "afrobeat":"Afrobeats","hiphop":"Hip-Hop","rap":"Hip-Hop","rnb":"R&B","jersey":"Jersey Club","reggaetón":"Reggaeton"}
    key=norm(value)
    tag=aliases.get(key) or next((g for g in KNOWN if norm(g)==key),None)
    return (tag,) if tag else ()

def style_evidence(track):
    return _style_evidence(str(track.path),str(track.title or ""),track.genre,
        tuple(track.genre_tags or ()),str(track.genre_source or ""),
        bool(track.manual_genre),track.style_analysis_version)

@lru_cache(maxsize=32768)
def _style_evidence(path,title,genre,genre_tags,source,manual_genre,style_analysis_version):
    primary=genre if genre in KNOWN else ""
    tags=tuple(dict.fromkeys(([primary] if primary else [])+[x for x in genre_tags if x in KNOWN]))
    model_score=None
    if manual_genre and primary:
        return StyleEvidence(primary,tags,"手动确认","high")
    # The actual named remix supersedes original-track style tags unless
    # the DJ manually confirmed a style. It is still only version evidence.
    edit=edition_evidence(title)
    if edit.tags and (edit.kind or not primary or primary in _BROAD):
        return StyleEvidence(edit.tags[0],edit.tags,"显式 Edit 标签（版本推断）","medium")
    if primary:
        if source.startswith("AI"):
            m=re.search(r"(\d+(?:\.\d+)?)%",source)
            if m:model_score=min(1.,float(m.group(1))/100)
            return StyleEvidence(primary,tags,"本地 AudioSet 音频分类（宽泛曲风）" if style_analysis_version==STYLE_VERSION else "旧版 AI 分类（待复核）","medium" if style_analysis_version==STYLE_VERSION else "low",model_score)
        if "Edit" in source:return StyleEvidence(primary,tags,source,"medium")
        if "文件夹" in source or "crate" in source.casefold():
            return StyleEvidence(primary,tags,source,"low")
        return StyleEvidence(primary,tags,source if source not in ("","未分类") else "曲库标签","high")
    # Read only already-cached path text; never traverse folders or rely on
    # arbitrary artist names. Nearest exact explicit genre directory wins.
    for part in reversed(Path(path).parts[-5:-1]):
        hint=folder_tags(part)
        if hint:return StyleEvidence(hint[0],hint,"曲库文件夹名称（推断）","low")
    return StyleEvidence(UNKNOWN,(),"待识别","unknown")

def style_payload(track):
    e=style_evidence(track)
    edition=edition_evidence(str(track.title or ""))
    checked=track.style_analysis_version==STYLE_VERSION and bool(track.mtime and track.embedding_model)
    return {"genre":e.genre,"genre_tags":list(e.tags),"genre_source":e.source,
            "genre_confidence":e.confidence,"genre_model_score":e.model_score,
            "edition_kind":edition.kind or None, "transition_entry_bpm":edition.entry_bpm, "transition_exit_bpm":edition.exit_bpm,
            "audio_style_checked":checked,
            "audio_style_genre":track.style_model_genre if checked else None,
            "audio_style_score":track.style_model_score if checked else None}

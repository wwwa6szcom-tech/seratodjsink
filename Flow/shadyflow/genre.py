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
_EDIT=re.compile(r"\b(?:edit|remix|refix|rework|bootleg|mix|mashup|version)\b",re.I)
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

@lru_cache(maxsize=8192)
def edit_tags(title):
    suffix=_SUFFIX.search(title)
    if not suffix:return ()
    label=next(part for part in suffix.groups() if part is not None)
    return tuple(classify_many(label)) if _EDIT.search(label) else ()

@lru_cache(maxsize=2048)
def folder_tags(folder):
    # Exact directory names only, or style + year. Do not infer from a
    # person's name, arbitrary song title, folder substrings or "New".
    value=re.sub(r"^(?:19|20)\d{2}\s+|\s+(?:19|20)\d{2}$","",folder.strip())
    norm=lambda s:re.sub(r"[^\w]+","",s.casefold())
    aliases={"bailefunk":"Brazilian Funk","funkcarioca":"Brazilian Funk","brazilianfunk":"Brazilian Funk",
             "afrobeat":"Afrobeats","hiphop":"Hip-Hop","rap":"Hip-Hop","rnb":"R&B","jersey":"Jersey Club","reggaetón":"Reggaeton"}
    key=norm(value)
    tag=aliases.get(key) or next((g for g in KNOWN if norm(g)==key),None)
    return (tag,) if tag else ()

def style_evidence(track):
    primary=track.genre if track.genre in KNOWN else ""
    tags=tuple(dict.fromkeys(([primary] if primary else [])+[x for x in (track.genre_tags or []) if x in KNOWN]))
    source=str(track.genre_source or "")
    model_score=None
    if track.manual_genre and primary:
        return StyleEvidence(primary,tags,"手动确认","high")
    # A named remix describes the actual edition. Do not override a specific
    # confidently tagged genre, but refine an old broad genre when explicit.
    edit=edit_tags(str(track.title or ""))
    if edit and (not primary or primary in _BROAD):
        return StyleEvidence(edit[0],edit,"显式 Edit 标签（版本推断）","medium")
    if primary:
        if source.startswith("AI"):
            m=re.search(r"(\d+(?:\.\d+)?)%",source)
            if m:model_score=min(1.,float(m.group(1))/100)
            return StyleEvidence(primary,tags,"本地 AudioSet 音频分类（宽泛曲风）" if track.style_analysis_version==STYLE_VERSION else "旧版 AI 分类（待复核）","medium" if track.style_analysis_version==STYLE_VERSION else "low",model_score)
        if "Edit" in source:return StyleEvidence(primary,tags,source,"medium")
        if "文件夹" in source or "crate" in source.casefold():
            return StyleEvidence(primary,tags,source,"low")
        return StyleEvidence(primary,tags,source if source not in ("","未分类") else "曲库标签","high")
    # Read only already-cached path text; never traverse folders or rely on
    # arbitrary artist names. Nearest exact explicit genre directory wins.
    for part in reversed(Path(track.path).parts[-5:-1]):
        hint=folder_tags(part)
        if hint:return StyleEvidence(hint[0],hint,"曲库文件夹名称（推断）","low")
    return StyleEvidence(UNKNOWN,(),"待识别","unknown")

def style_payload(track):
    e=style_evidence(track)
    checked=track.style_analysis_version==STYLE_VERSION and bool(track.mtime and track.embedding_model)
    return {"genre":e.genre,"genre_tags":list(e.tags),"genre_source":e.source,
            "genre_confidence":e.confidence,"genre_model_score":e.model_score,
            "audio_style_checked":checked,
            "audio_style_genre":track.style_model_genre if checked else None,
            "audio_style_score":track.style_model_score if checked else None}

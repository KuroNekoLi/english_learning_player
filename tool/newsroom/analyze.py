"""Deterministic 6-item linguistic & listening analysis for ELP Newsroom (V1).

Pure functions with zero network calls and zero dependence on wall-clock time.
Same inputs always produce identical JSON output.
"""
from __future__ import annotations

from hashlib import sha256
import json
from pathlib import Path
import re

ANALYSIS_VERSION = 1
ANALYZER_ID = "elp-1"
TOKEN_RULE = "en-v1"
SYNTAX_METHOD = "clause-proxy-v1"
DEFAULT_LEXICON_PATH = Path(__file__).with_name("lexicon_v1.json")

_HAN_RE = re.compile(r"[\u3400-\u9fff]")
_SPEAKER_PREFIX_RE = re.compile(r"^(?:[A-Z][A-Z0-9_ .-]{1,24}|Speaker\s+\d+)\s*:\s*")
_TOKEN_RE = re.compile(r"[A-Za-z]+(?:['’-][A-Za-z]+)*|\d+(?:[.,]\d+)*")
_ALPHA_RE = re.compile(r"^[A-Za-z]+(?:['’-][A-Za-z]+)*$")
_ABBREV_RE = re.compile(
    r"\b(?:Mr|Mrs|Ms|Dr|Prof|Sr|Jr|St|Mt|vs|etc|No|Sen|Rep|Gov|Gen|Col|Capt|Lt|Sgt|"
    r"Inc|Corp|Co|Ltd|Jan|Feb|Mar|Apr|Aug|Sept|Oct|Nov|Dec|U\.S|U\.K|U\.N|E\.U|a\.m|p\.m)\.",
    re.IGNORECASE,
)
_SENTENCE_SPLIT_RE = re.compile(r"""(?<=[.!?])(?:["'”’)\]]*)\s+""")
_SENTENCE_END_RE = re.compile(r"""[.!?]["'”’)\]]*$""")
_SUBORDINATOR_RE = re.compile(
    r"\b(?:because|although|though|while|whereas|unless|until|whether|whenever|wherever|"
    r"since|if|when|after|before|even though|as long as|so that|provided that)\b",
    re.IGNORECASE,
)
_RELATIVE_RE = re.compile(
    r"\b(?:which|who|whom|whose|that)\s+(?:is|are|was|were|has|have|had|will|would|"
    r"can|could|may|might|should|must|do|does|did|[a-z]+(?:s|ed|ing))\b",
    re.IGNORECASE,
)
_COORD_CLAUSE_RE = re.compile(
    r",\s+(?:and|but|so|yet|or)\s+(?:the|a|an|this|that|these|those|it|they|we|he|she|i|you|there|[A-Z][a-z]+)\s+"
    r"(?:is|are|was|were|has|have|had|will|would|can|could|may|might|should|do|does|did|[a-z]+(?:s|ed|ing))\b",
    re.IGNORECASE,
)
_REPORTING_RE = re.compile(
    r"\b(?:said|says|told|argued|warned|noted|added|explained|claimed|believes|thinks)\s+"
    r"(?:that\b|[A-Za-z]+\s+(?:is|are|was|were|will|would|can|could|has|have|had))",
    re.IGNORECASE,
)
_BAD_TEXT_RE = re.compile(r"\[|［|（|…|unclear|inaudible|condensed|聽不清|不確定字|音譯", re.I)

_IRREGULAR_LEMMAS = {
    "am": "be", "is": "be", "are": "be", "was": "be", "were": "be", "been": "be", "being": "be",
    "has": "have", "had": "have", "having": "have",
    "does": "do", "did": "do", "done": "do", "doing": "do",
    "went": "go", "gone": "go", "goes": "go",
    "said": "say", "says": "say",
    "made": "make", "took": "take", "taken": "take", "came": "come",
    "saw": "see", "seen": "see", "knew": "know", "known": "know",
    "got": "get", "gotten": "get", "gave": "give", "given": "give",
    "found": "find", "thought": "think", "told": "tell", "became": "become",
    "shown": "show", "showed": "show", "held": "hold", "built": "build",
    "kept": "keep", "left": "leave", "brought": "bring", "ran": "run",
    "paid": "pay", "met": "meet", "lost": "lose", "sent": "send",
    "led": "lead", "understood": "understand", "spoken": "speak", "spoke": "speak",
    "written": "write", "wrote": "write", "driven": "drive", "drove": "drive",
    "chosen": "choose", "chose": "choose", "fallen": "fall", "fell": "fall",
    "risen": "rise", "rose": "rise", "grown": "grow", "grew": "grow",
    "drawn": "draw", "drew": "draw", "broken": "break", "broke": "break",
    "spent": "spend", "felt": "feel", "heard": "hear", "meant": "mean",
    "caught": "catch", "taught": "teach", "bought": "buy", "fought": "fight",
    "sold": "sell", "cut": "cut", "put": "put", "set": "set", "let": "let",
    "hit": "hit", "hurt": "hurt", "shut": "shut", "cost": "cost", "read": "read",
    "children": "child", "men": "man", "women": "woman", "people": "people",
    "mice": "mouse", "teeth": "tooth", "feet": "foot", "geese": "goose",
    "better": "good", "best": "good", "worse": "bad", "worst": "bad",
    "less": "less", "least": "least", "more": "more", "most": "most",
    "didn't": "do", "doesn't": "do", "don't": "do", "isn't": "be", "aren't": "be",
    "wasn't": "be", "weren't": "be", "won't": "will", "wouldn't": "would",
    "can't": "can", "couldn't": "could", "shouldn't": "should", "haven't": "have",
    "hasn't": "have", "hadn't": "have", "i'm": "i", "i've": "i", "i'll": "i", "i'd": "i",
    "you're": "you", "you've": "you", "you'll": "you", "you'd": "you",
    "we're": "we", "we've": "we", "we'll": "we", "we'd": "we",
    "they're": "they", "they've": "they", "they'll": "they", "they'd": "they",
    "he's": "he", "she's": "she", "it's": "it", "that's": "that", "there's": "there",
    "what's": "what", "who's": "who", "let's": "let",
}

_LEXICON_CACHE: dict[str, dict] = {}


def load_lexicon(path: Path | None = DEFAULT_LEXICON_PATH) -> dict | None:
    if path is None:
        return None
    resolved = Path(path)
    if not resolved.is_file():
        return None
    key = str(resolved.resolve())
    cached = _LEXICON_CACHE.get(key)
    if cached is not None:
        return cached
    data = json.loads(resolved.read_text(encoding="utf-8"))
    if not isinstance(data, dict) or not data.get("lexicon"):
        return None
    top1000 = {w.strip().lower() for w in data.get("top1000", []) if isinstance(w, str) and w.strip()}
    next2000 = {w.strip().lower() for w in data.get("next2000", []) if isinstance(w, str) and w.strip()} - top1000
    other_known = {w.strip().lower() for w in data.get("otherKnown", []) if isinstance(w, str) and w.strip()} - top1000 - next2000
    if not top1000:
        return None
    loaded = {
        "lexicon": str(data["lexicon"]),
        "version": int(data.get("version", 1)),
        "top1000": top1000,
        "next2000": next2000,
        "otherKnown": other_known,
    }
    _LEXICON_CACHE[key] = loaded
    return loaded


def strip_speaker(line: str) -> str:
    return _SPEAKER_PREFIX_RE.sub("", line.strip()).strip()


def tokenize_en(text: str) -> list[str]:
    normalized = text.replace("’", "'").replace("‘", "'").replace("–", "-").replace("—", " ")
    return _TOKEN_RE.findall(normalized)


def _union_duration_ms(times: list[tuple[int, int]]) -> int:
    intervals = sorted((s, e) for s, e in times if s >= 0 and e > s)
    if not intervals:
        return 0
    total = 0
    cur_s, cur_e = intervals[0]
    for s, e in intervals[1:]:
        if s <= cur_e:
            if e > cur_e:
                cur_e = e
        else:
            total += cur_e - cur_s
            cur_s, cur_e = s, e
    total += cur_e - cur_s
    return total


def analyze_pace(
    times: list[tuple[int, int]],
    lines: list[str],
    *,
    sound: bool = True,
    decoded_duration_ms: int | None = None,
) -> tuple[dict | None, str | None]:
    if not sound:
        return None, "no_audio"
    if not times or len(times) != len(lines) or len(times) < 3:
        return None, "insufficient_cues"
    for idx, (s, e) in enumerate(times):
        if s < 0 or e <= s or (idx > 0 and s < times[idx - 1][0]):
            return None, "invalid_timestamps"
    first_start = times[0][0]
    last_end = max(e for _, e in times)
    span_ms = last_end - first_start
    if span_ms < 20000:
        return None, "duration_too_short"
    if decoded_duration_ms is not None:
        if decoded_duration_ms <= 0:
            return None, "invalid_audio_duration"
        if last_end > decoded_duration_ms + 500:
            return None, "cue_past_audio_end"
        if span_ms < decoded_duration_ms * 0.55 and (decoded_duration_ms - span_ms) > 30000:
            return None, "truncated_transcript"
    covered_ms = _union_duration_ms(times)
    coverage = round(covered_ms / span_ms, 4)
    if coverage < 0.70:
        return None, "low_coverage"
    cleaned = [strip_speaker(l) for l in lines if l and l.strip()]
    words = sum(len(tokenize_en(l)) for l in cleaned)
    if words < 40:
        return None, "insufficient_words"
    wpm = round(words * 60000 / span_ms)
    if wpm < 55 or wpm > 320:
        return None, "out_of_range_wpm"
    return {
        "words": words,
        "spanMs": span_ms,
        "wpm": wpm,
        "coverage": round(coverage, 2),
    }, None


def reconstruct_sentences(lines: list[str]) -> list[dict]:
    """Reconstruct full English sentences across cue boundaries, tracking starting cue."""
    pieces: list[tuple[int, str]] = []
    for idx, raw in enumerate(lines):
        cleaned = strip_speaker(raw or "")
        if cleaned:
            pieces.append((idx, cleaned))
    if not pieces:
        return []

    sentences: list[dict] = []
    buf_text = ""
    buf_cue = pieces[0][0]

    def protect(text: str) -> str:
        out = _ABBREV_RE.sub(lambda m: m.group(0).replace(".", "<DOT>"), text)
        out = re.sub(r"(?<=\d)\.(?=\d)", "<DOT>", out)
        return out

    for cue_idx, text in pieces:
        if not buf_text:
            buf_cue = cue_idx
            buf_text = text
        else:
            buf_text = buf_text + " " + text
        protected = protect(buf_text)
        parts = _SENTENCE_SPLIT_RE.split(protected)
        for part in parts[:-1]:
            restored = part.replace("<DOT>", ".").strip()
            if restored:
                sentences.append({
                    "cue": buf_cue,
                    "text": restored,
                    "terminated": bool(_SENTENCE_END_RE.search(restored)),
                })
        tail = parts[-1].replace("<DOT>", ".").strip()
        if tail and _SENTENCE_END_RE.search(tail):
            sentences.append({"cue": buf_cue, "text": tail, "terminated": True})
            buf_text = ""
        else:
            buf_text = tail
            if parts[:-1]:
                buf_cue = cue_idx

    if buf_text.strip():
        sentences.append({
            "cue": buf_cue,
            "text": buf_text.strip(),
            "terminated": bool(_SENTENCE_END_RE.search(buf_text.strip())),
        })
    return sentences


def analyze_sentences(lines: list[str]) -> tuple[dict | None, list[dict], str | None]:
    reconstructed = reconstruct_sentences(lines)
    all_words = sum(len(tokenize_en(s["text"])) for s in reconstructed)
    complete = [
        s for s in reconstructed
        if s["terminated"] and len(tokenize_en(s["text"])) >= 3
    ]
    complete_words = sum(len(tokenize_en(s["text"])) for s in complete)
    if len(complete) < 3 or all_words == 0 or (complete_words / all_words) < 0.60:
        return None, complete, "unreliable_punctuation"
    mean_words = round(complete_words / len(complete), 1)
    return {
        "count": len(complete),
        "meanWords": mean_words,
        "tokenRule": TOKEN_RULE,
    }, complete, None


def _lemma_candidates(word: str) -> list[str]:
    low = word.lower().replace("’", "'")
    if low in _IRREGULAR_LEMMAS:
        return [_IRREGULAR_LEMMAS[low], low]
    cands = [low]
    if low.endswith("'s") and len(low) > 3:
        cands.append(low[:-2])
    if len(low) > 4 and low.endswith("ies"):
        cands.append(low[:-3] + "y")
    if len(low) > 4 and low.endswith("ied"):
        cands.append(low[:-3] + "y")
    if len(low) > 4 and low.endswith("es"):
        cands.append(low[:-2])
        cands.append(low[:-1])
    if len(low) > 3 and low.endswith("s") and not low.endswith("ss"):
        cands.append(low[:-1])
    if len(low) > 4 and low.endswith("ed"):
        base = low[:-2]
        cands.append(base)
        cands.append(base + "e")
        if len(base) >= 3 and base[-1] == base[-2]:
            cands.append(base[:-1])
    if len(low) > 5 and low.endswith("ing"):
        base = low[:-3]
        cands.append(base)
        cands.append(base + "e")
        if len(base) >= 3 and base[-1] == base[-2]:
            cands.append(base[:-1])
    if len(low) > 4 and low.endswith("ly"):
        cands.append(low[:-2])
        if low.endswith("ily") and len(low) > 5:
            cands.append(low[:-3] + "y")
    if len(low) > 4 and low.endswith("er"):
        cands.append(low[:-2])
        cands.append(low[:-1])
    if len(low) > 5 and low.endswith("est"):
        cands.append(low[:-3])
        cands.append(low[:-2])
    return cands


def _lookup_band(token: str, lexicon: dict) -> str | None:
    for cand in _lemma_candidates(token):
        if cand in lexicon["top1000"]:
            return "top1000"
    for cand in _lemma_candidates(token):
        if cand in lexicon["next2000"]:
            return "next2000"
    for cand in _lemma_candidates(token):
        if cand in lexicon["otherKnown"]:
            return "otherKnown"
    return None


def analyze_vocabulary(
    lines: list[str],
    lexicon: dict | None,
) -> tuple[dict | None, str | None]:
    if lexicon is None:
        return None, "lexicon_unavailable"
    bands = {
        "top1000": 0,
        "next2000": 0,
        "otherKnown": 0,
        "properNames": 0,
        "unknown": 0,
    }
    sentences = reconstruct_sentences(lines)
    for sent in sentences:
        raw_tokens = tokenize_en(sent["text"])
        for pos, raw in enumerate(raw_tokens):
            if not _ALPHA_RE.match(raw):
                continue
            band = _lookup_band(raw, lexicon)
            if band is None and "-" in raw:
                parts = [p for p in raw.split("-") if p]
                part_bands = [_lookup_band(p, lexicon) for p in parts]
                if part_bands and all(b is not None for b in part_bands):
                    order = {"top1000": 0, "next2000": 1, "otherKnown": 2}
                    band = max(part_bands, key=lambda b: order[b])
            if band is not None:
                bands[band] += 1
            elif (
                (len(raw) >= 2 and raw.isupper())
                or (pos > 0 and raw[0].isupper() and any(ch.islower() for ch in raw[1:]))
            ):
                bands["properNames"] += 1
            else:
                bands["unknown"] += 1
    total = sum(bands.values())
    if total == 0:
        return None, "insufficient_words"
    return {
        "lexicon": lexicon["lexicon"],
        "total": total,
        "bands": bands,
    }, None


def analyze_syntax(complete_sentences: list[dict]) -> tuple[dict | None, str | None]:
    if len(complete_sentences) < 3:
        return None, "insufficient_sentences"
    multi = 0
    samples = []
    for sent in complete_sentences:
        text = sent["text"]
        markers = []
        if m := _SUBORDINATOR_RE.search(text):
            markers.append(f"subordinator:{m.group(0).lower()}")
        if m := _RELATIVE_RE.search(text):
            markers.append(f"relative:{m.group(0).split()[0].lower()}")
        if _COORD_CLAUSE_RE.search(text):
            markers.append("coordinated_clause")
        if _REPORTING_RE.search(text):
            markers.append("reporting_clause")
        if markers:
            multi += 1
            if len(samples) < 3:
                samples.append({"cue": sent["cue"], "markers": markers[:2]})
    return {
        "method": SYNTAX_METHOD,
        "multiClause": multi,
        "assessed": len(complete_sentences),
        "samples": samples,
    }, None


def _extract_zh_lines(srt_text: str, count: int) -> list[str]:
    blocks = re.split(r"\n\s*\n", srt_text.replace("\r", "").strip())
    result = []
    for idx in range(count):
        if idx >= len(blocks):
            result.append("")
            continue
        rows = blocks[idx].splitlines()[2:]
        zh = "".join(
            re.sub(r"<[^>]+>", "", r).strip()
            for r in rows
            if _HAN_RE.search(r)
        )
        result.append(zh)
    return result


def analyze_preview(
    times: list[tuple[int, int]],
    lines: list[str],
    zh_lines: list[str],
    guide: dict | None,
    *,
    sound: bool = True,
    quiz_cue: int | None = None,
) -> tuple[dict | None, str | None]:
    if not sound or not times or len(times) != len(lines):
        return None, "no_eligible_preview"

    def good_cue(idx: int) -> bool:
        if not (0 <= idx < len(lines)):
            return False
        en = strip_speaker(lines[idx])
        zh = zh_lines[idx] if idx < len(zh_lines) else ""
        dur = times[idx][1] - times[idx][0]
        return (
            bool(en)
            and bool(zh)
            and 1500 <= dur <= 12000
            and not _BAD_TEXT_RE.search(en + zh)
        )

    def try_window(start_idx: int) -> dict | None:
        if not good_cue(start_idx):
            return None
        s0, e0 = times[start_idx]
        if 5000 <= (e0 - s0) <= 12000:
            return {"firstCue": start_idx, "lastCue": start_idx, "startMs": s0, "endMs": e0}
        last_idx = start_idx
        cur_end = e0
        while last_idx + 1 < len(lines):
            nxt = last_idx + 1
            if not good_cue(nxt):
                break
            ns, ne = times[nxt]
            if ns - cur_end > 1500 or (ne - s0) > 12000:
                break
            last_idx = nxt
            cur_end = ne
            if (cur_end - s0) >= 5000:
                return {"firstCue": start_idx, "lastCue": last_idx, "startMs": s0, "endMs": cur_end}
        return None

    guide_cues = [c for c in (guide or {}).get("cues", []) if isinstance(c, int)]
    ordered_starts = (
        [c for c in guide_cues if c != quiz_cue]
        + [c for c in guide_cues if c == quiz_cue]
        + [i for i in range(len(lines)) if i != quiz_cue and i not in guide_cues]
        + ([quiz_cue] if quiz_cue is not None and quiz_cue not in guide_cues else [])
    )
    for idx in ordered_starts:
        window = try_window(idx)
        if window is not None:
            return window, None

    for idx in ordered_starts:
        if good_cue(idx):
            s0, e0 = times[idx]
            if (e0 - s0) >= 1800:
                return {"firstCue": idx, "lastCue": idx, "startMs": s0, "endMs": e0}, None
    return None, "no_eligible_preview"


def analyze_context(
    guide: dict | None,
    notes: dict,
    lines: list[str],
    *,
    quiz_anchor: str = "",
) -> tuple[dict | None, str | None]:
    topics = [
        t.strip()
        for t in (guide or {}).get("topics", [])
        if isinstance(t, str) and 2 <= len(t.strip()) <= 44
    ][:3]
    prereqs = []
    seen_zh = set()
    anchor_low = (quiz_anchor or "").strip().lower()
    for raw_cue in sorted(notes.keys(), key=lambda k: int(k)):
        cue = int(raw_cue)
        if not (0 <= cue < len(lines)):
            continue
        for entry in notes[raw_cue]:
            if not isinstance(entry, (list, tuple)) or len(entry) < 2:
                continue
            term, meaning = str(entry[0]).strip(), str(entry[1]).strip()
            if not term or not meaning or _BAD_TEXT_RE.search(meaning):
                continue
            if meaning.startswith("原句與另一段都有「") or meaning.startswith("對照原句中的「"):
                continue
            if anchor_low and (anchor_low in term.lower() or term.lower() in anchor_low):
                continue
            if not _HAN_RE.search(meaning) or len(meaning) < 6 or len(meaning) > 120:
                continue
            if meaning in seen_zh:
                continue
            seen_zh.add(meaning)
            prereqs.append({"textZh": meaning, "cue": cue})
            if len(prereqs) >= 2:
                break
        if len(prereqs) >= 2:
            break
    if not topics and not prereqs:
        return None, "no_grounded_context"
    return {"topics": topics, "prerequisites": prereqs}, None


def analysis_rebuild_key(
    *,
    source_id: str,
    audio_sha256: str | None,
    srt_sha256: str,
    kit_sha256: str | None,
    lexicon_id: str | None,
) -> str:
    payload = {
        "sourceId": source_id,
        "audioSha256": audio_sha256 or "",
        "srtSha256": srt_sha256,
        "kitSha256": kit_sha256 or "",
        "version": ANALYSIS_VERSION,
        "analyzer": ANALYZER_ID,
        "tokenRule": TOKEN_RULE,
        "lexicon": lexicon_id or "none",
        "syntaxMethod": SYNTAX_METHOD,
    }
    return sha256(json.dumps(payload, sort_keys=True, separators=(",", ":")).encode("utf-8")).hexdigest()


def analyze_article(
    *,
    srt_text: str,
    times: list[tuple[int, int]],
    lines: list[str],
    notes: dict,
    guide: dict | None,
    sound: bool = True,
    kind: str = "news",
    decoded_duration_ms: int | None = None,
    quiz_cue: int | None = None,
    quiz_anchor: str = "",
    lexicon_path: Path | None = DEFAULT_LEXICON_PATH,
) -> dict:
    """Compute the V1 6-item analysis object deterministically."""
    missing: dict[str, str] = {}
    out: dict = {
        "version": ANALYSIS_VERSION,
        "analyzer": ANALYZER_ID,
        "voice": "synthetic" if kind == "podcast" else "authentic",
    }

    pace, pace_err = analyze_pace(
        times,
        lines,
        sound=sound,
        decoded_duration_ms=decoded_duration_ms,
    )
    if pace is not None:
        out["pace"] = pace
    elif pace_err:
        missing["pace"] = pace_err

    sentences, complete_sentences, sent_err = analyze_sentences(lines)
    if sentences is not None:
        out["sentences"] = sentences
    elif sent_err:
        missing["sentences"] = sent_err

    lexicon = load_lexicon(lexicon_path)
    vocab, vocab_err = analyze_vocabulary(lines, lexicon)
    if vocab is not None:
        out["vocabulary"] = vocab
    elif vocab_err:
        missing["vocabulary"] = vocab_err

    syntax, syntax_err = analyze_syntax(complete_sentences)
    if syntax is not None:
        out["syntax"] = syntax
    elif syntax_err:
        missing["syntax"] = syntax_err

    zh_lines = _extract_zh_lines(srt_text, len(lines))
    preview, preview_err = analyze_preview(
        times,
        lines,
        zh_lines,
        guide,
        sound=sound,
        quiz_cue=quiz_cue,
    )
    if preview is not None:
        out["preview"] = preview
    elif preview_err:
        missing["preview"] = preview_err

    context, context_err = analyze_context(
        guide,
        notes,
        lines,
        quiz_anchor=quiz_anchor,
    )
    if context is not None:
        out["context"] = context
    elif context_err:
        missing["context"] = context_err

    out["missing"] = missing
    return out


def validate_analysis(analysis: dict, cue_count: int, *, kind: str = "news") -> None:
    """Strict structural & invariant validation for check_issue.py."""
    if not isinstance(analysis, dict):
        raise ValueError("analysis must be an object")
    if analysis.get("version") != ANALYSIS_VERSION or not isinstance(analysis.get("analyzer"), str):
        raise ValueError("Invalid analysis version or analyzer")
    expected_voice = "synthetic" if kind == "podcast" else "authentic"
    if analysis.get("voice") != expected_voice:
        raise ValueError(f"Expected voice={expected_voice}, got {analysis.get('voice')!r}")
    missing = analysis.get("missing")
    if not isinstance(missing, dict):
        raise ValueError("analysis.missing must be a dict")

    if "pace" in analysis:
        p = analysis["pace"]
        if not (
            isinstance(p, dict)
            and isinstance(p.get("words"), int) and p["words"] >= 40
            and isinstance(p.get("spanMs"), int) and p["spanMs"] >= 20000
            and isinstance(p.get("wpm"), int) and 55 <= p["wpm"] <= 320
            and isinstance(p.get("coverage"), (int, float)) and 0.70 <= p["coverage"] <= 1.0
        ):
            raise ValueError("Invalid analysis.pace")

    if "sentences" in analysis:
        s = analysis["sentences"]
        if not (
            isinstance(s, dict)
            and isinstance(s.get("count"), int) and s["count"] >= 3
            and isinstance(s.get("meanWords"), (int, float)) and s["meanWords"] >= 3
        ):
            raise ValueError("Invalid analysis.sentences")

    if "vocabulary" in analysis:
        v = analysis["vocabulary"]
        bands = v.get("bands") if isinstance(v, dict) else None
        required_keys = {"top1000", "next2000", "otherKnown", "properNames", "unknown"}
        if not (
            isinstance(v, dict)
            and isinstance(v.get("lexicon"), str) and v["lexicon"]
            and isinstance(v.get("total"), int) and v["total"] > 0
            and isinstance(bands, dict) and set(bands.keys()) == required_keys
            and all(isinstance(bands[k], int) and bands[k] >= 0 for k in required_keys)
            and sum(bands.values()) == v["total"]
        ):
            raise ValueError("Invalid analysis.vocabulary")

    if "syntax" in analysis:
        sx = analysis["syntax"]
        if not (
            isinstance(sx, dict)
            and isinstance(sx.get("method"), str) and sx["method"]
            and isinstance(sx.get("assessed"), int) and sx["assessed"] >= 3
            and isinstance(sx.get("multiClause"), int) and 0 <= sx["multiClause"] <= sx["assessed"]
        ):
            raise ValueError("Invalid analysis.syntax")
        for sample in sx.get("samples", []):
            if not (isinstance(sample, dict) and isinstance(sample.get("cue"), int) and 0 <= sample["cue"] < cue_count):
                raise ValueError("Invalid analysis.syntax sample cue")

    if "preview" in analysis:
        pr = analysis["preview"]
        if not (
            isinstance(pr, dict)
            and isinstance(pr.get("firstCue"), int) and isinstance(pr.get("lastCue"), int)
            and 0 <= pr["firstCue"] <= pr["lastCue"] < cue_count
            and isinstance(pr.get("startMs"), int) and isinstance(pr.get("endMs"), int)
            and 0 <= pr["startMs"] < pr["endMs"]
            and (pr["endMs"] - pr["startMs"]) <= 12500
        ):
            raise ValueError("Invalid analysis.preview")

    if "context" in analysis:
        cx = analysis["context"]
        if not isinstance(cx, dict) or not isinstance(cx.get("topics"), list) or len(cx["topics"]) > 3:
            raise ValueError("Invalid analysis.context topics")
        for prq in cx.get("prerequisites", []):
            if not (
                isinstance(prq, dict)
                and isinstance(prq.get("textZh"), str) and prq["textZh"].strip()
                and isinstance(prq.get("cue"), int) and 0 <= prq["cue"] < cue_count
            ):
                raise ValueError("Invalid analysis.context prerequisite")

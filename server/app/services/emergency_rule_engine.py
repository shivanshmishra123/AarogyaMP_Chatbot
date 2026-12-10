"""
AarogyaMP — Emergency Rule Engine (Milestone 1)
Person B owns this file.

⚠️  SAFETY-CRITICAL FILE — READ BEFORE EDITING:
    - This is the deterministic safety floor. It runs BEFORE the LLM (Stage 3 of pipeline).
    - If this returns is_emergency=True, the LLM is SKIPPED ENTIRELY (ai_status="skipped").
    - A crash, timeout, or unavailable LLM must NEVER suppress an emergency flag.
    - Thresholds and keyword lists in emergency_rules.yaml must be authored/approved
      by a qualified clinician — see AGENTS.md rule 4 and Reference §18.
    - Never invent or guess thresholds. Flag the requirement; don't fill in values.

Rules are loaded from server/app/data/emergency_rules.yaml ONCE at module import
(pure in-memory logic after that — no repeated file I/O).
"""
import re
import unicodedata
from dataclasses import dataclass, field
from pathlib import Path
from typing import Dict, List, Optional

import yaml


# ── Result dataclass ──────────────────────────────────────────

@dataclass
class EmergencyResult:
    is_emergency: bool
    triggers: List[dict] = field(default_factory=list)   # [{rule_id, description}]


# ── Load rules once at module import ─────────────────────────

_RULES_PATH = Path(__file__).parent.parent / "data" / "emergency_rules.yaml"


def _load_rules() -> List[dict]:
    """Load and structurally validate emergency rules at import time."""
    with open(_RULES_PATH, encoding="utf-8") as f:
        data = yaml.safe_load(f)
    if not isinstance(data, dict):
        raise ValueError("emergency_rules.yaml must contain a mapping at the top level")
    rules = data.get("emergency_rules", [])
    if not isinstance(rules, list):
        raise ValueError("emergency_rules.yaml: emergency_rules must be a list")
    for rule in rules:
        if not isinstance(rule, dict) or not isinstance(rule.get("id"), str):
            raise ValueError("emergency_rules.yaml: every rule needs a string id")
        thresholds = rule.get("thresholds")
        if thresholds is not None:
            if not isinstance(thresholds, dict):
                raise ValueError(f"emergency_rules.yaml: thresholds for {rule['id']} must be a mapping")
            for key, value in thresholds.items():
                if value is not None and not isinstance(value, (int, float)):
                    raise ValueError(f"emergency_rules.yaml: threshold {key} must be numeric")
        for field_name in ("keywords", "keywords_en_extra", "keywords_hi", "keywords_hinglish"):
            values = rule.get(field_name)
            if values is not None and (not isinstance(values, list) or not all(isinstance(v, str) and v.strip() for v in values)):
                raise ValueError(f"emergency_rules.yaml: {field_name} must be a list of non-empty strings")
        combinations = rule.get("combinations")
        if combinations is not None:
            if not isinstance(combinations, list) or not all(isinstance(c, dict) for c in combinations):
                raise ValueError("emergency_rules.yaml: combinations must be a list of mappings")
            for combo in combinations:
                spec = combo.get("vitals") or combo.get("thresholds") or {}
                if spec and not isinstance(spec, dict):
                    raise ValueError("emergency_rules.yaml: combination vitals must be a mapping")
    return rules


_RULES: List[dict] = _load_rules()


def _get_rule(rule_id: str) -> dict:
    """Look up a rule by its ID from the pre-loaded rules list."""
    for rule in _RULES:
        if rule.get("id") == rule_id:
            return rule
    return {}


# ── Individual rule checks ───────────────────────────────────

def _check_vitals_critical(
    temperature_f: Optional[float],
    heart_rate_bpm: Optional[int],
    systolic_bp: Optional[int],
    diastolic_bp: Optional[int],
    spo2_pct: Optional[int],
) -> Optional[dict]:
    """
    EMG_VITALS_CRITICAL: compare each provided vital against the
    clinician-approved thresholds in emergency_rules.yaml.
    Returns a trigger dict if ANY vital breaches a threshold, else None.
    If thresholds are null/missing, no trigger fires (safe default).
    """
    rule = _get_rule("EMG_VITALS_CRITICAL")
    thresholds: Dict = rule.get("thresholds", {})
    if not thresholds:
        return None

    reasons: List[str] = []

    # Temperature
    if temperature_f is not None:
        t_max = thresholds.get("temperature_f_max")
        t_min = thresholds.get("temperature_f_min")
        if t_max is not None and temperature_f > t_max:
            reasons.append(f"Temperature {temperature_f}°F exceeds {t_max}°F")
        if t_min is not None and temperature_f < t_min:
            reasons.append(f"Temperature {temperature_f}°F below {t_min}°F")

    # Heart rate
    if heart_rate_bpm is not None:
        hr_max = thresholds.get("heart_rate_bpm_max")
        hr_min = thresholds.get("heart_rate_bpm_min")
        if hr_max is not None and heart_rate_bpm > hr_max:
            reasons.append(f"Heart rate {heart_rate_bpm} bpm exceeds {hr_max} bpm")
        if hr_min is not None and heart_rate_bpm < hr_min:
            reasons.append(f"Heart rate {heart_rate_bpm} bpm below {hr_min} bpm")

    # Systolic BP
    if systolic_bp is not None:
        sbp_max = thresholds.get("systolic_bp_max")
        sbp_min = thresholds.get("systolic_bp_min")
        if sbp_max is not None and systolic_bp > sbp_max:
            reasons.append(f"Systolic BP {systolic_bp} mmHg exceeds {sbp_max} mmHg")
        if sbp_min is not None and systolic_bp < sbp_min:
            reasons.append(f"Systolic BP {systolic_bp} mmHg below {sbp_min} mmHg")

    # Diastolic BP (only evaluated when a clinician supplies thresholds)
    if diastolic_bp is not None:
        dbp_max = thresholds.get("diastolic_bp_max")
        dbp_min = thresholds.get("diastolic_bp_min")
        if dbp_max is not None and diastolic_bp > dbp_max:
            reasons.append(f"Diastolic BP {diastolic_bp} mmHg exceeds {dbp_max} mmHg")
        if dbp_min is not None and diastolic_bp < dbp_min:
            reasons.append(f"Diastolic BP {diastolic_bp} mmHg below {dbp_min} mmHg")

    # SpO2
    if spo2_pct is not None:
        spo2_min = thresholds.get("spo2_pct_min")
        if spo2_min is not None and spo2_pct < spo2_min:
            reasons.append(f"SpO2 {spo2_pct}% below {spo2_min}%")

    if reasons:
        return {
            "rule_id": "EMG_VITALS_CRITICAL",
            "description": "Vitals indicate potential emergency: " + "; ".join(reasons),
        }
    return None


def _normalize_text(value: str) -> str:
    """Normalize Unicode, apostrophes, hyphens, NBSPs and punctuation."""
    text = unicodedata.normalize("NFKC", value or "")
    for ch in ("\u2019", "\u2018", "\u02bc", "\u2032", "`"):
        text = text.replace(ch, "'")
    text = text.lower().replace("'", "")
    text = re.sub(r"[^\w]+" , " ", text, flags=re.UNICODE)
    return " ".join(text.split())


_NEGATORS = {"not", "no", "never", "without", "denies", "denied", "deny", "nahi", "nahin"}


def _is_negated(tokens: List[str], index: int) -> bool:
    window = tokens[max(0, index - 6):index]
    if any(tok in _NEGATORS for tok in window):
        return True
    joined = " ".join(window)
    return "family history" in joined or joined.endswith("history of") or "history of" in joined


def _keyword_matches(text: str, keyword: str) -> bool:
    haystack = f" {_normalize_text(text)} "
    needle = _normalize_text(keyword).strip()
    if not needle:
        return False
    tokens = haystack.split()
    needle_tokens = needle.split()
    width = len(needle_tokens)
    for i in range(len(tokens) - width + 1):
        if tokens[i:i + width] == needle_tokens and not _is_negated(tokens, i):
            return True
    return False


def _check_keyword_match(raw_text: str) -> Optional[dict]:
    """
    EMG_KEYWORD_MATCH: Unicode-normalized, punctuation-tolerant matching over
    the approved English/Hindi/Hinglish keyword lists, with simple negation
    and family-history scope handling. No new clinical phrases are added here.
    """
    rule = _get_rule("EMG_KEYWORD_MATCH")
    keywords: List[str] = (
        rule.get("keywords", [])
        + rule.get("keywords_en_extra", [])
        + rule.get("keywords_hi", [])
        + rule.get("keywords_hinglish", [])
    )
    if not keywords:
        return None
    matched = [kw for kw in keywords if _keyword_matches(raw_text, kw)]
    if matched:
        return {
            "rule_id": "EMG_KEYWORD_MATCH",
            "description": "Patient description matches emergency keywords: " + ", ".join(matched),
        }
    return None


def _check_combination(
    raw_text: str,
    temperature_f: Optional[float],
    heart_rate_bpm: Optional[int],
    systolic_bp: Optional[int],
    diastolic_bp: Optional[int],
    spo2_pct: Optional[int],
) -> Optional[dict]:
    """
    EMG_COMBINATION evaluator (no clinical values invented here).

    Supported YAML shape per combination:
      - description: str
      - keywords: [all must appear]  (aliases: all_keywords)
      - any_keywords: [any one may appear]
      - vitals: {field_lt|field_lte|field_gt|field_gte|field_min|field_max|field: number}
    A combination with no keyword/vital constraints never fires.
    """
    rule = _get_rule("EMG_COMBINATION")
    combinations: List[dict] = rule.get("combinations", []) or []
    if not combinations:
        return None
    values = {
        "temperature_f": temperature_f,
        "heart_rate_bpm": heart_rate_bpm,
        "systolic_bp": systolic_bp,
        "diastolic_bp": diastolic_bp,
        "spo2_pct": spo2_pct,
    }
    normalized = _normalize_text(raw_text)
    for combo in combinations:
        if not isinstance(combo, dict):
            continue
        required = combo.get("keywords") or combo.get("all_keywords") or []
        alternatives = combo.get("any_keywords") or []
        if not isinstance(required, list) or not isinstance(alternatives, list):
            continue
        if required and not all(_keyword_matches(normalized, str(k)) for k in required):
            continue
        if alternatives and not any(_keyword_matches(normalized, str(k)) for k in alternatives):
            continue
        spec = combo.get("vitals") or combo.get("thresholds") or {}
        if not isinstance(spec, dict):
            continue
        ok = True
        for key, expected in spec.items():
            field_name = key
            op = "eq"
            for suffix, operator in (("_lte","<="),("_lt","<"),("_gte",">="),("_gt",">"),("_min",">="),("_max","<=")):
                if key.endswith(suffix):
                    field_name = key[: -len(suffix)]
                    op = operator
                    break
            actual = values.get(field_name)
            if actual is None or not isinstance(expected, (int, float)):
                ok = False
                break
            if op == "<" and not actual < expected: ok = False
            elif op == "<=" and not actual <= expected: ok = False
            elif op == ">" and not actual > expected: ok = False
            elif op == ">=" and not actual >= expected: ok = False
            elif op == "eq" and not actual == expected: ok = False
            if not ok:
                break
        if ok and (required or alternatives or spec):
            return {"rule_id": "EMG_COMBINATION", "description": str(combo.get("description") or "Emergency combination pattern matched")}
    return None


# ── Public API ────────────────────────────────────────────────

def run(
    raw_text: str,
    temperature_f: Optional[float] = None,
    heart_rate_bpm: Optional[int] = None,
    systolic_bp: Optional[int] = None,
    diastolic_bp: Optional[int] = None,
    spo2_pct: Optional[int] = None,
) -> EmergencyResult:
    """
    Deterministic emergency check. Returns immediately with is_emergency=True
    if any rule trips — no LLM call follows.

    Must complete in well under 1 second (no I/O, pure logic after module load).
    """
    triggers: List[dict] = []

    # Rule 1: Critical vitals
    vitals_trigger = _check_vitals_critical(
        temperature_f, heart_rate_bpm, systolic_bp, diastolic_bp, spo2_pct,
    )
    if vitals_trigger:
        triggers.append(vitals_trigger)

    # Rule 2: Emergency keyword match
    keyword_trigger = _check_keyword_match(raw_text)
    if keyword_trigger:
        triggers.append(keyword_trigger)

    # Rule 3: Symptom + vitals combination
    combo_trigger = _check_combination(
        raw_text, temperature_f, heart_rate_bpm, systolic_bp, diastolic_bp, spo2_pct,
    )
    if combo_trigger:
        triggers.append(combo_trigger)

    return EmergencyResult(
        is_emergency=len(triggers) > 0,
        triggers=triggers,
    )


"""
AarogyaMP — Specialty Mapper
Person B owns this file.

Loads specialty_map.yaml ONCE at module import, then provides:
  - canonicalize(llm_specialty) -> exact fixed-list value or None
  - resolve(llm_specialty) -> canonical value or the validated default
  - specialty_from_keywords(text) -> deterministic keyword fallback or None
  - get_all_specialties() -> full fixed specialty list (fed to LLM prompt)

The LLM must pick recommended_specialty ONLY from this fixed list.
"""
from pathlib import Path
from typing import List, Optional

import yaml

_MAP_PATH = Path(__file__).parent.parent / "data" / "specialty_map.yaml"


def _load_specialty_map() -> dict:
    with open(_MAP_PATH, encoding="utf-8") as f:
        data = yaml.safe_load(f)
    if not isinstance(data, dict):
        raise ValueError("specialty_map.yaml must contain a mapping at the top level")
    rules = data.get("specialty_rules")
    if not isinstance(rules, list) or not rules:
        raise ValueError("specialty_map.yaml: specialty_rules must be a non-empty list")
    seen = set()
    for rule in rules:
        if not isinstance(rule, dict):
            raise ValueError("specialty_map.yaml: every specialty rule must be a mapping")
        specialty = rule.get("specialty")
        if not isinstance(specialty, str) or not specialty.strip():
            raise ValueError("specialty_map.yaml: every rule needs a non-empty specialty")
        if specialty in seen:
            raise ValueError(f"specialty_map.yaml: duplicate specialty {specialty!r}")
        seen.add(specialty)
        keywords = rule.get("keywords")
        if keywords is not None and (
            not isinstance(keywords, list)
            or not all(isinstance(k, str) and k.strip() for k in keywords)
        ):
            raise ValueError(f"specialty_map.yaml: keywords for {specialty!r} must be strings")
    default = data.get("default_specialty", "General Physician")
    if default not in seen:
        raise ValueError("specialty_map.yaml: default_specialty must be in the fixed list")
    return data


_MAP_DATA: dict = _load_specialty_map()
_DEFAULT_SPECIALTY: str = _MAP_DATA.get("default_specialty", "General Physician")
_VALID_SPECIALTIES: List[str] = [
    rule["specialty"] for rule in _MAP_DATA.get("specialty_rules", [])
]

_ALIASES = {
    "gynecologist": "Gynecologist / Obstetrician",
    "gynaecologist": "Gynecologist / Obstetrician",
    "gynecologist / obstetrician": "Gynecologist / Obstetrician",
    "orthopaedic specialist": "Orthopedic Specialist",
    "orthopedic": "Orthopedic Specialist",
    "general physician": "General Physician",
    "gp": "General Physician",
}


def _normalize(value: str) -> str:
    return " ".join(str(value).strip().lower().split())


def canonicalize(llm_specialty: Optional[str]) -> Optional[str]:
    """Return the exact canonical specialty, or None if not in the fixed list."""
    if not llm_specialty:
        return None
    normalized = _normalize(llm_specialty)
    lower_map = {_normalize(s): s for s in _VALID_SPECIALTIES}
    if normalized in lower_map:
        return lower_map[normalized]
    return _ALIASES.get(normalized)


def resolve(llm_specialty: Optional[str]) -> str:
    return canonicalize(llm_specialty) or _DEFAULT_SPECIALTY


def specialty_from_keywords(text: Optional[str]) -> Optional[str]:
    """Deterministic keyword fallback when the LLM is unavailable."""
    if not text:
        return None
    lowered = text.lower()
    for rule in _MAP_DATA.get("specialty_rules", []):
        for keyword in rule.get("keywords") or []:
            if isinstance(keyword, str) and keyword.lower() in lowered:
                return rule["specialty"]
    return None


def get_all_specialties() -> List[str]:
    return list(_VALID_SPECIALTIES)

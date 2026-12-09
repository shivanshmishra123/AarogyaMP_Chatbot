"""
AarogyaMP — Vitals Validator
Person A owns this file (it validates range/sanity, not clinical thresholds).

Purpose: flag obviously-invalid vitals (e.g. HR=0, temp=150°F) BEFORE the pipeline
runs — send back to patient for correction, don't silently pass garbage to the LLM.

⚠️  These are SANITY bounds, not clinical emergency thresholds.
    Clinical thresholds live in emergency_rule_engine.py + emergency_rules.yaml
    and are owned by Person B / require clinician sign-off.

Sanity bounds are intentionally wide: they only reject physically impossible or
clearly mistyped values. A value inside these bounds is still passed to the
deterministic emergency rule engine for the real clinical check.
"""
from dataclasses import dataclass, field
from typing import List, Optional


# Sanity bounds — NOT clinical thresholds. See module docstring.
TEMPERATURE_F_MIN = 80.0
TEMPERATURE_F_MAX = 115.0
HEART_RATE_BPM_MIN = 20
HEART_RATE_BPM_MAX = 250
SYSTOLIC_BP_MIN = 50
SYSTOLIC_BP_MAX = 250
DIASTOLIC_BP_MIN = 20
DIASTOLIC_BP_MAX = 150
SPO2_PCT_MIN = 50
SPO2_PCT_MAX = 100
AGE_MIN = 0
AGE_MAX = 120


@dataclass
class VitalsValidationResult:
    is_valid: bool
    flagged_fields: List[str] = field(default_factory=list)
    messages: List[str] = field(default_factory=list)


def _out_of_range(value, lower, upper) -> bool:
    return value is not None and not (lower <= value <= upper)


def validate_vitals(
    temperature_f: Optional[float] = None,
    heart_rate_bpm: Optional[int] = None,
    systolic_bp: Optional[int] = None,
    diastolic_bp: Optional[int] = None,
    spo2_pct: Optional[int] = None,
    age: Optional[int] = None,
) -> VitalsValidationResult:
    """
    Range-check vitals for obviously-invalid values.
    This is NOT the clinical emergency-threshold check — see emergency_rule_engine.py.

    Returns flagged field names and human-readable messages for the patient.
    Missing values are allowed (vitals are optional).
    """
    flagged: List[str] = []
    messages: List[str] = []

    if _out_of_range(temperature_f, TEMPERATURE_F_MIN, TEMPERATURE_F_MAX):
        flagged.append("temperature_f")
        messages.append(
            f"Temperature {temperature_f}°F is outside the plausible range "
            f"({TEMPERATURE_F_MIN:g}–{TEMPERATURE_F_MAX:g}°F)."
        )

    if _out_of_range(heart_rate_bpm, HEART_RATE_BPM_MIN, HEART_RATE_BPM_MAX):
        flagged.append("heart_rate_bpm")
        messages.append(
            f"Heart rate {heart_rate_bpm} bpm is outside the plausible range "
            f"({HEART_RATE_BPM_MIN}–{HEART_RATE_BPM_MAX} bpm)."
        )

    if _out_of_range(systolic_bp, SYSTOLIC_BP_MIN, SYSTOLIC_BP_MAX):
        flagged.append("systolic_bp")
        messages.append(
            f"Systolic BP {systolic_bp} mmHg is outside the plausible range "
            f"({SYSTOLIC_BP_MIN}–{SYSTOLIC_BP_MAX} mmHg)."
        )

    if _out_of_range(diastolic_bp, DIASTOLIC_BP_MIN, DIASTOLIC_BP_MAX):
        flagged.append("diastolic_bp")
        messages.append(
            f"Diastolic BP {diastolic_bp} mmHg is outside the plausible range "
            f"({DIASTOLIC_BP_MIN}–{DIASTOLIC_BP_MAX} mmHg)."
        )

    # BP needs both numbers to be meaningful; reject a half-filled pair rather
    # than letting it look clinically valid downstream.
    if (systolic_bp is None) != (diastolic_bp is None):
        missing = "diastolic_bp" if diastolic_bp is None else "systolic_bp"
        if missing not in flagged:
            flagged.append(missing)
            messages.append("Blood pressure needs both systolic and diastolic values.")

    if (
        systolic_bp is not None
        and diastolic_bp is not None
        and systolic_bp <= diastolic_bp
    ):
        for field_name in ("systolic_bp", "diastolic_bp"):
            if field_name not in flagged:
                flagged.append(field_name)
        messages.append("Systolic BP must be higher than diastolic BP.")

    if _out_of_range(spo2_pct, SPO2_PCT_MIN, SPO2_PCT_MAX):
        flagged.append("spo2_pct")
        messages.append(
            f"SpO2 {spo2_pct}% is outside the plausible range "
            f"({SPO2_PCT_MIN}–{SPO2_PCT_MAX}%)."
        )

    if _out_of_range(age, AGE_MIN, AGE_MAX):
        flagged.append("age")
        messages.append(f"Age {age} is outside the plausible range ({AGE_MIN}–{AGE_MAX}).")

    return VitalsValidationResult(
        is_valid=len(flagged) == 0,
        flagged_fields=flagged,
        messages=messages,
    )

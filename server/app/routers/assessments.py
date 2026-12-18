"""
AarogyaMP — Assessments router
Person B owns this file.

Endpoints:
  POST /api/assessments
  GET  /api/assessments/{assessment_id}

Pipeline (Reference §8):
  Stage 1: intake — persist SymptomReport
  Stage 2: vitals_validator.run() — reject obviously-invalid values (400)
  Stage 3: emergency_rule_engine.run()  ← deterministic, always runs first
  Stage 4: ai_symptom_engine.analyze()  ← only if NOT emergency
  Stage 5: specialty_mapper.resolve()   ← cross-check LLM specialty pick
  Stage 6: persist AIAssessment row

ID design (no frozen-schema change): the same UUID is used for
SymptomReport.id and AIAssessment.id, and is returned as `assessment_id`.
That makes the existing `assessment_id` usable as `symptom_report_id` when the
patient starts a consultation, so the doctor queue can retrieve the AI read.
"""
import json
import logging
import uuid
from typing import Optional

from fastapi import APIRouter, Depends, HTTPException, status
from sqlalchemy.orm import Session, sessionmaker

from app.auth import get_current_user, require_patient
from app.database import get_db
from app.models import AIAssessment, Consultation, SymptomReport, Vitals
from app.schemas import AssessmentRequest, AssessmentResponse, EmergencyTrigger, PossibleCondition
from app.services import ai_symptom_engine, emergency_rule_engine
from app.services.specialty_mapper import resolve as resolve_specialty, specialty_from_keywords
from app.services.vitals_validator import validate_vitals

logger = logging.getLogger(__name__)

router = APIRouter()


def _json_dumps(value) -> Optional[str]:
    if value is None:
        return None
    return json.dumps(value, ensure_ascii=False)


def _json_loads(value: Optional[str]):
    if not value:
        return None
    try:
        return json.loads(value)
    except (TypeError, ValueError):
        logger.warning("Could not parse stored assessment JSON: %r", value[:100])
        return None


def _persist_assessment(
    db: Session,
    *,
    assessment_id: str,
    patient_id: str,
    req: AssessmentRequest,
    is_emergency: bool,
    triggers: list,
    risk_level: str,
    possible_conditions: Optional[list],
    recommended_specialty: Optional[str],
    recommendation_text: Optional[str],
    ai_status: str,
    raw_ai_response: Optional[str],
    store_vitals: bool = True,
) -> bool:
    """
    Stage 1 + Stage 6 persistence. Uses one UUID for SymptomReport.id and
    AIAssessment.id so `assessment_id` doubles as `symptom_report_id`.

    Persistence failures must never suppress an emergency response: we log and
    return the assessment to the patient regardless.
    """
    try:
        report = SymptomReport(
            id=assessment_id,
            patient_id=patient_id,
            input_mode=req.input_mode,
            raw_text=req.raw_text,
            duration_text=req.duration_text,
        )
        db.add(report)

        if store_vitals and req.vitals is not None:
            db.add(
                Vitals(
                    symptom_report_id=assessment_id,
                    temperature_f=req.vitals.temperature_f,
                    heart_rate_bpm=req.vitals.heart_rate_bpm,
                    systolic_bp=req.vitals.systolic_bp,
                    diastolic_bp=req.vitals.diastolic_bp,
                    spo2_pct=req.vitals.spo2_pct,
                    flagged_invalid=_json_dumps([]),
                    source="manual",
                )
            )

        db.add(
            AIAssessment(
                id=assessment_id,
                symptom_report_id=assessment_id,
                risk_level=risk_level,
                is_emergency=is_emergency,
                emergency_triggers=_json_dumps(triggers) if triggers else None,
                possible_conditions=_json_dumps(possible_conditions),
                recommended_specialty=recommended_specialty,
                recommendation_text=recommendation_text,
                ai_status=ai_status,
                raw_ai_response=raw_ai_response,
            )
        )
        db.commit()
        return True
    except Exception:
        db.rollback()
        logger.exception(
            "Could not persist assessment %s — returning response without persistence",
            assessment_id,
        )
        return False


def _persist_with_retry(db: Session, **kwargs) -> bool:
    """Persist once, then retry once on a fresh session bound to the same DB."""
    if _persist_assessment(db, **kwargs):
        return True
    try:
        bind = db.get_bind()
    except Exception:
        return False
    RetrySession = sessionmaker(bind=bind, autoflush=False)
    with RetrySession() as retry_db:
        return _persist_assessment(retry_db, **kwargs)


@router.post("", response_model=AssessmentResponse)
async def submit_assessment(
    req: AssessmentRequest,
    current_user: dict = Depends(require_patient),
    db: Session = Depends(get_db),
):
    """
    POST /api/assessments — Reference §11.

    Runs the full assessment pipeline synchronously and persists the result.
    Requires an authenticated patient/doctor token; the report is owned by the
    caller.
    """
    assessment_id = str(uuid.uuid4())
    patient_id = current_user["user_id"]

    # ── Stage 2 (computed now, raised later): vitals sanity ────
    # Emergency detection runs BEFORE rejecting invalid vitals so a patient
    # with emergency symptoms plus a typo in a vital still gets guidance.
    validation = None
    if req.vitals is not None:
        validation = validate_vitals(
            temperature_f=req.vitals.temperature_f,
            heart_rate_bpm=req.vitals.heart_rate_bpm,
            systolic_bp=req.vitals.systolic_bp,
            diastolic_bp=req.vitals.diastolic_bp,
            spo2_pct=req.vitals.spo2_pct,
            age=req.vitals.age,
        )

    vitals_kwargs = {}
    if req.vitals:
        vitals_kwargs = {
            "temperature_f": req.vitals.temperature_f,
            "heart_rate_bpm": req.vitals.heart_rate_bpm,
            "systolic_bp": req.vitals.systolic_bp,
            "diastolic_bp": req.vitals.diastolic_bp,
            "spo2_pct": req.vitals.spo2_pct,
        }

    # ── Stage 3: Emergency rule engine (deterministic) ────────
    # Pass RAW vitals to the emergency check. Sanity-flagged values must
    # NOT be stripped first: the most extreme readings (e.g. 122°F from a
    # 50°C entry, SpO2 40%) are exactly the ones that must escalate, and
    # stripping them inverted that (worse value => less likely EMERGENCY).
    # Typo-safety is preserved by the threshold checks themselves: a
    # safe-side impossible value (SpO2=150) cannot trigger the engine
    # (<90% check) and still gets the 400 below if nothing triggers.
    # Safety bias: a dangerous-side typo may false-positive to the
    # emergency screen — acceptable vs. a reassuring Moderate.
    emergency_result = emergency_rule_engine.run(
        raw_text=req.raw_text,
        **vitals_kwargs,
    )

    if emergency_result.is_emergency:
        recommendation = (
            "Seek immediate emergency medical care. "
            "Call emergency services or go to the nearest emergency room NOW. "
            "Do not wait for a chat response."
        )
        persisted = _persist_with_retry(
            db,
            assessment_id=assessment_id,
            patient_id=patient_id,
            req=req,
            store_vitals=validation is None or validation.is_valid,
            is_emergency=True,
            triggers=emergency_result.triggers,
            risk_level="EMERGENCY",
            possible_conditions=None,
            recommended_specialty=None,
            recommendation_text=recommendation,
            ai_status="skipped",
            raw_ai_response=None,
        )
        if not persisted:
            logger.critical(
                "EMERGENCY assessment %s was not persisted; response still returned "
                "because emergency guidance must not be suppressed.",
                assessment_id,
            )
        return AssessmentResponse(
            assessment_id=assessment_id,
            is_emergency=True,
            risk_level="EMERGENCY",
            emergency_triggers=emergency_result.triggers,
            possible_conditions=None,
            recommended_specialty=None,
            recommendation_text=recommendation,
            ai_status="skipped",
        )

    if validation is not None and not validation.is_valid:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail=(
                "Some vitals look invalid. Please correct them and try again. "
                + " ".join(validation.messages)
            ),
        )

    # ── Stage 4: AI symptom engine (LLM call) ─────────────────
    ai_result, ai_status = await ai_symptom_engine.analyze(
        raw_text=req.raw_text,
        duration_text=req.duration_text,
        age=req.vitals.age if req.vitals else None,
        **vitals_kwargs,
    )

    # ── Stage 5: Specialty mapper ─────────────────────────────
    recommended_specialty = None
    if ai_result:
        recommended_specialty = resolve_specialty(ai_result.recommended_specialty)

    if ai_result:
        conditions = [
            {"name": c.name, "likelihood": c.likelihood}
            for c in ai_result.possible_conditions
        ]
        recommendation_text = ai_result.recommendation_text
        risk_level = ai_result.risk_level
        raw_ai_response = ai_symptom_engine.last_raw_response() or ai_result.model_dump_json()
    else:
        # AI unavailable — fallback to MODERATE, recommend seeing a doctor.
        conditions = None
        recommendation_text = (
            "AI assessment is temporarily unavailable. "
            "Based on the information provided, please consult a doctor. "
            "If symptoms worsen or you experience any emergency signs, "
            "seek immediate medical care."
        )
        risk_level = "MODERATE"
        ai_symptom_engine.record_degraded_fallback()
        recommended_specialty = specialty_from_keywords(req.raw_text) or "General Physician"
        if recommended_specialty != "General Physician":
            ai_symptom_engine.record_specialty_fallback()
        raw_ai_response = ai_symptom_engine.last_raw_response()

    # ── Stage 6: persist SymptomReport + Vitals + AIAssessment ─
    persisted = _persist_with_retry(
        db,
        assessment_id=assessment_id,
        patient_id=patient_id,
        req=req,
        is_emergency=False,
        triggers=[],
        risk_level=risk_level,
        possible_conditions=conditions,
        recommended_specialty=recommended_specialty,
        recommendation_text=recommendation_text,
        ai_status=ai_status,
        raw_ai_response=raw_ai_response,
    )
    if not persisted:
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="Assessment could not be saved. Please try again.",
        )

    return AssessmentResponse(
        assessment_id=assessment_id,
        is_emergency=False,
        risk_level=risk_level,
        emergency_triggers=None,
        possible_conditions=conditions,
        recommended_specialty=recommended_specialty,
        recommendation_text=recommendation_text,
        ai_status=ai_status,
    )


@router.get("/{assessment_id}", response_model=AssessmentResponse)
async def get_assessment(
    assessment_id: str,
    current_user: dict = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """
    GET /api/assessments/{assessment_id}

    Only the owning patient, or a doctor with a consultation linked to this
    symptom report, may read it.
    """
    assessment = db.query(AIAssessment).filter(AIAssessment.id == assessment_id).first()
    if not assessment:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail="Assessment not found",
        )

    user_id = current_user["user_id"]
    role = current_user.get("role")

    report = (
        db.query(SymptomReport)
        .filter(SymptomReport.id == assessment.symptom_report_id)
        .first()
    )

    allowed = False
    if role == "patient" and report and report.patient_id == user_id:
        allowed = True
    elif role == "doctor":
        doctor_user = current_user.get("user")
        if getattr(doctor_user, "verification_status", None) != "verified":
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail="Doctor account is pending verification",
            )
        linked = (
            db.query(Consultation)
            .filter(
                Consultation.symptom_report_id == assessment.symptom_report_id,
                Consultation.doctor_id == user_id,
            )
            .first()
        )
        allowed = linked is not None

    if not allowed:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="You do not have access to this assessment",
        )

    triggers = None
    if assessment.emergency_triggers:
        triggers = [EmergencyTrigger(**t) for t in (_json_loads(assessment.emergency_triggers) or [])]

    conditions = None
    if assessment.possible_conditions:
        conditions = [
            PossibleCondition(**c)
            for c in (_json_loads(assessment.possible_conditions) or [])
        ]

    return AssessmentResponse(
        assessment_id=assessment.id,
        is_emergency=assessment.is_emergency,
        risk_level=assessment.risk_level,
        emergency_triggers=triggers,
        possible_conditions=conditions,
        recommended_specialty=assessment.recommended_specialty,
        recommendation_text=assessment.recommendation_text,
        ai_status=assessment.ai_status,
    )


"""
AarogyaMP — Auth Router
Person A owns this file.

Endpoints:
  POST /api/auth/register
  POST /api/auth/login
  POST /api/auth/refresh
  POST /api/auth/logout
  GET  /api/auth/me
"""
import threading
import time
from datetime import datetime, timezone
from typing import Dict, List

from fastapi import APIRouter, Depends, HTTPException, Request, status
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session

from app.auth import (
    create_access_token,
    create_refresh_token,
    dummy_verify_password,
    get_current_user,
    get_user_by_token,
    hash_password,
    verify_password,
    verify_token,
)
from app.config import settings
from app.database import get_db
from app.models import Doctor, Patient, RefreshSession
from app.schemas import (
    AuthResponse,
    LoginRequest,
    LogoutRequest,
    RefreshRequest,
    RegisterRequest,
    UserProfileResponse,
)
from app.services.specialty_mapper import get_all_specialties

router = APIRouter()

_register_lock = threading.Lock()
_rate_lock = threading.Lock()
_rate_hits: Dict[str, List[float]] = {}


def _rate_limited(key: str, limit: int = 10, window_seconds: int = 60) -> bool:
    if settings.ENVIRONMENT.lower() == "test":
        return False
    now = time.monotonic()
    with _rate_lock:
        hits = [t for t in _rate_hits.get(key, []) if now - t < window_seconds]
        if len(hits) >= limit:
            _rate_hits[key] = hits
            return True
        hits.append(now)
        _rate_hits[key] = hits
        return False


def _client_ip(request: Request) -> str:
    return request.client.host if request.client else "unknown"


def _issue_tokens(db: Session, user_id: str, role: str) -> AuthResponse:
    token_data = {"sub": user_id, "role": role}
    access_token = create_access_token(token_data)
    refresh_token = create_refresh_token(token_data)
    payload = verify_token(refresh_token)
    jti = payload.get("jti")
    expires = payload.get("exp")
    if jti and expires:
        db.add(
            RefreshSession(
                jti=jti,
                user_id=user_id,
                role=role,
                expires_at=datetime.fromtimestamp(expires, tz=timezone.utc).replace(tzinfo=None),
            )
        )
        db.commit()
    return AuthResponse(access_token=access_token, refresh_token=refresh_token, role=role)


def _register_impl(req: RegisterRequest, db: Session):
    existing_patient = db.query(Patient).filter(Patient.phone == req.phone).first()
    existing_doctor = db.query(Doctor).filter(Doctor.phone == req.phone).first()
    if existing_patient or existing_doctor:
        raise HTTPException(
            status_code=status.HTTP_409_CONFLICT,
            detail="A user with this phone number already exists",
        )

    pw_hash = hash_password(req.password)

    if req.role == "patient":
        new_patient = Patient(
            name=req.name,
            phone=req.phone,
            email=req.email,
            password_hash=pw_hash,
        )
        db.add(new_patient)
        try:
            db.commit()
        except IntegrityError:
            db.rollback()
            raise HTTPException(
                status_code=status.HTTP_409_CONFLICT,
                detail="A user with this phone number already exists",
            )
        db.refresh(new_patient)
        user_id = new_patient.id
    elif req.role == "doctor":
        if not req.specialty:
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail="Doctor registration requires specialty",
            )
        if req.specialty not in get_all_specialties():
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail="Specialty must be one of the fixed AarogyaMP specialties",
            )
        new_doctor = Doctor(
            name=req.name,
            phone=req.phone,
            email=req.email,
            specialty=req.specialty,
            qualification=req.qualification,
            password_hash=pw_hash,
            verification_status="pending",
        )
        db.add(new_doctor)
        try:
            db.commit()
        except IntegrityError:
            db.rollback()
            raise HTTPException(
                status_code=status.HTTP_409_CONFLICT,
                detail="A user with this phone number already exists",
            )
        db.refresh(new_doctor)
        user_id = new_doctor.id
    else:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Invalid role specified",
        )

    return _issue_tokens(db, user_id, req.role)


@router.post("/register", response_model=AuthResponse, status_code=status.HTTP_201_CREATED)
def register(req: RegisterRequest, request: Request, db: Session = Depends(get_db)):
    if _rate_limited(f"register:{_client_ip(request)}:{req.phone}", limit=10):
        raise HTTPException(status_code=status.HTTP_429_TOO_MANY_REQUESTS, detail="Too many attempts. Try again later.")
    with _register_lock:
        return _register_impl(req, db)


@router.post("/login", response_model=AuthResponse)
def login(req: LoginRequest, request: Request, db: Session = Depends(get_db)):
    if _rate_limited(f"login:{_client_ip(request)}:{req.phone}", limit=10):
        raise HTTPException(status_code=status.HTTP_429_TOO_MANY_REQUESTS, detail="Too many login attempts. Try again later.")

    patient = db.query(Patient).filter(Patient.phone == req.phone).first()
    if patient and verify_password(req.password, patient.password_hash):
        return _issue_tokens(db, patient.id, "patient")

    doctor = db.query(Doctor).filter(Doctor.phone == req.phone).first()
    if doctor and verify_password(req.password, doctor.password_hash):
        return _issue_tokens(db, doctor.id, "doctor")

    if patient is None and doctor is None:
        dummy_verify_password(req.password)

    raise HTTPException(
        status_code=status.HTTP_401_UNAUTHORIZED,
        detail="Invalid phone number or password",
        headers={"WWW-Authenticate": "Bearer"},
    )


@router.post("/refresh", response_model=AuthResponse)
def refresh(req: RefreshRequest, db: Session = Depends(get_db)):
    try:
        payload = verify_token(req.refresh_token)
    except HTTPException:
        raise
    except Exception:
        raise HTTPException(status_code=status.HTTP_401_UNAUTHORIZED, detail="Invalid refresh token")
    if payload.get("type") != "refresh":
        raise HTTPException(status_code=status.HTTP_401_UNAUTHORIZED, detail="Expected a refresh token")

    jti = payload.get("jti")
    session_row = db.query(RefreshSession).filter(RefreshSession.jti == jti).first() if jti else None
    if session_row is None:
        raise HTTPException(status_code=status.HTTP_401_UNAUTHORIZED, detail="Invalid refresh token")
    if session_row.revoked_at is not None:
        # Reuse of a revoked token: invalidate the whole token family.
        now = datetime.utcnow()
        db.query(RefreshSession).filter(
            RefreshSession.user_id == session_row.user_id,
            RefreshSession.role == session_row.role,
            RefreshSession.revoked_at.is_(None),
        ).update({"revoked_at": now}, synchronize_session=False)
        db.commit()
        raise HTTPException(status_code=status.HTTP_401_UNAUTHORIZED, detail="Refresh token has been revoked")
    if session_row.expires_at <= datetime.utcnow():
        raise HTTPException(status_code=status.HTTP_401_UNAUTHORIZED, detail="Refresh token has expired")

    user_info = get_user_by_token(req.refresh_token, db, expected_type="refresh")
    session_row.revoked_at = datetime.utcnow()
    db.commit()
    return _issue_tokens(db, user_info["user_id"], user_info["role"])


@router.post("/logout")
def logout(req: LogoutRequest, current_user: dict = Depends(get_current_user), db: Session = Depends(get_db)):
    if req.refresh_token:
        try:
            payload = verify_token(req.refresh_token)
        except Exception:
            payload = {}
        jti = payload.get("jti")
        if jti:
            row = db.query(RefreshSession).filter(RefreshSession.jti == jti).first()
            if row and row.user_id == current_user["user_id"]:
                row.revoked_at = datetime.utcnow()
                db.commit()
    return {"logged_out": True}


@router.get("/me", response_model=UserProfileResponse)
def get_me(current_user: dict = Depends(get_current_user)):
    user_obj = current_user.get("user")
    role = current_user["role"]
    profile = UserProfileResponse(
        user_id=current_user["user_id"],
        role=role,
        name=current_user["name"],
        phone=current_user["phone"],
        email=getattr(user_obj, "email", None),
    )
    if role == "doctor" and user_obj is not None:
        profile.specialty = getattr(user_obj, "specialty", None)
        profile.qualification = getattr(user_obj, "qualification", None)
        profile.verification_status = getattr(user_obj, "verification_status", None)
    return profile

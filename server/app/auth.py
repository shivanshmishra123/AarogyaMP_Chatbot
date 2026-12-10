"""
AarogyaMP — Auth utilities & Dependency Guards
Person A owns this file.

Handles:
- JWT token creation (access + refresh tokens)
- JWT verification and decoding
- Password hashing using bcrypt
- FastAPI role-based dependency guards (patient_only, doctor_only)
"""
import uuid
from datetime import datetime, timedelta, timezone
from typing import Optional, Union

import bcrypt
import jwt
from fastapi import Depends, HTTPException, status
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer
from sqlalchemy.orm import Session

from app.config import settings
from app.database import get_db
from app.models import Doctor, Patient

security = HTTPBearer(auto_error=False)


def hash_password(password: str) -> str:
    """Hash a password using bcrypt."""
    pw_bytes = password.encode("utf-8")[:72]  # bcrypt max 72 bytes
    salt = bcrypt.gensalt()
    return bcrypt.hashpw(pw_bytes, salt).decode("utf-8")


def verify_password(plain: str, hashed: str) -> bool:
    """Verify a plain password against a bcrypt hash."""
    pw_bytes = plain.encode("utf-8")[:72]
    try:
        return bcrypt.checkpw(pw_bytes, hashed.encode("utf-8"))
    except Exception:
        return False


def create_access_token(data: dict, expires_delta: Optional[timedelta] = None) -> str:
    """Create a short-lived JWT access token."""
    to_encode = data.copy()
    now = datetime.now(timezone.utc)
    if expires_delta:
        expire = now + expires_delta
    else:
        expire = now + timedelta(minutes=settings.JWT_ACCESS_EXPIRE_MINUTES)
    to_encode.update({"exp": expire, "iat": now, "type": "access"})
    return jwt.encode(to_encode, settings.JWT_SECRET, algorithm="HS256")


# Valid bcrypt hash used only to spend comparable time on login misses.
_DUMMY_PASSWORD_HASH = "$2b$12$7z.P.rG0LdO9o1dF6wH12.rFmB2x09/jM1B51P6W.3w1Q7M0Qp6e6"


def create_refresh_token(data: dict) -> str:
    """Create a long-lived JWT refresh token with a server-tracked jti."""
    to_encode = data.copy()
    now = datetime.now(timezone.utc)
    expire = now + timedelta(days=settings.JWT_REFRESH_EXPIRE_DAYS)
    to_encode.update({"exp": expire, "iat": now, "type": "refresh", "jti": uuid.uuid4().hex})
    return jwt.encode(to_encode, settings.JWT_SECRET, algorithm="HS256")


def dummy_verify_password(plain: str) -> bool:
    """Run a bcrypt check against a dummy hash (timing equalization)."""
    return verify_password(plain, _DUMMY_PASSWORD_HASH)


def verify_token(token: str) -> dict:
    """Verify and decode a JWT token."""
    try:
        payload = jwt.decode(token, settings.JWT_SECRET, algorithms=["HS256"])
        return payload
    except jwt.ExpiredSignatureError:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Token has expired",
            headers={"WWW-Authenticate": "Bearer"},
        )
    except jwt.InvalidTokenError:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Could not validate credentials",
            headers={"WWW-Authenticate": "Bearer"},
        )


def get_user_by_token(token: str, db: Session, expected_type: str = "access") -> dict:
    """Helper to authenticate and fetch user from a JWT token (used in REST and WS)."""
    payload = verify_token(token)
    if payload.get("type") != expected_type:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail=f"Expected a {expected_type} token",
        )
    user_id = payload.get("sub")
    role = payload.get("role")

    if not user_id or not role:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Invalid token payload",
        )

    user: Optional[Union[Patient, Doctor]] = None
    if role == "patient":
        user = db.query(Patient).filter(Patient.id == user_id).first()
    elif role == "doctor":
        user = db.query(Doctor).filter(Doctor.id == user_id).first()

    if not user:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail=f"{role.capitalize()} not found",
        )

    return {
        "user_id": user.id,
        "role": role,
        "name": user.name,
        "phone": user.phone,
        "user": user,
    }


def get_current_user(
    credentials: Optional[HTTPAuthorizationCredentials] = Depends(security),
    db: Session = Depends(get_db),
) -> dict:
    """FastAPI dependency to extract and validate the current authenticated user."""
    if not credentials or not credentials.credentials:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Not authenticated",
            headers={"WWW-Authenticate": "Bearer"},
        )
    return get_user_by_token(credentials.credentials, db)


def require_patient(current_user: dict = Depends(get_current_user)) -> dict:
    """Guard restricting access strictly to patients."""
    if current_user.get("role") != "patient":
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Access restricted to patients only",
        )
    return current_user


def require_doctor(current_user: dict = Depends(get_current_user)) -> dict:
    """Guard restricting access strictly to verified doctors.

    Unverified/rejected doctors may still log in (so the app can show the
    "pending verification" screen), but they must not reach doctor-only data
    such as the patient queue or consultation controls.
    """
    if current_user.get("role") != "doctor":
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Access restricted to doctors only",
        )
    user = current_user.get("user")
    verification_status = getattr(user, "verification_status", None)
    if verification_status != "verified":
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Doctor account is pending verification",
        )
    return current_user

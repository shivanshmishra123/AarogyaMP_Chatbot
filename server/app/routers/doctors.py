"""
AarogyaMP — Doctors Router
Person A owns this file.

Endpoints:
  GET /api/doctors              — list verified doctors with optional specialty/location filter
  GET /api/doctors/{doctor_id} — fetch a single doctor by ID

Enforces server-side that only verified doctors are returned.
"""
from typing import Optional

import json

from fastapi import APIRouter, Depends, HTTPException, Query, status
from sqlalchemy.orm import Session

from app.database import get_db
from app.models import Doctor
from app.schemas import DoctorDetailResponse, DoctorListResponse, DoctorOut
from app.services.doctor_search import search_doctors

router = APIRouter()


@router.get("", response_model=DoctorListResponse)
def list_doctors(
    specialty: Optional[str] = Query(None, description="Filter by doctor specialty"),
    lat: Optional[float] = Query(None, ge=-90, le=90, description="Patient latitude for distance calculation"),
    lng: Optional[float] = Query(None, ge=-180, le=180, description="Patient longitude for distance calculation"),
    radius_km: Optional[float] = Query(None, ge=0, le=10000, description="Maximum radius in kilometers"),
    limit: int = Query(100, ge=1, le=500),
    db: Session = Depends(get_db),
):
    """
    List nearby verified doctors with optional specialty and radius filters.
    Strictly returns verified doctors only.
    """
    if radius_km is not None and (lat is None or lng is None):
        raise HTTPException(
            status_code=status.HTTP_422_UNPROCESSABLE_ENTITY,
            detail="radius_km requires both lat and lng",
        )
    doctors_data = search_doctors(
        db=db,
        specialty=specialty,
        lat=lat,
        lng=lng,
        radius_km=radius_km,
        limit=limit,
    )
    doctors_out = [DoctorOut(**doc) for doc in doctors_data]
    return DoctorListResponse(doctors=doctors_out)


@router.get("/{doctor_id}", response_model=DoctorDetailResponse)
def get_doctor(
    doctor_id: str,
    db: Session = Depends(get_db),
):
    """
    Fetch a single verified doctor by ID.
    Returns 404 if not found or not verified.
    NOTE: phone and address are returned here for the consultation chat screen.
          Do NOT fabricate or invent any doctor details — all data must come from the DB (Reference §3, §11).
    """
    doc = (
        db.query(Doctor)
        .filter(Doctor.id == doctor_id, Doctor.verification_status == "verified")
        .first()
    )
    if doc is None:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail="Doctor not found or not yet verified",
        )

    availability = None
    if doc.availability:
        try:
            availability = json.loads(doc.availability) if isinstance(doc.availability, str) else doc.availability
        except Exception:
            availability = None

    return DoctorOut(
        id=doc.id,
        name=doc.name,
        specialty=doc.specialty,
        qualification=doc.qualification,
        distance_km=None,  # not relevant for single-fetch context
        phone=doc.phone,
        email=doc.email,
        hospital=doc.hospital,
        address=doc.address,
        latitude=doc.latitude,
        longitude=doc.longitude,
        availability=availability,
        verification_status=doc.verification_status,
    )

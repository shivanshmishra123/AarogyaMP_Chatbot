#!/usr/bin/env python3
"""
AarogyaMP — Seed synthetic doctors into the database.
Owned by: Person A

Seeds doctors from app/lib/mocks/mock_doctors.json.
Sets a default password ('Doctor@123') for doctor testing logins.
"""
import json
import sys
from pathlib import Path

# Add server directory to path
server_dir = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(server_dir))

import bcrypt
from app.database import SessionLocal, init_db
from app.models import Doctor
from app.schemas import normalize_phone


def seed_doctors(quiet: bool = False):
    init_db()
    db = SessionLocal()

    try:
        candidates = [
            server_dir / "app" / "data" / "mock_doctors.json",
            server_dir.parent / "app" / "lib" / "mocks" / "mock_doctors.json",
            Path("/app/app/data/mock_doctors.json"),
        ]
        mock_path = None
        for p in candidates:
            if p.exists():
                mock_path = p
                break

        if mock_path is None:
            if not quiet:
                print("Mock doctors file not found in any known locations.")
            return

        with open(mock_path, "r", encoding="utf-8") as f:
            doctors_data = json.load(f)

        default_hash = bcrypt.hashpw(b"Doctor@123", bcrypt.gensalt()).decode("utf-8")
        seeded_count = 0

        for doc in doctors_data:
            existing = db.query(Doctor).filter(Doctor.id == doc["id"]).first()
            if not existing:
                new_doc = Doctor(
                    id=doc["id"],
                    name=doc["name"],
                    specialty=doc["specialty"],
                    qualification=doc.get("qualification"),
                    phone=normalize_phone(doc["phone"]),
                    email=doc.get("email"),
                    hospital=doc.get("hospital"),
                    address=doc.get("address"),
                    latitude=doc.get("latitude"),
                    longitude=doc.get("longitude"),
                    languages=json.dumps(doc.get("languages", [])),
                    availability=json.dumps(doc.get("availability", {})),
                    verification_status=doc.get("verification_status", "verified"),
                    password_hash=default_hash,
                )
                db.add(new_doc)
                seeded_count += 1
            else:
                # Update directory fields, but never silently undo an admin's
                # verification decision on an existing row.
                existing.name = doc["name"]
                existing.specialty = doc["specialty"]
                existing.phone = normalize_phone(doc["phone"])

        db.commit()
        if not quiet:
            print(f"Successfully seeded/verified {seeded_count} synthetic doctors into database.")
    except Exception:
        db.rollback()
        raise
    finally:
        db.close()


if __name__ == "__main__":
    seed_doctors()

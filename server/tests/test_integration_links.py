"""
AarogyaMP — Cross-track integration test: assessment → consultation → doctor queue.

This is the contract that used to be only true in mock mode:
  1. Patient submits an assessment (AI patched; no model required).
  2. The returned assessment_id is persisted and doubles as symptom_report_id.
  3. Patient starts a consultation with that symptom_report_id.
  4. Doctor queue returns the AI read + vitals attached to the consultation.
  5. Only the linked doctor (or owning patient) can read the assessment.
"""
from unittest.mock import patch

import pytest
from fastapi.testclient import TestClient
from sqlalchemy import create_engine
from sqlalchemy.orm import sessionmaker
from sqlalchemy.pool import StaticPool

from app.auth import create_access_token
from app.config import settings
from app.database import Base, get_db
from app.main import app
from app.models import Doctor
from app.schemas import LLMAssessmentOutput, PossibleCondition


engine = create_engine(
    "sqlite:///:memory:",
    connect_args={"check_same_thread": False},
    poolclass=StaticPool,
)
TestingSessionLocal = sessionmaker(autocommit=False, autoflush=False, bind=engine)


def override_get_db():
    db = TestingSessionLocal()
    try:
        yield db
    finally:
        db.close()


@pytest.fixture(autouse=True)
def setup_database():
    app.dependency_overrides[get_db] = override_get_db
    Base.metadata.drop_all(bind=engine)
    Base.metadata.create_all(bind=engine)
    yield
    app.dependency_overrides.pop(get_db, None)


@pytest.fixture
def client():
    with TestClient(app) as c:
        yield c


def _seed_doctor(verification_status="verified", suffix="001"):
    db = TestingSessionLocal()
    doctor = Doctor(
        id=f"doc_integration_{suffix}",
        name="Dr. Integration" if suffix == "001" else f"Dr. Integration {suffix}",
        specialty="General Physician",
        phone=f"+91-98888{suffix}",
        verification_status=verification_status,
        password_hash="$2b$12$not-a-real-hash-but-never-used-for-login",
    )
    db.add(doctor)
    db.commit()
    doctor_id = doctor.id
    db.close()
    token = create_access_token({"sub": doctor_id, "role": "doctor"})
    return doctor_id, token


def _register_patient(client):
    resp = client.post(
        "/api/auth/register",
        json={
            "name": "Integration Patient",
            "phone": "+91-9777700001",
            "password": "Pass@123",
            "role": "patient",
        },
    )
    assert resp.status_code == 201, resp.text
    return resp.json()["access_token"]


def _mock_ai_output():
    return LLMAssessmentOutput(
        risk_level="MODERATE",
        confidence="medium",
        possible_conditions=[
            PossibleCondition(name="Viral/febrile illness", likelihood="high"),
        ],
        supporting_symptoms=["fever", "headache"],
        recommended_specialty="General Physician",
        recommendation_text="Consult a general physician for evaluation.",
        disclaimer="This is an AI-generated possible-conditions read, not a medical diagnosis.",
    )


def test_assessment_links_to_consultation_and_doctor_queue(client):
    doctor_id, doctor_token = _seed_doctor()
    patient_token = _register_patient(client)

    payload = {
        "input_mode": "text",
        "raw_text": "I have fever since two days, headache and body pain.",
        "duration_text": "2 days",
        "vitals": {
            "temperature_f": 102.0,
            "heart_rate_bpm": 98,
            "systolic_bp": 130,
            "diastolic_bp": 85,
            "spo2_pct": 96,
            "age": 42,
        },
    }

    with patch(
        "app.services.ai_symptom_engine.analyze",
        return_value=(_mock_ai_output(), "ok"),
    ):
        assessment = client.post(
            "/api/assessments",
            json=payload,
            headers={"Authorization": f"Bearer {patient_token}"},
        )
    assert assessment.status_code == 200, assessment.text
    assessment_id = assessment.json()["assessment_id"]

    # The assessment is now a valid symptom_report_id.
    consultation = client.post(
        "/api/consultations",
        json={
            "doctor_id": doctor_id,
            "channel": "chat",
            "symptom_report_id": assessment_id,
        },
        headers={"Authorization": f"Bearer {patient_token}"},
    )
    assert consultation.status_code == 201, consultation.text
    consultation_id = consultation.json()["consultation_id"]

    queue = client.get(
        "/api/doctor/queue",
        headers={"Authorization": f"Bearer {doctor_token}"},
    )
    assert queue.status_code == 200, queue.text
    items = queue.json()
    assert len(items) == 1
    item = items[0]
    assert item["consultation_id"] == consultation_id
    assert item["assessment_id"] == assessment_id
    assert item["symptom_report_id"] == assessment_id
    assert item["risk_level"] == "MODERATE"
    assert item["ai_status"] == "ok"
    assert item["possible_conditions"][0]["name"] == "Viral/febrile illness"
    assert item["recommendation_text"]
    assert item["vitals"]["temperature_f"] == 102.0
    assert item["vitals"]["heart_rate_bpm"] == 98

    # The linked doctor can read the full assessment.
    doctor_get = client.get(
        f"/api/assessments/{assessment_id}",
        headers={"Authorization": f"Bearer {doctor_token}"},
    )
    assert doctor_get.status_code == 200

    # The owning patient can read it too.
    patient_get = client.get(
        f"/api/assessments/{assessment_id}",
        headers={"Authorization": f"Bearer {patient_token}"},
    )
    assert patient_get.status_code == 200


def test_unverified_doctor_cannot_access_queue(client):
    _doctor_id, doctor_token = _seed_doctor(verification_status="pending")

    queue = client.get(
        "/api/doctor/queue",
        headers={"Authorization": f"Bearer {doctor_token}"},
    )
    assert queue.status_code == 403
    assert "pending verification" in queue.json()["detail"]


def test_unlinked_doctor_cannot_read_assessment(client):
    _doctor_id, doctor_token = _seed_doctor()
    patient_token = _register_patient(client)

    with patch(
        "app.services.ai_symptom_engine.analyze",
        return_value=(_mock_ai_output(), "ok"),
    ):
        assessment = client.post(
            "/api/assessments",
            json={
                "input_mode": "text",
                "raw_text": "Fever and body pain for two days.",
            },
            headers={"Authorization": f"Bearer {patient_token}"},
        )
    assessment_id = assessment.json()["assessment_id"]

    resp = client.get(
        f"/api/assessments/{assessment_id}",
        headers={"Authorization": f"Bearer {doctor_token}"},
    )
    assert resp.status_code == 403


def test_consultation_history_for_both_roles(client):
    doctor_id, doctor_token = _seed_doctor()
    patient_token = _register_patient(client)

    with patch(
        "app.services.ai_symptom_engine.analyze",
        return_value=(_mock_ai_output(), "ok"),
    ):
        assessment = client.post(
            "/api/assessments",
            json={
                "input_mode": "text",
                "raw_text": "Fever and body pain for two days.",
                "vitals": {"temperature_f": 102.0, "heart_rate_bpm": 98},
            },
            headers={"Authorization": f"Bearer {patient_token}"},
        )
    assessment_id = assessment.json()["assessment_id"]

    consultation = client.post(
        "/api/consultations",
        json={
            "doctor_id": doctor_id,
            "channel": "chat",
            "symptom_report_id": assessment_id,
        },
        headers={"Authorization": f"Bearer {patient_token}"},
    )
    consultation_id = consultation.json()["consultation_id"]

    patient_history = client.get(
        "/api/consultations",
        headers={"Authorization": f"Bearer {patient_token}"},
    )
    assert patient_history.status_code == 200
    patient_items = patient_history.json()["consultations"]
    assert len(patient_items) == 1
    assert patient_items[0]["consultation_id"] == consultation_id
    assert patient_items[0]["role"] == "patient"
    assert patient_items[0]["peer_name"] == "Dr. Integration"
    assert patient_items[0]["risk_level"] == "MODERATE"
    assert patient_items[0]["status"] == "open"

    doctor_history = client.get(
        "/api/consultations",
        headers={"Authorization": f"Bearer {doctor_token}"},
    )
    assert doctor_history.status_code == 200
    doctor_items = doctor_history.json()["consultations"]
    assert len(doctor_items) == 1
    assert doctor_items[0]["role"] == "doctor"
    assert doctor_items[0]["peer_name"] == "Integration Patient"

    close = client.post(
        f"/api/consultations/{consultation_id}/close",
        headers={"Authorization": f"Bearer {doctor_token}"},
    )
    assert close.status_code == 200

    closed_history = client.get(
        "/api/consultations",
        headers={"Authorization": f"Bearer {patient_token}"},
    )
    assert closed_history.json()["consultations"][0]["status"] == "closed"


def test_attachment_upload_and_download(client, tmp_path, monkeypatch):
    monkeypatch.setattr(settings, "STORAGE_DIR", str(tmp_path))
    doctor_id, doctor_token = _seed_doctor()
    patient_token = _register_patient(client)

    consultation = client.post(
        "/api/consultations",
        json={"doctor_id": doctor_id, "channel": "chat"},
        headers={"Authorization": f"Bearer {patient_token}"},
    )
    consultation_id = consultation.json()["consultation_id"]

    upload = client.post(
        f"/api/consultations/{consultation_id}/attachments",
        files={"file": ("report.png", b"\x89PNG\r\n\x1a\nfake-image", "image/png")},
        headers={"Authorization": f"Bearer {patient_token}"},
    )
    assert upload.status_code == 201, upload.text
    body = upload.json()
    assert body["message_type"] == "image"
    assert body["file_name"] == "report.png"
    assert body["file_path"].startswith(f"chat_attachments/{consultation_id}/")

    stored_name = body["file_path"].split("/")[-1]
    download = client.get(
        f"/api/consultations/{consultation_id}/attachments/{stored_name}",
        headers={"Authorization": f"Bearer {doctor_token}"},
    )
    assert download.status_code == 200
    assert download.content == b"\x89PNG\r\n\x1a\nfake-image"

    # A different doctor is not a participant.
    _other_id, other_token = _seed_doctor(suffix="002")
    forbidden = client.get(
        f"/api/consultations/{consultation_id}/attachments/{stored_name}",
        headers={"Authorization": f"Bearer {other_token}"},
    )
    assert forbidden.status_code == 403

    upload_forbidden = client.post(
        f"/api/consultations/{consultation_id}/attachments",
        files={"file": ("x.png", b"x", "image/png")},
        headers={"Authorization": f"Bearer {other_token}"},
    )
    assert upload_forbidden.status_code == 403

    traversal = client.get(
        f"/api/consultations/{consultation_id}/attachments/%2e%2e%2fserver.env",
        headers={"Authorization": f"Bearer {patient_token}"},
    )
    assert traversal.status_code in (400, 404)

    close = client.post(
        f"/api/consultations/{consultation_id}/close",
        headers={"Authorization": f"Bearer {doctor_token}"},
    )
    assert close.status_code == 200
    closed_upload = client.post(
        f"/api/consultations/{consultation_id}/attachments",
        files={"file": ("x.png", b"x", "image/png")},
        headers={"Authorization": f"Bearer {patient_token}"},
    )
    assert closed_upload.status_code == 400


def test_notification_topic_is_secret_and_stable(client):
    patient_token = _register_patient(client)
    headers = {"Authorization": f"Bearer {patient_token}"}

    me = client.get("/api/auth/me", headers=headers).json()
    user_id = me["user_id"]

    first = client.get("/api/notifications/topic", headers=headers)
    second = client.get("/api/notifications/topic", headers=headers)
    assert first.status_code == 200
    topic = first.json()["topic"]
    assert topic == second.json()["topic"]
    assert topic.startswith("aarogyamp-patient-")
    assert user_id not in topic


def test_ws_rejects_untrusted_attachment_path(client):
    doctor_id, _doctor_token = _seed_doctor()
    patient_token = _register_patient(client)
    consultation = client.post(
        "/api/consultations",
        json={"doctor_id": doctor_id, "channel": "chat"},
        headers={"Authorization": f"Bearer {patient_token}"},
    )
    consultation_id = consultation.json()["consultation_id"]

    with client.websocket_connect(
        f"/ws/chat/{consultation_id}?token={patient_token}"
    ) as ws:
        ws.send_json({"type": "image", "content": "http://attacker.invalid/x.png"})
        frame = ws.receive_json()
        assert frame["error"] == "invalid_attachment_path"


def test_refresh_token_is_not_an_access_token(client):
    login = client.post(
        "/api/auth/login",
        json={"phone": "+91-9777700001", "password": "Pass@123"},
    )
    assert login.status_code in (200, 401)
    if login.status_code == 200:
        refresh = login.json()["refresh_token"]
        access = login.json()["access_token"]
    else:
        # Register first if the shared DB was reset between tests.
        patient_token = _register_patient(client)
        access = patient_token
        # Login to obtain a refresh token.
        login = client.post(
            "/api/auth/login",
            json={"phone": "+91-9777700001", "password": "Pass@123"},
        )
        refresh = login.json()["refresh_token"]

    rejected = client.get(
        "/api/auth/me",
        headers={"Authorization": f"Bearer {refresh}"},
    )
    assert rejected.status_code == 401

    refreshed = client.post(
        "/api/auth/refresh",
        json={"refresh_token": refresh},
    )
    assert refreshed.status_code == 200
    assert refreshed.json()["access_token"]
    assert client.get(
        "/api/auth/me",
        headers={"Authorization": f"Bearer {refreshed.json()['access_token']}"},
    ).status_code == 200


def test_other_patient_cannot_read_messages(client):
    doctor_id, _doctor_token = _seed_doctor()
    patient_a = _register_patient(client)
    consultation = client.post(
        "/api/consultations",
        json={"doctor_id": doctor_id, "channel": "chat"},
        headers={"Authorization": f"Bearer {patient_a}"},
    )
    consultation_id = consultation.json()["consultation_id"]

    patient_b = client.post(
        "/api/auth/register",
        json={
            "name": "Other Patient",
            "phone": "+91-9777700002",
            "password": "Pass@123",
            "role": "patient",
        },
    ).json()["access_token"]

    resp = client.get(
        f"/api/consultations/{consultation_id}/messages",
        headers={"Authorization": f"Bearer {patient_b}"},
    )
    assert resp.status_code == 403


def test_attachment_size_limit(client, tmp_path, monkeypatch):
    monkeypatch.setattr(settings, "STORAGE_DIR", str(tmp_path))
    monkeypatch.setattr(settings, "MAX_UPLOAD_MB", 0)
    doctor_id, _doctor_token = _seed_doctor()
    patient_token = _register_patient(client)
    consultation = client.post(
        "/api/consultations",
        json={"doctor_id": doctor_id, "channel": "chat"},
        headers={"Authorization": f"Bearer {patient_token}"},
    )
    consultation_id = consultation.json()["consultation_id"]

    resp = client.post(
        f"/api/consultations/{consultation_id}/attachments",
        files={"file": ("big.bin", b"x" * 1024, "application/octet-stream")},
        headers={"Authorization": f"Bearer {patient_token}"},
    )
    assert resp.status_code == 413


def test_canonical_phone_login(client):
    reg = client.post("/api/auth/register", json={"name": "Canonical", "phone": "+91-9000000099", "password": "Pass@123", "role": "patient"})
    assert reg.status_code == 201, reg.text
    login = client.post("/api/auth/login", json={"phone": "9000000099", "password": "Pass@123"})
    assert login.status_code == 200, login.text


def test_emergency_keyword_wins_over_invalid_vitals(client):
    patient_token = _register_patient(client)
    with patch("app.services.ai_symptom_engine.analyze") as mock_analyze:
        resp = client.post(
            "/api/assessments",
            json={"input_mode": "text", "raw_text": "I have severe chest pain", "vitals": {"spo2_pct": 150, "heart_rate_bpm": 0}},
            headers={"Authorization": f"Bearer {patient_token}"},
        )
        mock_analyze.assert_not_called()
    assert resp.status_code == 200, resp.text
    body = resp.json()
    assert body["is_emergency"] is True
    assert body["ai_status"] == "skipped"


def test_haversine_antipode_does_not_crash():
    from app.services.doctor_search import haversine_km
    assert haversine_km(-82, -179, 82, 1) > 19000


def test_notification_shows_sender_without_message_preview(monkeypatch):
    import asyncio
    from app.services import notifications

    sent = []

    async def fake_send(topic, title, body, priority="default", tags="hospital"):
        sent.append({"topic": topic, "title": title, "body": body})

    monkeypatch.setattr(notifications, "_send_ntfy", fake_send)

    async def run():
        await notifications.send_new_message_notification("doc-1", "Ramesh Kumar", "I have fever and chest pain")
        await notifications.send_doctor_responded_notification("pat-1", "Dr. Sharma", "Take paracetamol")
        await notifications.send_queue_notification("doc-1", "Ramesh Kumar")

    asyncio.run(run())
    assert [m["title"] for m in sent] == [
        "New message from Ramesh Kumar",
        "Dr. Sharma replied",
        "New patient in queue",
    ]
    joined = " ".join(m["body"] for m in sent)
    assert "Ramesh Kumar is waiting" in joined
    assert "fever" not in joined and "chest pain" not in joined and "paracetamol" not in joined

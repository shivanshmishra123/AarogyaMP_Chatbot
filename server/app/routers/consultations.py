"""
AarogyaMP — Consultations Router & WebSocket Chat
Person A owns this file.

Endpoints:
  POST /api/consultations
  GET  /api/consultations/{consultation_id}/messages?before=&limit=
  GET  /api/doctor/queue  (doctor role only)
  WS   /ws/chat/{consultation_id}

Milestone 2 additions:
  - Proper cursor-based pagination on GET /messages (before= is now a message ID cursor,
    not just a query hint — returns messages strictly before that ID ordered by timestamp desc
    then reversed, matching the WebSocket reconnect pattern from Reference §14)
  - send_doctor_responded_notification when doctor sends a message (patient gets push)
  - send_queue_notification when a new chat consultation is created (doctor gets push)
  - /api/consultations/{id}/close  — doctor can mark a consultation closed
  - Improved error handling in WS loop (send error frame back instead of silent drop)
"""
import asyncio
import json
import logging
import re
import time
import uuid
from collections import defaultdict, deque
from pathlib import Path
from typing import Dict, List, Literal, Optional

from fastapi import (
    APIRouter,
    Depends,
    File,
    HTTPException,
    Query,
    UploadFile,
    WebSocket,
    WebSocketDisconnect,
    status,
)
from fastapi.responses import FileResponse
from pydantic import BaseModel
from sqlalchemy.orm import Session, sessionmaker

from app.auth import get_current_user, get_user_by_token, require_doctor, require_patient, verify_token
from app.config import settings
from app.database import get_db
from app.models import AIAssessment, ChatMessage, Consultation, Doctor, Patient, SymptomReport, Vitals
from app.schemas import (
    ChatMessageListResponse,
    ChatMessageOut,
    ConsultationHistoryResponse,
    ConsultationRequest,
    ConsultationResponse,
    ConsultationSummary,
    PatientQueueItem,
    VitalsOut,
    WsIncomingMessage,
)
from app.services.notifications import (
    send_doctor_responded_notification,
    send_new_message_notification,
    send_queue_notification,
)

logger = logging.getLogger(__name__)

router = APIRouter()


# ── WebSocket Room Manager (Milestone 3 Hardened) ───────────────────────────────

class ChatConnectionManager:
    def __init__(self):
        # consultation_id -> list of active WebSockets
        self.rooms: Dict[str, List[WebSocket]] = defaultdict(list)
        self._lock = asyncio.Lock()

    async def connect(self, consultation_id: str, websocket: WebSocket):
        async with self._lock:
            if websocket not in self.rooms[consultation_id]:
                self.rooms[consultation_id].append(websocket)

    async def disconnect(self, consultation_id: str, websocket: WebSocket):
        async with self._lock:
            if consultation_id in self.rooms:
                if websocket in self.rooms[consultation_id]:
                    self.rooms[consultation_id].remove(websocket)
                if not self.rooms[consultation_id]:
                    del self.rooms[consultation_id]

    async def _safe_send(self, websocket: WebSocket, message: dict, timeout: float = 3.0) -> bool:
        """Send JSON to a websocket with timeout and error containment."""
        try:
            await asyncio.wait_for(websocket.send_json(message), timeout=timeout)
            return True
        except Exception as e:
            logger.debug(f"[WS] Send failed or timed out: {e}")
            return False

    async def broadcast(self, consultation_id: str, message: dict):
        """
        Broadcast message concurrently to all clients in the room using asyncio.gather.
        Isolated so one slow/dead client does not delay or crash others.
        """
        async with self._lock:
            connections = list(self.rooms.get(consultation_id, []))

        if not connections:
            return

        results = await asyncio.gather(
            *(self._safe_send(ws, message) for ws in connections),
            return_exceptions=True,
        )

        dead_connections = [ws for ws, success in zip(connections, results) if success is not True]
        if dead_connections:
            async with self._lock:
                for dead in dead_connections:
                    if consultation_id in self.rooms and dead in self.rooms[consultation_id]:
                        self.rooms[consultation_id].remove(dead)
                if consultation_id in self.rooms and not self.rooms[consultation_id]:
                    del self.rooms[consultation_id]

    async def close_room(self, consultation_id: str, reason: str = "consultation_closed"):
        """Notify all active connections that room is closing, then close sockets."""
        async with self._lock:
            connections = list(self.rooms.get(consultation_id, []))

        if not connections:
            return

        close_event = {
            "event": "consultation_closed",
            "consultation_id": consultation_id,
            "reason": reason,
        }
        await asyncio.gather(
            *(self._safe_send(ws, close_event, timeout=2.0) for ws in connections),
            return_exceptions=True,
        )

        for ws in connections:
            try:
                await ws.close(code=status.WS_1000_NORMAL_CLOSURE)
            except Exception:
                pass

        async with self._lock:
            self.rooms.pop(consultation_id, None)


manager = ChatConnectionManager()


def _persist_ws_message_sync(bind, consultation_id: str, role: str, user_id: str, message_type: str, content: str) -> dict:
    """Persist one WS message in a short session (run via asyncio.to_thread)."""
    Session = sessionmaker(bind=bind, autoflush=False)
    with Session() as msg_db:
        live = msg_db.query(Consultation).filter(Consultation.id == consultation_id).first()
        if live is None or live.status != "open" or (user_id != live.patient_id and user_id != live.doctor_id):
            raise PermissionError("consultation no longer writable")
        if role == "doctor":
            live_doctor = msg_db.query(Doctor).filter(Doctor.id == user_id).first()
            if live_doctor is None or live_doctor.verification_status != "verified":
                raise PermissionError("doctor no longer verified")
        chat_msg = ChatMessage(
            consultation_id=consultation_id,
            sender_role=role,
            message_type=message_type,
            text=content if message_type == "text" else None,
            file_path=content if message_type in ["voice", "image", "document"] else None,
        )
        msg_db.add(chat_msg)
        msg_db.commit()
        msg_db.refresh(chat_msg)
        return {
            "id": chat_msg.id,
            "consultation_id": consultation_id,
            "sender_role": role,
            "message_type": message_type,
            "text": chat_msg.text,
            "file_path": chat_msg.file_path,
            "timestamp": chat_msg.timestamp.isoformat(),
        }


_ws_user_sockets: Dict[str, int] = {}
_ws_user_buckets: Dict[str, object] = {}
_ws_state_lock = asyncio.Lock()


async def _acquire_ws_user(user_id: str) -> bool:
    async with _ws_state_lock:
        count = _ws_user_sockets.get(user_id, 0)
        if count >= 3:
            return False
        _ws_user_sockets[user_id] = count + 1
        return True


async def _release_ws_user(user_id: str) -> None:
    async with _ws_state_lock:
        count = _ws_user_sockets.get(user_id, 0) - 1
        if count <= 0:
            _ws_user_sockets.pop(user_id, None)
        else:
            _ws_user_sockets[user_id] = count


def _ensure_verified_if_doctor(current_user: dict) -> None:
    """Unverified/rejected doctors must not read or write consultation data."""
    if current_user.get("role") != "doctor":
        return
    user = current_user.get("user")
    if getattr(user, "verification_status", None) != "verified":
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Doctor account is pending verification",
        )


# ── Response extras (not in schemas.py to keep that file frozen) ──────────────

class CloseConsultationResponse(BaseModel):
    consultation_id: str
    status: str


class AttachmentUploadResponse(BaseModel):
    file_path: str
    file_name: str
    message_type: Literal["voice", "image", "document"]
    content_type: Optional[str] = None
    size_bytes: int


# ── REST Endpoints ─────────────────────────────────────────────────────────────

@router.post("/consultations", response_model=ConsultationResponse, status_code=status.HTTP_201_CREATED)
async def create_consultation(
    req: ConsultationRequest,
    current_user: dict = Depends(require_patient),
    db: Session = Depends(get_db),
):
    """
    Start a call/email/chat consultation from a doctor profile.
    Requires an authenticated patient.
    For 'chat' channel, sends a push notification to the doctor.
    """
    # Verify doctor exists and is verified
    doctor = db.query(Doctor).filter(Doctor.id == req.doctor_id).first()
    if not doctor:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail="Doctor not found",
        )
    if doctor.verification_status != "verified":
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Cannot start a consultation with an unverified doctor",
        )

    # Optional: verify symptom report belongs to this patient
    if req.symptom_report_id:
        symptom_report = db.query(SymptomReport).filter(
            SymptomReport.id == req.symptom_report_id,
            SymptomReport.patient_id == current_user["user_id"],
        ).first()
        if not symptom_report:
            raise HTTPException(
                status_code=status.HTTP_404_NOT_FOUND,
                detail="Symptom report not found or does not belong to this patient",
            )

    new_consultation = Consultation(
        patient_id=current_user["user_id"],
        doctor_id=req.doctor_id,
        symptom_report_id=req.symptom_report_id,
        channel=req.channel,
        status="open",
    )
    db.add(new_consultation)
    db.commit()
    db.refresh(new_consultation)

    # Notify the doctor that a new patient is in their queue (chat channel)
    if req.channel == "chat":
        patient = db.query(Patient).filter(Patient.id == current_user["user_id"]).first()
        patient_name = patient.name if patient else "A patient"
        asyncio.create_task(send_queue_notification(doctor_id=req.doctor_id, patient_name=patient_name))

    return ConsultationResponse(consultation_id=new_consultation.id)


@router.get("/consultations", response_model=ConsultationHistoryResponse)
def list_consultations(
    limit: int = Query(100, ge=1, le=500),
    current_user: dict = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """
    Consultation history for the authenticated user.

    Patients see their consultations with doctors; doctors see their
    consultations with patients. Both open and closed consultations are
    returned, newest first. This is the server-side source of truth used by the
    history screen instead of device-local cache.
    """
    user_id = current_user["user_id"]
    role = current_user.get("role")
    _ensure_verified_if_doctor(current_user)

    if role == "patient":
        consultations = (
            db.query(Consultation)
            .filter(Consultation.patient_id == user_id)
            .order_by(Consultation.started_at.desc())
            .limit(limit)
            .all()
        )
    elif role == "doctor":
        consultations = (
            db.query(Consultation)
            .filter(Consultation.doctor_id == user_id)
            .order_by(Consultation.started_at.desc())
            .limit(limit)
            .all()
        )
    else:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Unknown role",
        )

    summaries: List[ConsultationSummary] = []
    for consult in consultations:
        peer_name = "Unknown"
        peer_specialty = None
        peer_id = None
        peer_verified = False

        if role == "patient":
            doctor = db.query(Doctor).filter(Doctor.id == consult.doctor_id).first()
            if doctor:
                peer_id = doctor.id
                peer_name = doctor.name
                peer_specialty = doctor.specialty
                peer_verified = doctor.verification_status == "verified"
        else:
            patient = db.query(Patient).filter(Patient.id == consult.patient_id).first()
            if patient:
                peer_id = patient.id
                peer_name = patient.name

        risk_level = None
        if consult.symptom_report_id:
            assessment = (
                db.query(AIAssessment)
                .filter(AIAssessment.symptom_report_id == consult.symptom_report_id)
                .order_by(AIAssessment.created_at.desc())
                .first()
            )
            if assessment:
                risk_level = assessment.risk_level

        summaries.append(
            ConsultationSummary(
                consultation_id=consult.id,
                role=role,
                peer_id=peer_id,
                peer_name=peer_name,
                peer_specialty=peer_specialty,
                peer_verified=peer_verified,
                channel=consult.channel,
                status=consult.status,
                started_at=consult.started_at,
                ended_at=consult.ended_at,
                symptom_report_id=consult.symptom_report_id,
                risk_level=risk_level,
            )
        )

    return ConsultationHistoryResponse(consultations=summaries)


# ── Attachments (chat images / audio / documents) ─────────────────────────────

def _attachment_dir(consultation_id: str, create: bool = True) -> Path:
    directory = Path(settings.STORAGE_DIR) / "chat_attachments" / consultation_id
    if create:
        directory.mkdir(parents=True, exist_ok=True)
    return directory


def _assert_participant(consultation: Consultation, user_id: str) -> None:
    if user_id != consultation.patient_id and user_id != consultation.doctor_id:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Access denied to this consultation",
        )


def _attachment_type(content_type: str, filename: str) -> str:
    ctype = (content_type or "").lower()
    suffix = Path(filename).suffix.lower()
    if ctype.startswith("image/") or suffix in {".png", ".jpg", ".jpeg", ".webp", ".gif"}:
        return "image"
    if ctype.startswith("audio/") or suffix in {".m4a", ".aac", ".mp3", ".wav", ".ogg", ".opus"}:
        return "voice"
    return "document"


@router.post(
    "/consultations/{consultation_id}/attachments",
    response_model=AttachmentUploadResponse,
    status_code=status.HTTP_201_CREATED,
)
async def upload_attachment(
    consultation_id: str,
    file: UploadFile = File(...),
    current_user: dict = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """
    Upload a chat attachment (image, voice note, or document).

    The file is stored under STORAGE_DIR/chat_attachments/<consultation_id>/.
    The client then sends a WebSocket message whose `content` is the returned
    `file_path`, and the server persists it as a ChatMessage.
    """
    consultation = db.query(Consultation).filter(Consultation.id == consultation_id).first()
    if not consultation:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Consultation not found")
    _ensure_verified_if_doctor(current_user)
    _assert_participant(consultation, current_user["user_id"])
    if consultation.status == "closed":
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail="Consultation is closed")

    max_bytes = settings.MAX_UPLOAD_MB * 1024 * 1024
    declared_size = getattr(file, "size", None)
    if declared_size is not None and declared_size > max_bytes:
        raise HTTPException(
            status_code=status.HTTP_413_REQUEST_ENTITY_TOO_LARGE,
            detail=f"Attachment exceeds the {settings.MAX_UPLOAD_MB} MB limit",
        )

    original_name = Path(file.filename or "attachment").name
    suffix = Path(original_name).suffix.lower()
    allowed_suffixes = {".png", ".jpg", ".jpeg", ".webp", ".gif", ".m4a", ".aac", ".mp3", ".wav", ".ogg", ".opus", ".pdf", ".txt", ".doc", ".docx", ".xls", ".xlsx", ".ppt", ".pptx", ".zip", ".csv", ".rtf", ".odt", ".ods", ".odp"}
    if suffix not in allowed_suffixes:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail="Unsupported file type")

    directory = _attachment_dir(consultation_id)
    existing = [path for path in directory.iterdir() if path.is_file()]
    existing_bytes = sum(path.stat().st_size for path in existing)
    if len(existing) >= 200 or existing_bytes + (declared_size or 0) > 500 * 1024 * 1024:
        raise HTTPException(status_code=status.HTTP_413_REQUEST_ENTITY_TOO_LARGE, detail="Consultation attachment storage limit reached")

    safe_stem = re.sub(r"[^A-Za-z0-9._-]+", "_", Path(original_name).stem).strip("._") or "attachment"
    stored_name = f"{uuid.uuid4().hex}_{safe_stem}{suffix}"
    destination = directory / stored_name
    temp_path = directory / f".uploading-{uuid.uuid4().hex}"
    total = 0
    try:
        with temp_path.open("wb") as handle:
            while True:
                chunk = await file.read(1024 * 1024)
                if not chunk:
                    break
                total += len(chunk)
                if total > max_bytes:
                    raise HTTPException(status_code=status.HTTP_413_REQUEST_ENTITY_TOO_LARGE, detail=f"Attachment exceeds the {settings.MAX_UPLOAD_MB} MB limit")
                handle.write(chunk)
        if total == 0:
            raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail="Empty file")
        # Lightweight signature checks for high-risk image/pdf spoofing.
        header = temp_path.read_bytes()[:16]
        if suffix == ".png" and not header.startswith(bytes([137]) + b"PNG"):
            raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail="File content does not match its extension")
        if suffix in {".jpg", ".jpeg"} and not header.startswith(bytes([255, 216, 255])):
            raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail="File content does not match its extension")
        if suffix == ".gif" and not (header.startswith(b"GIF87a") or header.startswith(b"GIF89a")):
            raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail="File content does not match its extension")
        if suffix == ".pdf" and not header.startswith(b"%PDF"):
            raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail="File content does not match its extension")
        temp_path.replace(destination)
    except BaseException:
        try:
            temp_path.unlink(missing_ok=True)
        except OSError:
            pass
        raise
    relative_path = f"chat_attachments/{consultation_id}/{stored_name}"
    return AttachmentUploadResponse(
        file_path=relative_path,
        file_name=original_name,
        message_type=_attachment_type("", original_name),
        content_type=file.content_type,
        size_bytes=total,
    )


@router.get("/consultations/{consultation_id}/attachments/{file_name}")
async def download_attachment(
    consultation_id: str,
    file_name: str,
    current_user: dict = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """Download an attachment; only consultation participants may read it."""
    consultation = db.query(Consultation).filter(Consultation.id == consultation_id).first()
    if not consultation:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Consultation not found")
    _ensure_verified_if_doctor(current_user)
    _assert_participant(consultation, current_user["user_id"])

    # Reject path traversal and anything that is not a plain stored filename.
    if Path(file_name).name != file_name:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail="Invalid file name")

    directory = _attachment_dir(consultation_id, create=False).resolve()
    path = (directory / file_name).resolve()
    if directory not in path.parents or not path.is_file():
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Attachment not found")

    return FileResponse(
        path,
        media_type="application/octet-stream",
        filename=file_name,
    )


@router.get("/consultations/{consultation_id}/messages", response_model=ChatMessageListResponse)
def get_messages(
    consultation_id: str,
    before: Optional[str] = Query(
        None,
        description=(
            "Cursor for pagination. Pass the ID of the oldest message you already have "
            "to fetch messages before it (for infinite scroll / reconnect re-sync). "
            "Omit to get the most recent `limit` messages."
        ),
    ),
    limit: int = Query(50, ge=1, le=100),
    since: Optional[str] = Query(None, description="ISO timestamp; return messages strictly after it (reconnect catch-up)"),
    current_user: dict = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """
    Cursor-based paginated chat history for a consultation thread.

    Pagination pattern (per Reference §14 WebSocket reconnect):
      1. On reconnect, call GET /messages without `before` → get latest N messages.
      2. To load older history, call GET /messages?before=<oldest_message_id_you_have>.
         Returns up to `limit` messages strictly older than that message, chronologically.

    Only the participating patient or doctor may access this endpoint.
    """
    _ensure_verified_if_doctor(current_user)
    consultation = db.query(Consultation).filter(Consultation.id == consultation_id).first()
    if not consultation:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Consultation not found")

    user_id = current_user["user_id"]
    if user_id != consultation.patient_id and user_id != consultation.doctor_id:
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail="Access denied to this consultation")

    query = db.query(ChatMessage).filter(ChatMessage.consultation_id == consultation_id)

    if since:
        from datetime import datetime, timezone
        try:
            since_dt = datetime.fromisoformat(since.replace("Z", "+00:00"))
        except ValueError:
            raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail="Invalid since timestamp")
        if since_dt.tzinfo is not None:
            since_dt = since_dt.astimezone(timezone.utc).replace(tzinfo=None)
        query = query.filter(ChatMessage.timestamp > since_dt)
        messages = query.order_by(ChatMessage.timestamp.asc()).limit(limit).all()
        return ChatMessageListResponse(messages=[ChatMessageOut(id=m.id, consultation_id=m.consultation_id, sender_role=m.sender_role, message_type=m.message_type, text=m.text, file_path=m.file_path, timestamp=m.timestamp) for m in messages])

    if before:
        # Cursor-based: find the reference message's timestamp, then return messages before it
        ref_msg = (
            db.query(ChatMessage)
            .filter(
                ChatMessage.id == before,
                ChatMessage.consultation_id == consultation_id,
            )
            .first()
        )
        if not ref_msg:
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail=f"Cursor message ID '{before}' not found",
            )
        # Fetch messages strictly before the cursor message (by timestamp)
        query = query.filter(ChatMessage.timestamp < ref_msg.timestamp)
        # Order descending to get the most recent ones before the cursor, then reverse
        messages = query.order_by(ChatMessage.timestamp.desc()).limit(limit).all()
        messages = list(reversed(messages))
    else:
        # No cursor: return the most recent `limit` messages in chronological order
        all_msgs = query.order_by(ChatMessage.timestamp.desc()).limit(limit).all()
        messages = list(reversed(all_msgs))

    messages_out = [
        ChatMessageOut(
            id=m.id,
            consultation_id=m.consultation_id,
            sender_role=m.sender_role,
            message_type=m.message_type,
            text=m.text,
            file_path=m.file_path,
            timestamp=m.timestamp,
        )
        for m in messages
    ]
    return ChatMessageListResponse(messages=messages_out)


@router.get("/doctor/queue", response_model=List[PatientQueueItem])
def get_doctor_queue(
    current_user: dict = Depends(require_doctor),
    db: Session = Depends(get_db),
):
    """
    Doctor's incoming patients queue.
    Returns open consultations with patient name, symptom summary, and AI risk level.
    """
    doctor_id = current_user["user_id"]
    consultations = (
        db.query(Consultation)
        .filter(Consultation.doctor_id == doctor_id, Consultation.status == "open")
        .order_by(Consultation.started_at.desc())
        .all()
    )

    queue_items: List[PatientQueueItem] = []

    for consult in consultations:
        patient = db.query(Patient).filter(Patient.id == consult.patient_id).first()
        patient_name = patient.name if patient else "Unknown Patient"

        symptom_summary = "General consultation"
        risk_level = None
        is_emergency = False
        assessment_id = None
        possible_conditions = None
        recommended_specialty = None
        recommendation_text = None
        ai_status = None

        if consult.symptom_report_id:
            sreport = db.query(SymptomReport).filter(SymptomReport.id == consult.symptom_report_id).first()
            if sreport:
                symptom_summary = sreport.raw_text[:100] + ("..." if len(sreport.raw_text) > 100 else "")

                assessment = (
                    db.query(AIAssessment)
                    .filter(AIAssessment.symptom_report_id == sreport.id)
                    .order_by(AIAssessment.created_at.desc())
                    .first()
                )
                if assessment:
                    risk_level = assessment.risk_level
                    is_emergency = assessment.is_emergency
                    assessment_id = assessment.id
                    ai_status = assessment.ai_status
                    recommended_specialty = assessment.recommended_specialty
                    recommendation_text = assessment.recommendation_text
                    if assessment.possible_conditions:
                        try:
                            possible_conditions = json.loads(assessment.possible_conditions)
                        except (TypeError, ValueError):
                            logger.warning(
                                "Could not parse possible_conditions for assessment %s",
                                assessment.id,
                            )

        # Fetch most recent vitals for this symptom report (if any)
        vitals_out: Optional[VitalsOut] = None
        if consult.symptom_report_id:
            vitals_row = (
                db.query(Vitals)
                .filter(Vitals.symptom_report_id == consult.symptom_report_id)
                .order_by(Vitals.timestamp.desc())
                .first()
            )
            if vitals_row:
                vitals_out = VitalsOut(
                    temperature_f=vitals_row.temperature_f,
                    heart_rate_bpm=vitals_row.heart_rate_bpm,
                    systolic_bp=vitals_row.systolic_bp,
                    diastolic_bp=vitals_row.diastolic_bp,
                    spo2_pct=vitals_row.spo2_pct,
                )

        queue_items.append(
            PatientQueueItem(
                consultation_id=consult.id,
                patient_name=patient_name,
                symptom_summary=symptom_summary,
                risk_level=risk_level,
                is_emergency=is_emergency,
                started_at=consult.started_at,
                vitals=vitals_out,
                assessment_id=assessment_id,
                symptom_report_id=consult.symptom_report_id,
                possible_conditions=possible_conditions,
                recommended_specialty=recommended_specialty,
                recommendation_text=recommendation_text,
                ai_status=ai_status,
            )
        )

    return queue_items


@router.post(
    "/consultations/{consultation_id}/close",
    response_model=CloseConsultationResponse,
)
async def close_consultation(
    consultation_id: str,
    current_user: dict = Depends(require_doctor),
    db: Session = Depends(get_db),
):
    """
    Doctor marks a consultation as closed (resolved).
    Closed consultations move to the history view for both roles.
    Only the attending doctor can close a consultation.
    """
    consultation = db.query(Consultation).filter(Consultation.id == consultation_id).first()
    if not consultation:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Consultation not found")

    if consultation.doctor_id != current_user["user_id"]:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Only the attending doctor can close this consultation",
        )

    if consultation.status == "closed":
        return CloseConsultationResponse(consultation_id=consultation_id, status="closed")

    from datetime import datetime
    consultation.status = "closed"
    consultation.ended_at = datetime.utcnow()
    db.commit()
    db.refresh(consultation)
    logger.info(f"[Consultation] {consultation_id} closed by doctor {current_user['user_id']}")

    # Milestone 3: Notify active room participants and cleanly close connections
    await manager.close_room(consultation_id, reason="doctor_closed")

    return CloseConsultationResponse(consultation_id=consultation_id, status="closed")


# ── WebSocket Chat ─────────────────────────────────────────────────────────────

ws_router = APIRouter()


@ws_router.websocket("/ws/chat/{consultation_id}")
async def websocket_chat(websocket: WebSocket, consultation_id: str, db: Session = Depends(get_db)):
    """
    Bidirectional WebSocket chat endpoint.

    Client sends:
      { "type": "text"|"voice"|"image"|"document", "content": "..." }

    Auth: token in query string (?token=...) or an initial JSON auth frame.
    The DB session is opened only around short operations — never held for the
    lifetime of the socket (a long-lived session pins a pool connection).
    """
    await websocket.accept()
    token = websocket.query_params.get("token")
    ws_user_registered = False
    ws_user_id_for_cleanup = None

    try:
        if not token:
            try:
                first_msg = await asyncio.wait_for(websocket.receive_text(), timeout=5.0)
            except TimeoutError:
                await websocket.close(code=status.WS_1008_POLICY_VIOLATION)
                return
            try:
                data = json.loads(first_msg)
                token = data.get("token")
            except Exception:
                await websocket.close(code=status.WS_1008_POLICY_VIOLATION)
                return

        # Short-lived session for auth + participant lookup.
        try:
            try:
                user_info = get_user_by_token(token, db)
            except Exception as e:
                logger.warning(f"WebSocket auth failed: {e}")
                await websocket.close(code=status.WS_1008_POLICY_VIOLATION)
                return

            consultation = (
                db.query(Consultation)
                .filter(Consultation.id == consultation_id)
                .first()
            )
            if not consultation:
                await websocket.send_json({"error": "consultation_not_found"})
                await websocket.close(code=status.WS_1008_POLICY_VIOLATION)
                return

            user_id = user_info["user_id"]
            role = user_info["role"]
            if (
                role == "doctor"
                and getattr(user_info.get("user"), "verification_status", None)
                != "verified"
            ):
                await websocket.send_json({"error": "doctor_pending_verification"})
                await websocket.close(code=status.WS_1008_POLICY_VIOLATION)
                return
            if user_id != consultation.patient_id and user_id != consultation.doctor_id:
                await websocket.send_json({"error": "access_denied"})
                await websocket.close(code=status.WS_1008_POLICY_VIOLATION)
                return
            if consultation.status == "closed":
                await websocket.send_json({"error": "consultation_closed"})
                await websocket.close(code=status.WS_1008_POLICY_VIOLATION)
                return

            patient_id = consultation.patient_id
            doctor_id = consultation.doctor_id
            patient = db.query(Patient).filter(Patient.id == patient_id).first()
            doctor = db.query(Doctor).filter(Doctor.id == doctor_id).first()
            patient_name = patient.name if patient else "Patient"
            doctor_name = doctor.name if doctor else "Doctor"
            ws_user_id_for_cleanup = user_id
            bind = db.get_bind()
        finally:
            db.close()

        MessageSession = sessionmaker(bind=bind, autoflush=False)

        if not await _acquire_ws_user(user_id):
            await websocket.send_json({"error": "too_many_connections"})
            await websocket.close(code=status.WS_1008_POLICY_VIOLATION)
            return
        ws_user_registered = True
        await manager.connect(consultation_id, websocket)
        logger.info(f"[WS] {role} {user_id} connected to consultation {consultation_id}")

        bucket_key = f"{consultation_id}:{user_id}"
        recent_messages = _ws_user_buckets.setdefault(bucket_key, deque())
        while True:
            raw_text = await websocket.receive_text()
            if len(raw_text) > 16_384:
                await websocket.send_json({"error": "frame_too_large"})
                continue

            now = time.monotonic()
            while recent_messages and now - recent_messages[0] > 10:
                recent_messages.popleft()
            if len(recent_messages) >= 10:
                await websocket.send_json({"error": "rate_limited"})
                continue
            recent_messages.append(now)

            try:
                payload = json.loads(raw_text)
                msg_in = WsIncomingMessage(**payload)
            except Exception as parse_err:
                logger.warning(f"Invalid message format received: {parse_err}")
                await websocket.send_json({"error": "invalid_message_format"})
                continue

            if msg_in.type == "text" and len(msg_in.content) > 4000:
                await websocket.send_json({"error": "message_too_long"})
                continue
            if msg_in.type != "text" and len(msg_in.content) > 1024:
                await websocket.send_json({"error": "invalid_attachment_path"})
                continue

            # Attachment messages must reference a file uploaded for THIS
            # consultation. Never trust a client-supplied URL/absolute path.
            if msg_in.type != "text":
                expected_prefix = f"chat_attachments/{consultation_id}/"
                if not msg_in.content.startswith(expected_prefix):
                    await websocket.send_json({"error": "invalid_attachment_path"})
                    continue
                stored = Path(settings.STORAGE_DIR) / msg_in.content
                try:
                    resolved = stored.resolve()
                    resolved.relative_to(
                        (
                            Path(settings.STORAGE_DIR)
                            / "chat_attachments"
                            / consultation_id
                        ).resolve()
                    )
                except (ValueError, OSError):
                    await websocket.send_json({"error": "invalid_attachment_path"})
                    continue
                if not resolved.is_file():
                    await websocket.send_json({"error": "attachment_not_found"})
                    continue

            # Re-check token expiry and consultation/doctor state per message.
            try:
                verify_token(token)
            except Exception:
                await websocket.send_json({"error": "session_expired"})
                await websocket.close(code=status.WS_1008_POLICY_VIOLATION)
                return
            # Persist in a threadpool so sync SQLAlchemy does not block the loop.
            try:
                broadcast_payload = await asyncio.to_thread(
                    _persist_ws_message_sync, bind, consultation_id, role, user_id, msg_in.type, msg_in.content
                )
            except PermissionError:
                await websocket.send_json({"error": "consultation_closed"})
                await websocket.close(code=status.WS_1008_POLICY_VIOLATION)
                return
            except Exception:
                logger.exception("Could not persist chat message")
                await websocket.send_json({"error": "message_not_saved"})
                continue

            await manager.broadcast(consultation_id, broadcast_payload)

            preview = (
                msg_in.content[:80]
                if msg_in.type == "text"
                else f"[{msg_in.type} message]"
            )
            if role == "patient":
                asyncio.create_task(send_new_message_notification(doctor_id=doctor_id, patient_name="", preview=""))
            elif role == "doctor":
                asyncio.create_task(send_doctor_responded_notification(patient_id=patient_id, doctor_name="", preview=""))

    except WebSocketDisconnect:
        await manager.disconnect(consultation_id, websocket)
        logger.info(f"[WS] Client disconnected from {consultation_id}")
    except Exception as e:
        logger.error(f"WebSocket error in {consultation_id}: {type(e).__name__}")
        await manager.disconnect(consultation_id, websocket)
    finally:
        if ws_user_registered and ws_user_id_for_cleanup:
            await _release_ws_user(ws_user_id_for_cleanup)

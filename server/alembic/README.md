# Alembic migrations

**Status: not scaffolded yet.** There is no `alembic.ini`, `env.py`, or
`versions/` in this directory. The API currently creates tables from
`app/models.py` via `init_db()` at startup.

This is acceptable for the pilot but is a deployment gap: `create_all` never
alters existing tables. Before beta:

1. `alembic init alembic`
2. Point `env.py` at `settings.DATABASE_URL` and `Base.metadata`
3. `alembic revision --autogenerate -m "initial"`
4. Add a unique index on `doctors.phone` and lookup indexes on
   `chat_messages.consultation_id`, `consultations.patient_id`,
   `consultations.doctor_id`
5. Run `alembic upgrade head` before uvicorn, and remove `init_db()` from the
   app lifespan.

Do not run `alembic upgrade head` today — it will fail with "No 'script_location'
key". Reference §2 has been updated to reflect the current behavior.

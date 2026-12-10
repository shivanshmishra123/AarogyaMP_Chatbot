"""
AarogyaMP — pytest bootstrap.

Force every test run onto a throwaway SQLite database BEFORE app modules are
imported. Several suites call `Base.metadata.drop_all()`; if `DATABASE_URL`
comes from a Docker `.env` pointing at the real Postgres, the documented
`docker compose exec api pytest` command would wipe the live database.
"""
import os
import tempfile
from pathlib import Path

_db_path = Path(tempfile.mkdtemp(prefix="aarogya_pytest_")) / "suite.db"
os.environ["DATABASE_URL"] = f"sqlite:///{_db_path}"

# Keep deterministic secrets for tests even if the developer's .env has
# placeholders; ENVIRONMENT=test bypasses the production secret validator.
os.environ["ENVIRONMENT"] = "test"
os.environ.setdefault("JWT_SECRET", "test_jwt_secret_that_is_long_enough_1234567890")
os.environ.setdefault("ADMIN_OPS_TOKEN", "test_admin_ops_token_long_enough_1234567890")


def pytest_sessionfinish(session, exitstatus):
    try:
        _db_path.unlink(missing_ok=True)
    except OSError:
        pass

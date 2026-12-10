"""
AarogyaMP — Configuration (pydantic-settings)
Person A owns this file.
"""
import logging
from pathlib import Path

from pydantic import model_validator
from pydantic_settings import BaseSettings

_ENV_PATH = Path(__file__).resolve().parent.parent / ".env"
logger = logging.getLogger(__name__)

_PLACEHOLDER_SECRETS = {
    "",
    "changeme",
    "CHANGE_ME_BEFORE_PRODUCTION",
    "change-me",
    "secret",
}


class Settings(BaseSettings):
    # Server
    PORT: int = 8000
    ENVIRONMENT: str = "development"  # development | test | staging | production
    CORS_ORIGINS: str = "*"

    # Database
    DATABASE_URL: str = "postgresql+psycopg://aarogya:aarogya@localhost:5432/aarogyamp"

    # JWT
    JWT_SECRET: str = ""
    JWT_ACCESS_EXPIRE_MINUTES: int = 30
    JWT_REFRESH_EXPIRE_DAYS: int = 14

    # Storage
    STORAGE_DIR: str = "./storage"
    MAX_UPLOAD_MB: int = 25

    # LLM — defaults to a laptop-friendly local Ollama model. Docker Compose
    # overrides LLM_BASE_URL to the `ollama` service; a native backend uses
    # localhost. LLM_MODEL falls back to OLLAMA_MODEL when not set explicitly.
    OLLAMA_MODEL: str = "llama3.2:3b"
    LLM_BASE_URL: str = "http://localhost:11434/v1"
    LLM_API_KEY: str = "ollama"        # Ollama ignores this; Groq requires a real key
    LLM_MODEL: str = ""
    LLM_TIMEOUT_SECONDS: int = 75      # Keep below the Flutter Dio receive timeout (90s)
    LLM_MAX_TOKENS: int = 800          # Lower (e.g. 400) for faster, shorter answers

    # STT
    STT_PROVIDER: str = "device"  # device | whisper_api | local_whisper
    STT_API_KEY: str = ""

    # Push — ntfy (self-hosted) + legacy FCM
    NTFY_BASE_URL: str = "http://localhost:8080"
    # Dedicated HMAC key for ntfy topic derivation; falls back to JWT_SECRET in dev.
    NOTIFY_HMAC_KEY: str = ""
    FCM_SERVER_KEY: str = ""

    # Ops
    ADMIN_OPS_TOKEN: str = ""

    class Config:
        env_file = _ENV_PATH
        env_file_encoding = "utf-8"
        extra = "ignore"

    @model_validator(mode="after")
    def validate_secrets(self):
        """
        Refuse placeholder credentials outside development/test. A known
        JWT_SECRET lets anyone forge tokens; a known admin token lets anyone
        self-verify a doctor account.
        """
        if not self.LLM_MODEL:
            self.LLM_MODEL = self.OLLAMA_MODEL
        env = (self.ENVIRONMENT or "development").lower()
        if env == "test":
            return self
        if env == "development":
            if self.JWT_SECRET in _PLACEHOLDER_SECRETS or len(self.JWT_SECRET) < 32:
                logger.warning("JWT_SECRET is missing/placeholder/short. Safe only for local development; set a 32+ character secret and ENVIRONMENT=production for deployment.")
            if self.ADMIN_OPS_TOKEN in _PLACEHOLDER_SECRETS or len(self.ADMIN_OPS_TOKEN) < 32:
                logger.warning("ADMIN_OPS_TOKEN is missing/placeholder/short. Safe only for local development.")
            return self

        problems = []
        if self.JWT_SECRET in _PLACEHOLDER_SECRETS or len(self.JWT_SECRET) < 32:
            problems.append("JWT_SECRET must be a non-placeholder value of at least 32 characters")
        if self.ADMIN_OPS_TOKEN in _PLACEHOLDER_SECRETS or len(self.ADMIN_OPS_TOKEN) < 32:
            problems.append("ADMIN_OPS_TOKEN must be a non-placeholder value of at least 32 characters")
        if self.JWT_SECRET == self.ADMIN_OPS_TOKEN:
            problems.append("JWT_SECRET and ADMIN_OPS_TOKEN must differ")
        if self.NOTIFY_HMAC_KEY and len(self.NOTIFY_HMAC_KEY) < 32:
            problems.append("NOTIFY_HMAC_KEY must be at least 32 characters when set")
        if self.CORS_ORIGINS.strip() == "*":
            problems.append("CORS_ORIGINS must not be '*' outside development/test")
        if problems:
            raise ValueError("; ".join(problems))
        return self


settings = Settings()

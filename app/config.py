from pydantic_settings import BaseSettings

class Settings(BaseSettings):
    APP_NAME: str = "Production Task API"
    DATABASE_URL: str
    API_KEY: str

    class Config:
        env_file = ".env"

settings = Settings()

import socket
from contextlib import asynccontextmanager
from fastapi import FastAPI, Request
from fastapi.middleware.cors import CORSMiddleware
from fastapi.staticfiles import StaticFiles
from fastapi.responses import FileResponse
from app.database import engine, Base
from app.routers import tasks
from app.config import settings
from prometheus_fastapi_instrumentator import Instrumentator

@asynccontextmanager
async def lifespan(app: FastAPI):
    async with engine.begin() as conn:
        await conn.run_sync(Base.metadata.create_all)
    yield

app = FastAPI(title=settings.APP_NAME, lifespan=lifespan)
Instrumentator().instrument(app).expose(app, endpoint="/metrics", include_in_schema=False)

app.add_middleware(
    CORSMiddleware,
    allow_origins=["*"],
    allow_credentials=True,
    allow_methods=["*"],
    allow_headers=["*"],
    expose_headers=["X-Served-By-Container"],
)

@app.middleware("http")
async def add_container_id_header(request: Request, call_next):
    response = await call_next(request)
    response.headers["X-Served-By-Container"] = socket.gethostname()
    return response

@app.get("/health")
async def health():
    return {"status": "ok", "container": socket.gethostname()}

app.include_router(tasks.router, prefix="/api/v1")

# Mounts frontend/ folder at /static so HTML can load styles.css and app.js
app.mount("/static", StaticFiles(directory="frontend"), name="static")

@app.get("/")
async def serve_ui():
    return FileResponse("frontend/index.html")

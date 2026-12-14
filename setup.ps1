New-Item -ItemType Directory -Path app -Force | Out-Null

@'
fastapi
uvicorn[standard]
sqlalchemy
pyjwt
bcrypt
'@ | Set-Content requirements.txt -Encoding ascii

@'
venv/
.venv/
__pycache__/
*.db
.env
'@ | Set-Content .gitignore -Encoding ascii

New-Item app\__init__.py -ItemType File -Force | Out-Null

@'
from sqlalchemy import create_engine
from sqlalchemy.orm import sessionmaker, DeclarativeBase

engine = create_engine("sqlite:///./sikl.db", connect_args={"check_same_thread": False})
SessionLocal = sessionmaker(bind=engine, autoflush=False)


class Base(DeclarativeBase):
    pass


def get_db():
    db = SessionLocal()
    try:
        yield db
    finally:
        db.close()
'@ | Set-Content app\database.py -Encoding ascii

@'
from datetime import date
from sqlalchemy import String, ForeignKey, Date
from sqlalchemy.orm import Mapped, mapped_column
from .database import Base


class User(Base):
    __tablename__ = "users"
    id: Mapped[int] = mapped_column(primary_key=True)
    email: Mapped[str] = mapped_column(String(255), unique=True, index=True)
    password_hash: Mapped[str] = mapped_column(String(255))


class Cycle(Base):
    __tablename__ = "cycles"
    id: Mapped[int] = mapped_column(primary_key=True)
    user_id: Mapped[int] = mapped_column(ForeignKey("users.id"), index=True)
    start_date: Mapped[date] = mapped_column(Date)
    cycle_length: Mapped[int]
    period_length: Mapped[int]
'@ | Set-Content app\models.py -Encoding ascii

@'
import os
import datetime as dt
import bcrypt
import jwt
from fastapi import Depends, HTTPException
from fastapi.security import HTTPBearer, HTTPAuthorizationCredentials
from sqlalchemy.orm import Session
from .database import get_db
from .models import User

SECRET = os.getenv("SIKL_SECRET", "dev-secret-change-me")
bearer = HTTPBearer()


def hash_password(p: str) -> str:
    return bcrypt.hashpw(p.encode(), bcrypt.gensalt()).decode()


def verify_password(p: str, h: str) -> bool:
    return bcrypt.checkpw(p.encode(), h.encode())


def make_token(user_id: int) -> str:
    exp = dt.datetime.now(dt.timezone.utc) + dt.timedelta(days=30)
    return jwt.encode({"sub": str(user_id), "exp": exp}, SECRET, algorithm="HS256")


def current_user(
    cred: HTTPAuthorizationCredentials = Depends(bearer),
    db: Session = Depends(get_db),
) -> User:
    try:
        uid = int(jwt.decode(cred.credentials, SECRET, algorithms=["HS256"])["sub"])
    except Exception:
        raise HTTPException(401, "Invalid token")
    user = db.get(User, uid)
    if not user:
        raise HTTPException(401, "Invalid token")
    return user
'@ | Set-Content app\auth.py -Encoding ascii

@'
from datetime import date
from fastapi import FastAPI, Depends, HTTPException
from fastapi.middleware.cors import CORSMiddleware
from pydantic import BaseModel, Field
from sqlalchemy import select, delete
from sqlalchemy.orm import Session
from .database import Base, engine, get_db
from .models import User, Cycle
from .auth import hash_password, verify_password, make_token, current_user

Base.metadata.create_all(engine)

app = FastAPI(title="Sikl API")
app.add_middleware(
    CORSMiddleware,
    allow_origins=["http://localhost:5173"],
    allow_methods=["*"],
    allow_headers=["*"],
)


class Credentials(BaseModel):
    email: str = Field(min_length=5, max_length=255)
    password: str = Field(min_length=8, max_length=128)


class CycleIn(BaseModel):
    start_date: date
    cycle_length: int = Field(ge=15, le=60)
    period_length: int = Field(ge=1, le=12)


class CycleOut(CycleIn):
    id: int
    model_config = {"from_attributes": True}


@app.get("/health")
def health():
    return {"ok": True}


@app.post("/auth/register")
def register(body: Credentials, db: Session = Depends(get_db)):
    email = body.email.strip().lower()
    if db.scalar(select(User).where(User.email == email)):
        raise HTTPException(409, "Email already registered")
    user = User(email=email, password_hash=hash_password(body.password))
    db.add(user)
    db.commit()
    db.refresh(user)
    return {"token": make_token(user.id)}


@app.post("/auth/login")
def login(body: Credentials, db: Session = Depends(get_db)):
    email = body.email.strip().lower()
    user = db.scalar(select(User).where(User.email == email))
    if not user or not verify_password(body.password, user.password_hash):
        raise HTTPException(401, "Wrong email or password")
    return {"token": make_token(user.id)}


@app.get("/cycles", response_model=list[CycleOut])
def list_cycles(user: User = Depends(current_user), db: Session = Depends(get_db)):
    q = select(Cycle).where(Cycle.user_id == user.id).order_by(Cycle.start_date.desc())
    return db.scalars(q).all()


@app.post("/cycles", response_model=CycleOut)
def add_cycle(body: CycleIn, user: User = Depends(current_user), db: Session = Depends(get_db)):
    c = Cycle(user_id=user.id, **body.model_dump())
    db.add(c)
    db.commit()
    db.refresh(c)
    return c


@app.delete("/cycles/{cycle_id}")
def delete_cycle(cycle_id: int, user: User = Depends(current_user), db: Session = Depends(get_db)):
    c = db.get(Cycle, cycle_id)
    if not c or c.user_id != user.id:
        raise HTTPException(404, "Not found")
    db.delete(c)
    db.commit()
    return {"ok": True}


@app.delete("/account")
def delete_account(user: User = Depends(current_user), db: Session = Depends(get_db)):
    # Foydalanuvchi butun ma'lumotini o'chira olishi shart (do'konlar ham talab qiladi)
    db.execute(delete(Cycle).where(Cycle.user_id == user.id))
    db.delete(user)
    db.commit()
    return {"ok": True}
'@ | Set-Content app\main.py -Encoding ascii

Write-Host "Tayyor: fayllar yaratildi." -ForegroundColor Green

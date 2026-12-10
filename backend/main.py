import hashlib, os, secrets, sqlite3
from datetime import datetime, timedelta
from typing import Optional
from fastapi import Depends, FastAPI, Header, HTTPException, Query
from pydantic import BaseModel, Field

DB = os.environ.get("DATABASE_URL", "diary.db")
app = FastAPI(title="Workout Diary API")

def conn():
    c = sqlite3.connect(DB)
    c.row_factory = sqlite3.Row
    c.execute("PRAGMA foreign_keys=ON")
    return c

def hp(p): return hashlib.pbkdf2_hmac("sha256", p.encode(), b"diary-salt", 100_000).hex()

def init():
    c = conn()
    c.executescript("""
    CREATE TABLE IF NOT EXISTS users(id INTEGER PRIMARY KEY, login TEXT UNIQUE NOT NULL, password_hash TEXT NOT NULL);
    CREATE TABLE IF NOT EXISTS sessions(token TEXT PRIMARY KEY, user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE, expires_at TEXT NOT NULL);
    CREATE TABLE IF NOT EXISTS workouts(id INTEGER PRIMARY KEY, owner_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
      title TEXT NOT NULL, kind TEXT NOT NULL CHECK(kind IN ('Силовая','Кардио','Растяжка')),
      duration_min INTEGER NOT NULL CHECK(duration_min>0), note TEXT NOT NULL DEFAULT '',
      created_at TEXT NOT NULL, updated_at TEXT NOT NULL);
    CREATE TABLE IF NOT EXISTS entries(id INTEGER PRIMARY KEY, workout_id INTEGER NOT NULL REFERENCES workouts(id) ON DELETE CASCADE,
      exercise TEXT NOT NULL, sets INTEGER NOT NULL CHECK(sets>0), reps INTEGER NOT NULL CHECK(reps>0), weight_kg REAL NOT NULL DEFAULT 0,
      UNIQUE(workout_id, exercise));
    """)
    if c.execute("SELECT COUNT(*) FROM users").fetchone()[0] == 0:
        now = datetime.utcnow().isoformat(timespec="seconds")
        for uid, (login, pw) in enumerate([("anna", "anna123"), ("boris", "boris123")], 1):
            c.execute("INSERT INTO users VALUES(?,?,?)", (uid, login, hp(pw)))
            for i, (t, k, d) in enumerate([("Грудь и трицепс", "Силовая", 60), ("Утренняя пробежка", "Кардио", 35), ("Растяжка после работы", "Растяжка", 20)], 1):
                cur = c.execute("INSERT INTO workouts(owner_id,title,kind,duration_min,note,created_at,updated_at) VALUES(?,?,?,?,?,?,?)",
                                (uid, f"{t}", k, d, "", now, now))
                if i == 1:
                    c.executemany("INSERT INTO entries(workout_id,exercise,sets,reps,weight_kg) VALUES(?,?,?,?,?)",
                                  [(cur.lastrowid, "Жим лёжа", 4, 8, 60), (cur.lastrowid, "Отжимания на брусьях", 3, 12, 0)])
                if i == 2:
                    c.execute("INSERT INTO entries(workout_id,exercise,sets,reps,weight_kg) VALUES(?,?,?,?,?)", (cur.lastrowid, "Бег 5 км", 1, 1, 0))
    c.commit(); c.close()
init()

class Login(BaseModel): login: str; password: str
class WorkoutIn(BaseModel):
    title: str = Field(min_length=1, max_length=80)
    kind: str = Field(pattern="^(Силовая|Кардио|Растяжка)$")
    duration_min: int = Field(gt=0, le=600)
    note: str = Field(default="", max_length=500)
class WorkoutPatch(BaseModel):
    title: Optional[str] = Field(default=None, min_length=1, max_length=80)
    kind: Optional[str] = Field(default=None, pattern="^(Силовая|Кардио|Растяжка)$")
    duration_min: Optional[int] = Field(default=None, gt=0, le=600)
    note: Optional[str] = Field(default=None, max_length=500)
class EntryIn(BaseModel):
    exercise: str = Field(min_length=1, max_length=60)
    sets: int = Field(gt=0, le=50)
    reps: int = Field(gt=0, le=500)
    weight_kg: float = Field(default=0, ge=0, le=1000)

def user(authorization: Optional[str] = Header(None)):
    if not authorization or not authorization.startswith("Bearer "): raise HTTPException(401, "Нет сессии")
    c = conn()
    r = c.execute("SELECT u.id, u.login, s.expires_at FROM sessions s JOIN users u ON u.id=s.user_id WHERE token=?", (authorization[7:],)).fetchone()
    c.close()
    if not r or r["expires_at"] < datetime.utcnow().isoformat(): raise HTTPException(401, "Сессия недействительна")
    return {"id": r["id"], "login": r["login"], "token": authorization[7:]}

def full(c, wid, uid):
    w = c.execute("SELECT * FROM workouts WHERE id=? AND owner_id=?", (wid, uid)).fetchone()
    if not w: raise HTTPException(404, "Тренировка не найдена")
    d = dict(w); d["entries"] = [dict(e) for e in c.execute("SELECT * FROM entries WHERE workout_id=? ORDER BY id", (wid,))]
    return d

@app.post("/auth/login")
def login(b: Login):
    c = conn()
    u = c.execute("SELECT * FROM users WHERE login=?", (b.login,)).fetchone()
    if not u or u["password_hash"] != hp(b.password): raise HTTPException(401, "Неверный логин или пароль")
    t = secrets.token_hex(24)
    c.execute("INSERT INTO sessions VALUES(?,?,?)", (t, u["id"], (datetime.utcnow() + timedelta(hours=8)).isoformat()))
    c.commit(); c.close()
    return {"access_token": t, "token_type": "bearer"}

@app.get("/auth/me")
def me(u=Depends(user)): return {"id": u["id"], "login": u["login"]}

@app.post("/auth/logout")
def logout(u=Depends(user)):
    c = conn(); c.execute("DELETE FROM sessions WHERE token=?", (u["token"],)); c.commit(); c.close()
    return {"ok": True}

@app.get("/workouts")
def list_w(q: str = "", kind: str = "", page: int = Query(1, ge=1), size: int = Query(10, ge=1, le=50), u=Depends(user)):
    c = conn()
    rows = c.execute("""SELECT w.*, (SELECT COUNT(*) FROM entries e WHERE e.workout_id=w.id) AS entries_count FROM workouts w
        WHERE owner_id=? AND title LIKE ? AND (?='' OR kind=?) ORDER BY created_at DESC, id DESC LIMIT ? OFFSET ?""",
        (u["id"], f"%{q}%", kind, kind, size + 1, (page - 1) * size)).fetchall()
    c.close()
    return {"items": [dict(r) for r in rows[:size]], "page": page, "size": size, "has_more": len(rows) > size}

@app.get("/workouts/{wid}")
def get_w(wid: int, u=Depends(user)):
    c = conn(); r = full(c, wid, u["id"]); c.close(); return r

@app.post("/workouts", status_code=201)
def create_w(b: WorkoutIn, u=Depends(user)):
    c = conn(); now = datetime.utcnow().isoformat(timespec="seconds")
    cur = c.execute("INSERT INTO workouts(owner_id,title,kind,duration_min,note,created_at,updated_at) VALUES(?,?,?,?,?,?,?)",
                    (u["id"], b.title, b.kind, b.duration_min, b.note, now, now))
    c.commit(); r = full(c, cur.lastrowid, u["id"]); c.close(); return r

@app.patch("/workouts/{wid}")
def patch_w(wid: int, b: WorkoutPatch, u=Depends(user)):
    c = conn(); full(c, wid, u["id"])
    data = b.model_dump(exclude_none=True)
    if data:
        sets = ", ".join(f"{k}=?" for k in data)
        c.execute(f"UPDATE workouts SET {sets}, updated_at=? WHERE id=?", (*data.values(), datetime.utcnow().isoformat(timespec="seconds"), wid))
        c.commit()
    r = full(c, wid, u["id"]); c.close(); return r

@app.delete("/workouts/{wid}", status_code=204)
def del_w(wid: int, u=Depends(user)):
    c = conn(); full(c, wid, u["id"])
    c.execute("DELETE FROM workouts WHERE id=?", (wid,)); c.commit(); c.close()

@app.post("/workouts/{wid}/entries", status_code=201)
def add_entry(wid: int, b: EntryIn, u=Depends(user)):
    c = conn(); full(c, wid, u["id"])
    if c.execute("SELECT 1 FROM entries WHERE workout_id=? AND lower(exercise)=lower(?)", (wid, b.exercise)).fetchone():
        raise HTTPException(409, "Это упражнение уже есть в тренировке")
    if c.execute("SELECT COUNT(*) FROM entries WHERE workout_id=?", (wid,)).fetchone()[0] >= 15:
        raise HTTPException(409, "В одной тренировке не больше 15 упражнений")
    c.execute("INSERT INTO entries(workout_id,exercise,sets,reps,weight_kg) VALUES(?,?,?,?,?)", (wid, b.exercise, b.sets, b.reps, b.weight_kg))
    c.commit(); r = full(c, wid, u["id"]); c.close(); return r

@app.delete("/workouts/{wid}/entries/{eid}")
def del_entry(wid: int, eid: int, u=Depends(user)):
    c = conn(); full(c, wid, u["id"])
    cur = c.execute("DELETE FROM entries WHERE id=? AND workout_id=?", (eid, wid))
    if cur.rowcount == 0:
        raise HTTPException(404, "Упражнение не найдено")
    c.commit(); r = full(c, wid, u["id"]); c.close(); return r
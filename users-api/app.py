import os
import sqlite3
from typing import Optional

from fastapi import FastAPI, HTTPException
from pydantic import BaseModel

app = FastAPI(title="Users API")

# Ruta de la base de datos (dentro del contenedor es /data/users.db)
DB_PATH = os.environ.get("DB_PATH", "/data/users.db")


# Modelos: definen qué datos se esperan en el JSON
class UsuarioNuevo(BaseModel):
    nombre: str
    correo: str
    password: str


class UsuarioEditar(BaseModel):
    nombre: Optional[str] = None
    correo: Optional[str] = None
    password: Optional[str] = None


def conectar():
    conexion = sqlite3.connect(DB_PATH)
    conexion.row_factory = sqlite3.Row  # permite leer las filas como diccionarios
    return conexion


def crear_tabla():
    os.makedirs(os.path.dirname(DB_PATH), exist_ok=True)
    with conectar() as c:
        c.execute("""
            CREATE TABLE IF NOT EXISTS users (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                nombre TEXT NOT NULL,
                correo TEXT NOT NULL UNIQUE,
                password TEXT NOT NULL
            )
        """)


crear_tabla()

COLUMNAS = "id, nombre, correo"  # nunca devolvemos la contraseña


# CREATE
@app.post("/users", status_code=201)
def registrar(usuario: UsuarioNuevo):
    try:
        with conectar() as c:
            cur = c.execute(
                "INSERT INTO users (nombre, correo, password) VALUES (?, ?, ?)",
                (usuario.nombre, usuario.correo, usuario.password),
            )
        return {"id": cur.lastrowid, "nombre": usuario.nombre, "correo": usuario.correo}
    except sqlite3.IntegrityError:
        raise HTTPException(status_code=400, detail="El correo ya está registrado")


# READ (todos)
@app.get("/users")
def listar():
    with conectar() as c:
        filas = c.execute(f"SELECT {COLUMNAS} FROM users").fetchall()
    return [dict(f) for f in filas]


# READ (uno)
@app.get("/users/{id}")
def obtener(id: int):
    with conectar() as c:
        fila = c.execute(f"SELECT {COLUMNAS} FROM users WHERE id = ?", (id,)).fetchone()
    if fila is None:
        raise HTTPException(status_code=404, detail="Usuario no encontrado")
    return dict(fila)


# UPDATE
@app.put("/users/{id}")
def actualizar(id: int, datos: UsuarioEditar):
    with conectar() as c:
        actual = c.execute("SELECT * FROM users WHERE id = ?", (id,)).fetchone()
        if actual is None:
            raise HTTPException(status_code=404, detail="Usuario no encontrado")
        c.execute(
            "UPDATE users SET nombre = ?, correo = ?, password = ? WHERE id = ?",
            (
                datos.nombre or actual["nombre"],
                datos.correo or actual["correo"],
                datos.password or actual["password"],
                id,
            ),
        )
    return {"mensaje": "Usuario actualizado"}


# DELETE
@app.delete("/users/{id}")
def eliminar(id: int):
    with conectar() as c:
        cur = c.execute("DELETE FROM users WHERE id = ?", (id,))
    if cur.rowcount == 0:
        raise HTTPException(status_code=404, detail="Usuario no encontrado")
    return {"mensaje": "Usuario eliminado"}

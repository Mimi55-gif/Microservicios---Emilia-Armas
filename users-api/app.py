import os
import sqlite3
from typing import Optional

import boto3
from fastapi import FastAPI, HTTPException
from pydantic import BaseModel

app = FastAPI(title="Users API")

# Ruta de la base de datos (dentro del contenedor es /data/users.db)
DB_PATH = os.environ.get("DB_PATH", "/data/users.db")
DB_MODE = os.environ.get("DB_MODE", "sqlite").lower()
DYNAMODB_TABLE = os.environ.get("DYNAMODB_TABLE", "users_table")

if DB_MODE not in {"sqlite", "dynamodb"}:
    raise RuntimeError("DB_MODE debe ser sqlite o dynamodb")

AWS_REGION = os.getenv("AWS_REGION") or os.getenv("AWS_DEFAULT_REGION") or "us-east-1"

dynamo_table = (
    boto3.resource("dynamodb", region_name=AWS_REGION).Table(DYNAMODB_TABLE)
    if DB_MODE == "dynamodb"
    else None
)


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
    if DB_MODE == "dynamodb":
        return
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


def siguiente_id():
    response = dynamo_table.update_item(
        Key={"id": -1},
        UpdateExpression="ADD next_id :increment",
        ExpressionAttributeValues={":increment": 1},
        ReturnValues="UPDATED_NEW",
    )
    return int(response["Attributes"]["next_id"])


def listar_items_dynamo():
    items = []
    pagina = dynamo_table.scan()
    items.extend(pagina.get("Items", []))
    while pagina.get("LastEvaluatedKey"):
        pagina = dynamo_table.scan(ExclusiveStartKey=pagina["LastEvaluatedKey"])
        items.extend(pagina.get("Items", []))
    return items


crear_tabla()

COLUMNAS = "id, nombre, correo"  # nunca devolvemos la contraseña


def serializar_usuario(item):
    return {
        "id": int(item["id"]),
        "nombre": item["nombre"],
        "correo": item["correo"],
    }


# CREATE
@app.post("/users", status_code=201)
def registrar(usuario: UsuarioNuevo):
    if DB_MODE == "dynamodb":
        existentes = [item for item in listar_items_dynamo() if "nombre" in item]
        if any(item.get("correo") == usuario.correo for item in existentes):
            raise HTTPException(status_code=400, detail="El correo ya está registrado")
        item = {
            "id": siguiente_id(),
            "nombre": usuario.nombre,
            "correo": usuario.correo,
            "password": usuario.password,
        }
        dynamo_table.put_item(Item=item, ConditionExpression="attribute_not_exists(id)")
        return serializar_usuario(item)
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
    if DB_MODE == "dynamodb":
        items = [
            item for item in listar_items_dynamo()
            if "nombre" in item
        ]
        items.sort(key=lambda item: int(item["id"]))
        return [serializar_usuario(item) for item in items]
    with conectar() as c:
        filas = c.execute(f"SELECT {COLUMNAS} FROM users").fetchall()
    return [dict(f) for f in filas]


# READ (uno)
@app.get("/users/{id}")
def obtener(id: int):
    if DB_MODE == "dynamodb":
        item = dynamo_table.get_item(Key={"id": id}).get("Item")
        if item is None or "nombre" not in item:
            raise HTTPException(status_code=404, detail="Usuario no encontrado")
        return serializar_usuario(item)
    with conectar() as c:
        fila = c.execute(f"SELECT {COLUMNAS} FROM users WHERE id = ?", (id,)).fetchone()
    if fila is None:
        raise HTTPException(status_code=404, detail="Usuario no encontrado")
    return dict(fila)


# UPDATE
@app.put("/users/{id}")
def actualizar(id: int, datos: UsuarioEditar):
    if DB_MODE == "dynamodb":
        key = {"id": id}
        actual = dynamo_table.get_item(Key=key).get("Item")
        if actual is None or "nombre" not in actual:
            raise HTTPException(status_code=404, detail="Usuario no encontrado")
        actual.update(datos.model_dump(exclude_unset=True, exclude_none=True))
        dynamo_table.put_item(Item=actual)
        return {"mensaje": "Usuario actualizado"}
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
    if DB_MODE == "dynamodb":
        response = dynamo_table.get_item(Key={"id": id}).get("Item")
        if response is None or "nombre" not in response:
            raise HTTPException(status_code=404, detail="Usuario no encontrado")
        dynamo_table.delete_item(Key={"id": id})
        return {"mensaje": "Usuario eliminado"}
    with conectar() as c:
        cur = c.execute("DELETE FROM users WHERE id = ?", (id,))
    if cur.rowcount == 0:
        raise HTTPException(status_code=404, detail="Usuario no encontrado")
    return {"mensaje": "Usuario eliminado"}

const express = require("express");
const Database = require("better-sqlite3");
const fs = require("fs");
const path = require("path");

const RUTA_DB = process.env.DB_PATH || "/data/products.db";
fs.mkdirSync(path.dirname(RUTA_DB), { recursive: true });

const db = new Database(RUTA_DB);
db.exec(`
  CREATE TABLE IF NOT EXISTS productos (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    nombre TEXT NOT NULL,
    precio REAL NOT NULL,
    descripcion TEXT,
    stock INTEGER NOT NULL DEFAULT 0
  )
`);

const app = express();
app.use(express.json()); // permite leer el body en formato JSON

// CREATE
app.post("/products", (req, res) => {
  const { nombre, precio, descripcion = "", stock = 0 } = req.body;
  if (!nombre || precio === undefined) {
    return res.status(400).json({ error: "Faltan campos: nombre, precio" });
  }
  const r = db
    .prepare("INSERT INTO productos (nombre, precio, descripcion, stock) VALUES (?, ?, ?, ?)")
    .run(nombre, precio, descripcion, stock);
  res.status(201).json({ id: r.lastInsertRowid, nombre, precio, descripcion, stock });
});

// READ (todos)
app.get("/products", (req, res) => {
  res.json(db.prepare("SELECT * FROM productos").all());
});

// READ (uno)
app.get("/products/:id", (req, res) => {
  const p = db.prepare("SELECT * FROM productos WHERE id = ?").get(req.params.id);
  if (!p) return res.status(404).json({ error: "Producto no encontrado" });
  res.json(p);
});

// UPDATE
app.put("/products/:id", (req, res) => {
  const actual = db.prepare("SELECT * FROM productos WHERE id = ?").get(req.params.id);
  if (!actual) return res.status(404).json({ error: "Producto no encontrado" });
  const n = { ...actual, ...req.body };
  db.prepare("UPDATE productos SET nombre = ?, precio = ?, descripcion = ?, stock = ? WHERE id = ?")
    .run(n.nombre, n.precio, n.descripcion, n.stock, req.params.id);
  res.json({ mensaje: "Producto actualizado" });
});

// DELETE
app.delete("/products/:id", (req, res) => {
  const r = db.prepare("DELETE FROM productos WHERE id = ?").run(req.params.id);
  if (r.changes === 0) return res.status(404).json({ error: "Producto no encontrado" });
  res.json({ mensaje: "Producto eliminado" });
});

app.listen(8003, "0.0.0.0", () => console.log("Products API en el puerto 8003"));

const express = require("express");
const Database = require("better-sqlite3");
const { DynamoDBClient } = require("@aws-sdk/client-dynamodb");
const {
  DynamoDBDocumentClient,
  GetCommand,
  PutCommand,
  ScanCommand,
  UpdateCommand,
  DeleteCommand,
} = require("@aws-sdk/lib-dynamodb");
const fs = require("fs");
const path = require("path");

const RUTA_DB = process.env.DB_PATH || "/data/products.db";
const DB_MODE = (process.env.DB_MODE || "sqlite").toLowerCase();
const DYNAMODB_TABLE = process.env.DYNAMODB_TABLE || "products_table";

if (!["sqlite", "dynamodb"].includes(DB_MODE)) {
  throw new Error("DB_MODE debe ser sqlite o dynamodb");
}

let db;
let dynamodb;
if (DB_MODE === "dynamodb") {
  dynamodb = DynamoDBDocumentClient.from(new DynamoDBClient({}));
} else {
  fs.mkdirSync(path.dirname(RUTA_DB), { recursive: true });
  db = new Database(RUTA_DB);
  db.exec(`
    CREATE TABLE IF NOT EXISTS productos (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      nombre TEXT NOT NULL,
      precio REAL NOT NULL,
      descripcion TEXT,
      stock INTEGER NOT NULL DEFAULT 0
    )
  `);
}

async function siguienteId() {
  const result = await dynamodb.send(new UpdateCommand({
    TableName: DYNAMODB_TABLE,
    Key: { id: -1 },
    UpdateExpression: "ADD next_id :increment",
    ExpressionAttributeValues: { ":increment": 1 },
    ReturnValues: "UPDATED_NEW",
  }));
  return result.Attributes.next_id;
}

async function listarItemsDynamo() {
  const items = [];
  let startKey;
  do {
    const page = await dynamodb.send(new ScanCommand({
      TableName: DYNAMODB_TABLE,
      FilterExpression: "attribute_exists(nombre)",
      ExclusiveStartKey: startKey,
    }));
    items.push(...(page.Items || []));
    startKey = page.LastEvaluatedKey;
  } while (startKey);
  return items;
}

function parseId(value) {
  const id = Number(value);
  return Number.isSafeInteger(id) && id > 0 ? id : null;
}

const app = express();
app.use(express.json()); // permite leer el body en formato JSON

// CREATE
app.post("/products", (req, res) => {
  const { nombre, precio, descripcion = "", stock = 0 } = req.body;
  if (!nombre || precio === undefined) {
    return res.status(400).json({ error: "Faltan campos: nombre, precio" });
  }
  if (DB_MODE === "dynamodb") {
    return (async () => {
      try {
        const product = { id: await siguienteId(), nombre, precio, descripcion, stock };
        await dynamodb.send(new PutCommand({ TableName: DYNAMODB_TABLE, Item: product }));
        return res.status(201).json(product);
      } catch (error) {
        return res.status(500).json({ error: error.message });
      }
    })();
  }
  const r = db
    .prepare("INSERT INTO productos (nombre, precio, descripcion, stock) VALUES (?, ?, ?, ?)")
    .run(nombre, precio, descripcion, stock);
  res.status(201).json({ id: r.lastInsertRowid, nombre, precio, descripcion, stock });
});

// READ (todos)
app.get("/products", async (req, res) => {
  if (DB_MODE === "dynamodb") {
    try {
      return res.json(await listarItemsDynamo());
    } catch (error) {
      return res.status(500).json({ error: error.message });
    }
  }
  res.json(db.prepare("SELECT * FROM productos").all());
});

// READ (uno)
app.get("/products/:id", async (req, res) => {
  if (DB_MODE === "dynamodb") {
    const id = parseId(req.params.id);
    if (id === null) return res.status(400).json({ error: "ID inválido" });
    try {
      const result = await dynamodb.send(new GetCommand({ TableName: DYNAMODB_TABLE, Key: { id } }));
      if (!result.Item || !result.Item.nombre) {
        return res.status(404).json({ error: "Producto no encontrado" });
      }
      return res.json(result.Item);
    } catch (error) {
      return res.status(500).json({ error: error.message });
    }
  }
  const p = db.prepare("SELECT * FROM productos WHERE id = ?").get(req.params.id);
  if (!p) return res.status(404).json({ error: "Producto no encontrado" });
  res.json(p);
});

// UPDATE
app.put("/products/:id", async (req, res) => {
  if (DB_MODE === "dynamodb") {
    const id = parseId(req.params.id);
    if (id === null) return res.status(400).json({ error: "ID inválido" });
    try {
      const current = await dynamodb.send(new GetCommand({
        TableName: DYNAMODB_TABLE,
        Key: { id },
      }));
      if (!current.Item || !current.Item.nombre) {
        return res.status(404).json({ error: "Producto no encontrado" });
      }
      const updated = { ...current.Item, ...req.body, id };
      await dynamodb.send(new PutCommand({ TableName: DYNAMODB_TABLE, Item: updated }));
      return res.json({ mensaje: "Producto actualizado" });
    } catch (error) {
      return res.status(500).json({ error: error.message });
    }
  }
  const actual = db.prepare("SELECT * FROM productos WHERE id = ?").get(req.params.id);
  if (!actual) return res.status(404).json({ error: "Producto no encontrado" });
  const n = { ...actual, ...req.body };
  db.prepare("UPDATE productos SET nombre = ?, precio = ?, descripcion = ?, stock = ? WHERE id = ?")
    .run(n.nombre, n.precio, n.descripcion, n.stock, req.params.id);
  res.json({ mensaje: "Producto actualizado" });
});

// DELETE
app.delete("/products/:id", async (req, res) => {
  if (DB_MODE === "dynamodb") {
    const id = parseId(req.params.id);
    if (id === null) return res.status(400).json({ error: "ID inválido" });
    try {
      const current = await dynamodb.send(new GetCommand({
        TableName: DYNAMODB_TABLE,
        Key: { id },
      }));
      if (!current.Item || !current.Item.nombre) {
        return res.status(404).json({ error: "Producto no encontrado" });
      }
      await dynamodb.send(new DeleteCommand({ TableName: DYNAMODB_TABLE, Key: { id } }));
      return res.json({ mensaje: "Producto eliminado" });
    } catch (error) {
      return res.status(500).json({ error: error.message });
    }
  }
  const r = db.prepare("DELETE FROM productos WHERE id = ?").run(req.params.id);
  if (r.changes === 0) return res.status(404).json({ error: "Producto no encontrado" });
  res.json({ mensaje: "Producto eliminado" });
});

app.listen(8003, "0.0.0.0", () => console.log("Products API en el puerto 8003"));

package main

import (
	"database/sql"
	"encoding/json"
	"log"
	"net/http"
	"os"
	"path/filepath"
	"time"

	_ "modernc.org/sqlite" // driver de SQLite (solo Go, no necesita compilador de C)
)

type Pedido struct {
	ID       int64  `json:"id"`
	Cliente  string `json:"cliente"`
	Producto string `json:"producto"`
	Cantidad int    `json:"cantidad"`
	Estado   string `json:"estado"`
	Fecha    string `json:"fecha"`
}

var db *sql.DB

// Función auxiliar: responde siempre en JSON
func responder(w http.ResponseWriter, codigo int, datos any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(codigo)
	json.NewEncoder(w).Encode(datos)
}

// CREATE
func crear(w http.ResponseWriter, r *http.Request) {
	var p Pedido
	if err := json.NewDecoder(r.Body).Decode(&p); err != nil || p.Cliente == "" || p.Producto == "" {
		responder(w, 400, map[string]string{"error": "Faltan campos: cliente, producto, cantidad"})
		return
	}
	p.Estado = "pendiente"
	p.Fecha = time.Now().Format("2006-01-02 15:04:05")
	res, err := db.Exec("INSERT INTO pedidos (cliente, producto, cantidad, estado, fecha) VALUES (?, ?, ?, ?, ?)",
		p.Cliente, p.Producto, p.Cantidad, p.Estado, p.Fecha)
	if err != nil {
		responder(w, 500, map[string]string{"error": err.Error()})
		return
	}
	p.ID, _ = res.LastInsertId()
	responder(w, 201, p)
}

// READ (todos)
func listar(w http.ResponseWriter, r *http.Request) {
	filas, err := db.Query("SELECT id, cliente, producto, cantidad, estado, fecha FROM pedidos")
	if err != nil {
		responder(w, 500, map[string]string{"error": err.Error()})
		return
	}
	defer filas.Close()
	pedidos := []Pedido{}
	for filas.Next() {
		var p Pedido
		filas.Scan(&p.ID, &p.Cliente, &p.Producto, &p.Cantidad, &p.Estado, &p.Fecha)
		pedidos = append(pedidos, p)
	}
	responder(w, 200, pedidos)
}

// READ (uno)
func obtener(w http.ResponseWriter, r *http.Request) {
	var p Pedido
	err := db.QueryRow("SELECT id, cliente, producto, cantidad, estado, fecha FROM pedidos WHERE id = ?",
		r.PathValue("id")).Scan(&p.ID, &p.Cliente, &p.Producto, &p.Cantidad, &p.Estado, &p.Fecha)
	if err == sql.ErrNoRows {
		responder(w, 404, map[string]string{"error": "Pedido no encontrado"})
		return
	}
	responder(w, 200, p)
}

// UPDATE (solo el estado)
func actualizarEstado(w http.ResponseWriter, r *http.Request) {
	var datos struct {
		Estado string `json:"estado"`
	}
	if err := json.NewDecoder(r.Body).Decode(&datos); err != nil || datos.Estado == "" {
		responder(w, 400, map[string]string{"error": "Falta el campo: estado"})
		return
	}
	res, _ := db.Exec("UPDATE pedidos SET estado = ? WHERE id = ?", datos.Estado, r.PathValue("id"))
	if n, _ := res.RowsAffected(); n == 0 {
		responder(w, 404, map[string]string{"error": "Pedido no encontrado"})
		return
	}
	responder(w, 200, map[string]string{"mensaje": "Estado actualizado"})
}

// DELETE
func eliminar(w http.ResponseWriter, r *http.Request) {
	res, _ := db.Exec("DELETE FROM pedidos WHERE id = ?", r.PathValue("id"))
	if n, _ := res.RowsAffected(); n == 0 {
		responder(w, 404, map[string]string{"error": "Pedido no encontrado"})
		return
	}
	responder(w, 200, map[string]string{"mensaje": "Pedido eliminado"})
}

func main() {
	ruta := os.Getenv("DB_PATH")
	if ruta == "" {
		ruta = "/data/orders.db"
	}
	os.MkdirAll(filepath.Dir(ruta), 0755)

	var err error
	db, err = sql.Open("sqlite", ruta)
	if err != nil {
		log.Fatal(err)
	}
	db.SetMaxOpenConns(1) // SQLite funciona mejor con una sola conexión
	_, err = db.Exec(`CREATE TABLE IF NOT EXISTS pedidos (
		id INTEGER PRIMARY KEY AUTOINCREMENT,
		cliente TEXT NOT NULL,
		producto TEXT NOT NULL,
		cantidad INTEGER NOT NULL DEFAULT 1,
		estado TEXT NOT NULL,
		fecha TEXT NOT NULL
	)`)
	if err != nil {
		log.Fatal(err)
	}

	mux := http.NewServeMux()
	mux.HandleFunc("POST /orders", crear)
	mux.HandleFunc("GET /orders", listar)
	mux.HandleFunc("GET /orders/{id}", obtener)
	mux.HandleFunc("PUT /orders/{id}", actualizarEstado)
	mux.HandleFunc("DELETE /orders/{id}", eliminar)

	log.Println("Orders API en el puerto 8002")
	log.Fatal(http.ListenAndServe(":8002", mux))
}

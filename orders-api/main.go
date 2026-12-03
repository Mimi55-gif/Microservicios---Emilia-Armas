package main

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"log"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"time"

	"github.com/aws/aws-sdk-go-v2/aws"
	"github.com/aws/aws-sdk-go-v2/config"
	"github.com/aws/aws-sdk-go-v2/feature/dynamodb/attributevalue"
	"github.com/aws/aws-sdk-go-v2/service/dynamodb"
	"github.com/aws/aws-sdk-go-v2/service/dynamodb/types"
	_ "modernc.org/sqlite" // driver de SQLite (solo Go, no necesita compilador de C)
)

type Pedido struct {
	ID       int64  `json:"id" dynamodbav:"id"`
	Cliente  string `json:"cliente" dynamodbav:"cliente"`
	Producto string `json:"producto" dynamodbav:"producto"`
	Cantidad int    `json:"cantidad" dynamodbav:"cantidad"`
	Estado   string `json:"estado" dynamodbav:"estado"`
	Fecha    string `json:"fecha" dynamodbav:"fecha"`
}

var db *sql.DB
var dynamo *dynamodb.Client
var dynamoTable string
var dbMode string

func siguienteID(ctx context.Context) (int64, error) {
	out, err := dynamo.UpdateItem(ctx, &dynamodb.UpdateItemInput{
		TableName:        aws.String(dynamoTable),
		Key:              map[string]types.AttributeValue{"id": &types.AttributeValueMemberN{Value: "-1"}},
		UpdateExpression: aws.String("ADD next_id :increment"),
		ExpressionAttributeValues: map[string]types.AttributeValue{
			":increment": &types.AttributeValueMemberN{Value: "1"},
		},
		ReturnValues: types.ReturnValueUpdatedNew,
	})
	if err != nil {
		return 0, err
	}
	var counter struct {
		NextID int64 `dynamodbav:"next_id"`
	}
	err = attributevalue.UnmarshalMap(out.Attributes, &counter)
	return counter.NextID, err
}

func claveDynamo(id int64) map[string]types.AttributeValue {
	return map[string]types.AttributeValue{"id": &types.AttributeValueMemberN{Value: strconv.FormatInt(id, 10)}}
}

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
	if dbMode == "dynamodb" {
		id, err := siguienteID(r.Context())
		if err == nil {
			p.ID = id
			var item map[string]types.AttributeValue
			item, err = attributevalue.MarshalMap(p)
			if err == nil {
				_, err = dynamo.PutItem(r.Context(), &dynamodb.PutItemInput{
					TableName: aws.String(dynamoTable), Item: item,
				})
			}
		}
		if err != nil {
			responder(w, 500, map[string]string{"error": err.Error()})
			return
		}
		responder(w, 201, p)
		return
	}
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
	if dbMode == "dynamodb" {
		pedidos := []Pedido{}
		var startKey map[string]types.AttributeValue
		for {
			out, err := dynamo.Scan(r.Context(), &dynamodb.ScanInput{
				TableName:         aws.String(dynamoTable),
				FilterExpression:  aws.String("attribute_exists(cliente)"),
				ExclusiveStartKey: startKey,
			})
			if err != nil {
				responder(w, 500, map[string]string{"error": err.Error()})
				return
			}
			page := []Pedido{}
			if err := attributevalue.UnmarshalListOfMaps(out.Items, &page); err != nil {
				responder(w, 500, map[string]string{"error": err.Error()})
				return
			}
			pedidos = append(pedidos, page...)
			if len(out.LastEvaluatedKey) == 0 {
				break
			}
			startKey = out.LastEvaluatedKey
		}
		responder(w, 200, pedidos)
		return
	}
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
	if dbMode == "dynamodb" {
		id, err := strconv.ParseInt(r.PathValue("id"), 10, 64)
		if err != nil {
			responder(w, 400, map[string]string{"error": "ID inválido"})
			return
		}
		out, err := dynamo.GetItem(r.Context(), &dynamodb.GetItemInput{
			TableName: aws.String(dynamoTable), Key: claveDynamo(id),
		})
		if err != nil {
			responder(w, 500, map[string]string{"error": err.Error()})
			return
		}
		if len(out.Item) == 0 || out.Item["cliente"] == nil {
			responder(w, 404, map[string]string{"error": "Pedido no encontrado"})
			return
		}
		var pedido Pedido
		if err := attributevalue.UnmarshalMap(out.Item, &pedido); err != nil {
			responder(w, 500, map[string]string{"error": err.Error()})
			return
		}
		responder(w, 200, pedido)
		return
	}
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
	if dbMode == "dynamodb" {
		id, err := strconv.ParseInt(r.PathValue("id"), 10, 64)
		if err != nil {
			responder(w, 400, map[string]string{"error": "ID inválido"})
			return
		}
		_, err = dynamo.UpdateItem(r.Context(), &dynamodb.UpdateItemInput{
			TableName: aws.String(dynamoTable), Key: claveDynamo(id),
			UpdateExpression:    aws.String("SET estado = :estado"),
			ConditionExpression: aws.String("attribute_exists(cliente)"),
			ExpressionAttributeValues: map[string]types.AttributeValue{
				":estado": &types.AttributeValueMemberS{Value: datos.Estado},
			},
		})
		if err != nil {
			var conditional *types.ConditionalCheckFailedException
			if errors.As(err, &conditional) {
				responder(w, 404, map[string]string{"error": "Pedido no encontrado"})
				return
			}
			responder(w, 500, map[string]string{"error": err.Error()})
			return
		}
		responder(w, 200, map[string]string{"mensaje": "Estado actualizado"})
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
	if dbMode == "dynamodb" {
		id, err := strconv.ParseInt(r.PathValue("id"), 10, 64)
		if err != nil {
			responder(w, 400, map[string]string{"error": "ID inválido"})
			return
		}
		_, err = dynamo.DeleteItem(r.Context(), &dynamodb.DeleteItemInput{
			TableName: aws.String(dynamoTable), Key: claveDynamo(id),
			ConditionExpression: aws.String("attribute_exists(cliente)"),
		})
		if err != nil {
			var conditional *types.ConditionalCheckFailedException
			if errors.As(err, &conditional) {
				responder(w, 404, map[string]string{"error": "Pedido no encontrado"})
				return
			}
			responder(w, 500, map[string]string{"error": err.Error()})
			return
		}
		responder(w, 200, map[string]string{"mensaje": "Pedido eliminado"})
		return
	}
	res, _ := db.Exec("DELETE FROM pedidos WHERE id = ?", r.PathValue("id"))
	if n, _ := res.RowsAffected(); n == 0 {
		responder(w, 404, map[string]string{"error": "Pedido no encontrado"})
		return
	}
	responder(w, 200, map[string]string{"mensaje": "Pedido eliminado"})
}

func main() {
	dbMode = os.Getenv("DB_MODE")
	if dbMode == "" {
		dbMode = "sqlite"
	}
	if dbMode != "sqlite" && dbMode != "dynamodb" {
		log.Fatal("DB_MODE debe ser sqlite o dynamodb")
	}
	if dbMode == "dynamodb" {
		dynamoTable = os.Getenv("DYNAMODB_TABLE")
		if dynamoTable == "" {
			log.Fatal("DYNAMODB_TABLE es obligatorio con DB_MODE=dynamodb")
		}
		cfg, err := config.LoadDefaultConfig(context.Background())
		if err != nil {
			log.Fatal(err)
		}
		dynamo = dynamodb.NewFromConfig(cfg)
	} else {
		ruta := os.Getenv("DB_PATH")
		if ruta == "" {
			ruta = "/data/orders.db"
		}
		if err := os.MkdirAll(filepath.Dir(ruta), 0755); err != nil {
			log.Fatal(err)
		}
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

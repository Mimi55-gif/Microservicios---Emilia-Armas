# Arquitectura de Microservicios: 4 APIs + SQLite + Docker Compose

| API | Lenguaje | Puerto | Base de datos | Volumen |
|-----|----------|--------|---------------|---------|
| Users | Python (FastAPI) | 8000 | users.db | users_data |
| Auth | Java | 8001 | auth.db | auth_data |
| Orders | Go | 8002 | orders.db | orders_data |
| Products | JavaScript (Express) | 8003 | products.db | products_data |

## Cómo ejecutar
```bash
docker compose up --build -d     # construir y levantar los 4 servicios
docker compose ps                # estado de los contenedores
docker compose logs -f           # ver logs (Ctrl+C para salir)
docker compose stop              # detener (los datos se conservan)
docker compose up -d             # volver a levantar
docker compose down              # eliminar contenedores (los volúmenes se conservan)
docker compose down -v           # eliminar también los volúmenes (se borran los datos)
```

## Documentación interactiva de Users (FastAPI)
Abrir http://localhost:8000/docs en el navegador.

## Prueba automática
```bash
bash test.sh
```

## Probar los endpoints (curl)

### Users API (8000)
```bash
curl -X POST localhost:8000/users -H "Content-Type: application/json" -d '{"nombre":"Ana","correo":"ana@mail.com","password":"abc123"}'
curl localhost:8000/users
curl localhost:8000/users/1
curl -X PUT localhost:8000/users/1 -H "Content-Type: application/json" -d '{"nombre":"Ana Maria"}'
curl -X DELETE localhost:8000/users/1
```

### Auth API (8001) — usuario de prueba: admin / 1234
```bash
curl localhost:8001/health
curl -X POST localhost:8001/login -H "Content-Type: application/json" -d '{"usuario":"admin","password":"1234"}'
curl -X POST localhost:8001/login -H "Content-Type: application/json" -d '{"usuario":"admin","password":"mal"}'
curl localhost:8001/registros
```

### Orders API (8002)
```bash
curl -X POST localhost:8002/orders -H "Content-Type: application/json" -d '{"cliente":"Ana","producto":"Mouse","cantidad":2}'
curl localhost:8002/orders
curl localhost:8002/orders/1
curl -X PUT localhost:8002/orders/1 -H "Content-Type: application/json" -d '{"estado":"enviado"}'
curl -X DELETE localhost:8002/orders/1
```

### Products API (8003)
```bash
curl -X POST localhost:8003/products -H "Content-Type: application/json" -d '{"nombre":"Teclado","precio":25.5,"descripcion":"Mecánico","stock":10}'
curl localhost:8003/products
curl localhost:8003/products/1
curl -X PUT localhost:8003/products/1 -H "Content-Type: application/json" -d '{"stock":8}'
curl -X DELETE localhost:8003/products/1
```

## Probar la persistencia
1. Crear datos (por ejemplo un usuario y un producto).
2. `docker compose down` (elimina los contenedores).
3. `docker compose up -d`.
4. Consultar de nuevo: los datos siguen ahí, porque viven en los volúmenes.

## Estructura
```
.
├── docker-compose.yml
├── users-api/     (app.py, requirements.txt, Dockerfile)
├── auth-api/      (pom.xml, src/main/java/AuthApi.java, Dockerfile)
├── orders-api/    (main.go, go.mod, Dockerfile)
└── products-api/  (index.js, package.json, Dockerfile)
```
Las bases de datos se crean automáticamente al iniciar cada API (`CREATE TABLE IF NOT EXISTS`).

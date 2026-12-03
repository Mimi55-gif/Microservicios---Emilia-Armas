# Microservicios en Docker Compose (SQLite) y AWS ECS Fargate (DynamoDB)

Arquitectura de cuatro microservicios independientes en **Python**, **Java**, **Go** y **JavaScript** que utilizan **SQLite** en el entorno local (con volúmenes Docker independientes) y **Amazon DynamoDB** al desplegarse en **AWS ECS con Fargate**, seleccionando el motor de base de datos mediante la variable de entorno `DB_MODE` sin duplicar código.

## Arquitectura

| Microservicio | Lenguaje / Framework | Puerto | Local (`DB_MODE=sqlite`) | Volumen local | AWS (`DB_MODE=dynamodb`) |
|---------------|----------------------|--------|--------------------------|---------------|--------------------------|
| **Users API** | Python (FastAPI) | `8000` | `/data/users.db` | `users_data` | `users_table` |
| **Auth API** | Java 17 (HttpServer) | `8001` | `/data/auth.db` | `auth_data` | `auth_table` |
| **Orders API** | Go (`net/http`) | `8002` | `/data/orders.db` | `orders_data` | `orders_table` |
| **Products API** | JavaScript (Node.js / Express) | `8003` | `/data/products.db` | `products_data` | `products_table` |

### Componentes en AWS
- **Amazon ECR:** 4 repositorios independientes (`users-api`, `auth-api`, `orders-api`, `products-api`).
- **Amazon ECS + AWS Fargate:** 1 clúster (`microservices-fargate`), 4 definiciones de tarea y 4 servicios Fargate independientes con IP pública habilitada.
- **Amazon DynamoDB:** 4 tablas bajo demanda (`users_table`, `auth_table`, `orders_table`, `products_table`), una exclusiva por microservicio.
- **AWS IAM (mínimo privilegio):** 1 Execution Role para ECR/CloudWatch/SSM y 4 Task Roles independientes donde cada microservicio tiene permisos únicamente sobre su propia tabla DynamoDB.
- **Amazon CloudWatch Logs:** 4 grupos de logs (`/ecs/users-api`, `/ecs/auth-api`, `/ecs/orders-api`, `/ecs/products-api`).
- **AWS Systems Manager Parameter Store:** almacena `AUTH_USERNAME` y `AUTH_PASSWORD` como `SecureString` sin exponer credenciales en el repositorio.

---

## Estructura del proyecto

```text
.
├── docker-compose.yml
├── test.sh
├── users-api/          # Python (FastAPI) - puerto 8000
├── auth-api/           # Java 17 - puerto 8001
├── orders-api/         # Go - puerto 8002
├── products-api/       # Node.js (Express) - puerto 8003
└── deploy/
    ├── aws-cli/
    │   ├── 01-ecr-push.ps1     # Crea repos ECR, construye y sube las 4 imágenes
    │   ├── 02-deploy-aws.ps1   # Crea DynamoDB, IAM, CloudWatch, SG y ECS Fargate
    │   ├── 03-verify-aws.ps1   # Prueba CRUD, DynamoDB y CloudWatch en AWS
    │   └── 04-destroy-aws.ps1  # Elimina todos los recursos para evitar costos
    ├── push-images.ps1
    └── terraform/              # Alternativa IaC en Terraform
```

---

## Parte 1. Ejecución local (Docker Compose + SQLite)

```bash
docker compose up --build -d     # construir y levantar los 4 servicios
docker compose ps                # verificar contenedores en ejecución
docker compose logs -f           # ver logs en vivo
docker compose down              # detener y eliminar contenedores (conserva volúmenes)
docker compose up -d             # volver a levantar (los datos persisten)
docker compose down -v           # eliminar contenedores y volúmenes
```

Documentación interactiva de Users API (FastAPI): `http://localhost:8000/docs`

### Prueba rápida de endpoints

```bash
# Users API (8000)
curl -X POST http://localhost:8000/users -H "Content-Type: application/json" -d '{"nombre":"Ana","correo":"ana@mail.com","password":"abc123"}'
curl http://localhost:8000/users
curl http://localhost:8000/users/1
curl -X PUT http://localhost:8000/users/1 -H "Content-Type: application/json" -d '{"nombre":"Ana Maria"}'
curl -X DELETE http://localhost:8000/users/1

# Auth API (8001) - credenciales de prueba: admin / 1234
curl http://localhost:8001/health
curl -X POST http://localhost:8001/login -H "Content-Type: application/json" -d '{"usuario":"admin","password":"1234"}'
curl http://localhost:8001/registros

# Orders API (8002)
curl -X POST http://localhost:8002/orders -H "Content-Type: application/json" -d '{"cliente":"Ana","producto":"Mouse","cantidad":2}'
curl http://localhost:8002/orders
curl http://localhost:8002/orders/1
curl -X PUT http://localhost:8002/orders/1 -H "Content-Type: application/json" -d '{"estado":"enviado"}'
curl -X DELETE http://localhost:8002/orders/1

# Products API (8003)
curl -X POST http://localhost:8003/products -H "Content-Type: application/json" -d '{"nombre":"Teclado","precio":25.5,"descripcion":"Mecanico","stock":10}'
curl http://localhost:8003/products
curl http://localhost:8003/products/1
curl -X PUT http://localhost:8003/products/1 -H "Content-Type: application/json" -d '{"stock":8}'
curl -X DELETE http://localhost:8003/products/1
```

---

## Partes 2 a 5. Despliegue y validación en AWS (ECR + ECS Fargate + DynamoDB)

### Requisitos previos
- Docker Desktop en ejecución (con soporte `linux/amd64`).
- AWS CLI v2 autenticado (`aws login` o `aws configure`). Verifica con:

```powershell
aws sts get-caller-identity
```

> **Seguridad:** nunca guardes claves de acceso, contraseñas ni archivos `.env` en GitHub. Las tareas de ECS se autentican contra DynamoDB usando su **IAM Task Role**.

### Paso 1. Crear repositorios ECR y publicar las 4 imágenes

```powershell
.\deploy\aws-cli\01-ecr-push.ps1 -Region us-east-1
```

### Paso 2. Desplegar DynamoDB, IAM, CloudWatch y ECS Fargate

```powershell
.\deploy\aws-cli\02-deploy-aws.ps1 -Region us-east-1
```

El script solicitará la contraseña inicial de prueba para `auth-api`, creará las 4 tablas DynamoDB, roles IAM independientes, grupos de seguridad, el clúster `microservices-fargate`, las 4 definiciones de tarea y los 4 servicios Fargate, e imprimirá la URL pública (`http://<IP_PUBLICA>:<PUERTO>`) de cada API.

### Paso 3. Validar APIs, DynamoDB y CloudWatch Logs

```powershell
.\deploy\aws-cli\03-verify-aws.ps1 -Region us-east-1
```

### Paso 4. Validar persistencia tras reemplazar tareas en Fargate

```powershell
aws ecs update-service --cluster microservices-fargate --service users-api --force-new-deployment --region us-east-1
aws ecs wait services-stable --cluster microservices-fargate --services users-api --region us-east-1
```

Al consultar nuevamente la nueva IP pública de `users-api` (`GET /users`), los registros creados antes del reinicio siguen intactos en `users_table` (DynamoDB).

### Paso 5. Eliminar todos los recursos de AWS al terminar

```powershell
.\deploy\aws-cli\04-destroy-aws.ps1 -Region us-east-1
```

---

## Selección dinámica de base de datos (`DB_MODE`)

Cada microservicio lee `DB_MODE`:
- **`DB_MODE=sqlite`** (valor por defecto en `docker-compose.yml`): crea y usa su archivo `.db` en `/data` sobre un volumen independiente.
- **`DB_MODE=dynamodb`** (configurado en las definiciones de tarea de ECS Fargate): se conecta a la tabla indicada en `DYNAMODB_TABLE` usando el SDK oficial de AWS y el rol IAM asignado a la tarea.

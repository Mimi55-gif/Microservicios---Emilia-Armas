#!/bin/bash
# Prueba rápida de las 4 APIs (requiere que docker compose esté levantado)
# Uso: bash test.sh
H="Content-Type: application/json"
sacar_id() { grep -o '"id": *[0-9]*' | head -1 | grep -o '[0-9]*'; }

echo "=============== USERS API (8000) ==============="
R=$(curl -s -X POST localhost:8000/users -H "$H" -d "{\"nombre\":\"Ana\",\"correo\":\"ana$RANDOM@mail.com\",\"password\":\"abc123\"}")
echo "Crear:      $R"
ID=$(echo "$R" | sacar_id)
echo "Listar:     $(curl -s localhost:8000/users)"
echo "Uno:        $(curl -s localhost:8000/users/$ID)"
echo "Actualizar: $(curl -s -X PUT localhost:8000/users/$ID -H "$H" -d '{"nombre":"Ana Maria"}')"
echo "Eliminar:   $(curl -s -X DELETE localhost:8000/users/$ID)"

echo; echo "=============== AUTH API (8001) ==============="
echo "Health:        $(curl -s localhost:8001/health)"
echo "Login válido:  $(curl -s -X POST localhost:8001/login -H "$H" -d '{"usuario":"admin","password":"1234"}')"
echo "Login inválido:$(curl -s -X POST localhost:8001/login -H "$H" -d '{"usuario":"admin","password":"mal"}')"
echo "Registros:     $(curl -s localhost:8001/registros)"

echo; echo "=============== ORDERS API (8002) ==============="
R=$(curl -s -X POST localhost:8002/orders -H "$H" -d '{"cliente":"Ana","producto":"Mouse","cantidad":2}')
echo "Crear:      $R"
ID=$(echo "$R" | sacar_id)
echo "Listar:     $(curl -s localhost:8002/orders)"
echo "Uno:        $(curl -s localhost:8002/orders/$ID)"
echo "Actualizar: $(curl -s -X PUT localhost:8002/orders/$ID -H "$H" -d '{"estado":"enviado"}')"
echo "Eliminar:   $(curl -s -X DELETE localhost:8002/orders/$ID)"

echo; echo "=============== PRODUCTS API (8003) ==============="
R=$(curl -s -X POST localhost:8003/products -H "$H" -d '{"nombre":"Teclado","precio":25.5,"descripcion":"Mecánico","stock":10}')
echo "Crear:      $R"
ID=$(echo "$R" | sacar_id)
echo "Listar:     $(curl -s localhost:8003/products)"
echo "Uno:        $(curl -s localhost:8003/products/$ID)"
echo "Actualizar: $(curl -s -X PUT localhost:8003/products/$ID -H "$H" -d '{"stock":8}')"
echo "Eliminar:   $(curl -s -X DELETE localhost:8003/products/$ID)"
echo; echo "Listo."

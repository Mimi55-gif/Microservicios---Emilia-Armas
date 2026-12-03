param(
    [string]$Region = "us-east-1",
    [string]$ClusterName = "microservices-fargate",
    [string]$AuthUsername = "admin",
    [string]$AuthPassword = "1234"
)

$ErrorActionPreference = "Stop"

$Services = @(
    @{ Name = "users-api";    Port = 8000; Table = "users_table" }
    @{ Name = "auth-api";     Port = 8001; Table = "auth_table" }
    @{ Name = "orders-api";   Port = 8002; Table = "orders_table" }
    @{ Name = "products-api"; Port = 8003; Table = "products_table" }
)

Write-Host "=== 1. Obteniendo IPs publicas de las tareas Fargate ===" -ForegroundColor Cyan
$Endpoints = @{}
foreach ($svc in $Services) {
    $TaskArn = (aws ecs list-tasks --cluster $ClusterName --service-name $svc.Name --desired-status RUNNING --region $Region --query "taskArns[0]" --output text).Trim()
    if ([string]::IsNullOrWhiteSpace($TaskArn) -or $TaskArn -eq "None") {
        throw "No hay tareas RUNNING para $($svc.Name)."
    }
    $EniId = (aws ecs describe-tasks --cluster $ClusterName --tasks $TaskArn --region $Region --query "tasks[0].attachments[0].details[?name=='networkInterfaceId'].value" --output text).Trim()
    $PublicIp = (aws ec2 describe-network-interfaces --network-interface-ids $EniId --region $Region --query "NetworkInterfaces[0].Association.PublicIp" --output text).Trim()
    $Endpoints[$svc.Name] = "http://${PublicIp}:$($svc.Port)"
    Write-Host "  $($svc.Name): $($Endpoints[$svc.Name])" -ForegroundColor Green
}

$rand = Get-Random -Minimum 1000 -Maximum 9999

Write-Host "`n=== 2. Probando USERS API (CRUD + registro persistente) ===" -ForegroundColor Cyan
$uBase = $Endpoints["users-api"]
$u1 = Invoke-RestMethod -Method Post -Uri "$uBase/users" -ContentType "application/json" -Body (@{ nombre = "Ana Persistencia"; correo = "ana$rand@uide.edu.ec"; password = "clave" } | ConvertTo-Json)
Write-Host "POST /users (persistente): $($u1 | ConvertTo-Json -Compress)"
$uTemp = Invoke-RestMethod -Method Post -Uri "$uBase/users" -ContentType "application/json" -Body (@{ nombre = "Temporal"; correo = "temp$rand@uide.edu.ec"; password = "clave" } | ConvertTo-Json)
Write-Host "GET /users/$($uTemp.id): $(Invoke-RestMethod -Uri "$uBase/users/$($uTemp.id)" | ConvertTo-Json -Compress)"
Write-Host "PUT /users/$($uTemp.id): $(Invoke-RestMethod -Method Put -Uri "$uBase/users/$($uTemp.id)" -ContentType "application/json" -Body '{"nombre":"Temporal Editado"}' | ConvertTo-Json -Compress)"
Write-Host "DELETE /users/$($uTemp.id): $(Invoke-RestMethod -Method Delete -Uri "$uBase/users/$($uTemp.id)" | ConvertTo-Json -Compress)"
Write-Host "GET /users: $(Invoke-RestMethod -Uri "$uBase/users" | ConvertTo-Json -Compress)"

Write-Host "`n=== 3. Probando AUTH API (health, login valido/invalido, registros) ===" -ForegroundColor Cyan
$aBase = $Endpoints["auth-api"]
Write-Host "GET /health: $(Invoke-RestMethod -Uri "$aBase/health" | ConvertTo-Json -Compress)"
Write-Host "POST /login (valido): $(Invoke-RestMethod -Method Post -Uri "$aBase/login" -ContentType "application/json" -Body (@{ usuario = $AuthUsername; password = $AuthPassword } | ConvertTo-Json) | ConvertTo-Json -Compress)"
try {
    Invoke-RestMethod -Method Post -Uri "$aBase/login" -ContentType "application/json" -Body (@{ usuario = $AuthUsername; password = "incorrecta" } | ConvertTo-Json) | Out-Null
} catch {
    Write-Host "POST /login (invalido): 401 esperado"
}
Write-Host "GET /registros: $(Invoke-RestMethod -Uri "$aBase/registros" | ConvertTo-Json -Compress)"

Write-Host "`n=== 4. Probando ORDERS API (CRUD + registro persistente) ===" -ForegroundColor Cyan
$oBase = $Endpoints["orders-api"]
$o1 = Invoke-RestMethod -Method Post -Uri "$oBase/orders" -ContentType "application/json" -Body '{"cliente":"Ana","producto":"Mouse","cantidad":2}'
Write-Host "POST /orders (persistente): $($o1 | ConvertTo-Json -Compress)"
$oTemp = Invoke-RestMethod -Method Post -Uri "$oBase/orders" -ContentType "application/json" -Body '{"cliente":"Temp","producto":"Cable","cantidad":1}'
Write-Host "GET /orders/$($oTemp.id): $(Invoke-RestMethod -Uri "$oBase/orders/$($oTemp.id)" | ConvertTo-Json -Compress)"
Write-Host "PUT /orders/$($oTemp.id): $(Invoke-RestMethod -Method Put -Uri "$oBase/orders/$($oTemp.id)" -ContentType "application/json" -Body '{"estado":"enviado"}' | ConvertTo-Json -Compress)"
Write-Host "DELETE /orders/$($oTemp.id): $(Invoke-RestMethod -Method Delete -Uri "$oBase/orders/$($oTemp.id)" | ConvertTo-Json -Compress)"
Write-Host "GET /orders: $(Invoke-RestMethod -Uri "$oBase/orders" | ConvertTo-Json -Compress)"

Write-Host "`n=== 5. Probando PRODUCTS API (CRUD + registro persistente) ===" -ForegroundColor Cyan
$pBase = $Endpoints["products-api"]
$p1 = Invoke-RestMethod -Method Post -Uri "$pBase/products" -ContentType "application/json" -Body '{"nombre":"Teclado","precio":25.5,"descripcion":"Mecanico","stock":10}'
Write-Host "POST /products (persistente): $($p1 | ConvertTo-Json -Compress)"
$pTemp = Invoke-RestMethod -Method Post -Uri "$pBase/products" -ContentType "application/json" -Body '{"nombre":"Temp","precio":5.0,"descripcion":"Prueba","stock":2}'
Write-Host "GET /products/$($pTemp.id): $(Invoke-RestMethod -Uri "$pBase/products/$($pTemp.id)" | ConvertTo-Json -Compress)"
Write-Host "PUT /products/$($pTemp.id): $(Invoke-RestMethod -Method Put -Uri "$pBase/products/$($pTemp.id)" -ContentType "application/json" -Body '{"stock":8}' | ConvertTo-Json -Compress)"
Write-Host "DELETE /products/$($pTemp.id): $(Invoke-RestMethod -Method Delete -Uri "$pBase/products/$($pTemp.id)" | ConvertTo-Json -Compress)"
Write-Host "GET /products: $(Invoke-RestMethod -Uri "$pBase/products" | ConvertTo-Json -Compress)"

Write-Host "`n=== 6. Verificando items en las 4 tablas DynamoDB ===" -ForegroundColor Cyan
foreach ($svc in $Services) {
    $count = (aws dynamodb scan --table-name $svc.Table --region $Region --select COUNT --query "Count" --output text).Trim()
    Write-Host "  $($svc.Table): $count items" -ForegroundColor Green
}

Write-Host "`n=== 7. Ultimos logs en CloudWatch ===" -ForegroundColor Cyan
foreach ($svc in $Services) {
    Write-Host "--- /ecs/$($svc.Name) ---" -ForegroundColor Yellow
    aws logs tail "/ecs/$($svc.Name)" --since 15m --region $Region
}

Write-Host "`nVerificacion completa." -ForegroundColor Cyan

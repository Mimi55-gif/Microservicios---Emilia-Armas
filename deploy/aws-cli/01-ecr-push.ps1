param(
    [string]$Region = "us-east-1",
    [string]$Tag = "latest"
)

$ErrorActionPreference = "Stop"
$RepoRoot = Resolve-Path (Join-Path $PSScriptRoot "..\..")
$Services = @("users-api", "auth-api", "orders-api", "products-api")

Write-Host "=== 1. Verificando identidad AWS ===" -ForegroundColor Cyan
$AccountId = (aws sts get-caller-identity --region $Region --query Account --output text).Trim()
if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($AccountId)) {
    throw "No se pudo obtener la identidad AWS. Ejecuta 'aws login' o 'aws configure' primero."
}
Write-Host "Cuenta AWS: $AccountId | Region: $Region" -ForegroundColor Green

Write-Host "`n=== 2. Creando repositorios en Amazon ECR ===" -ForegroundColor Cyan
foreach ($Service in $Services) {
    $ErrorActionPreference = "Continue"
    aws ecr describe-repositories --repository-names $Service --region $Region 1>$null 2>$null
    $exists = ($LASTEXITCODE -eq 0)
    $ErrorActionPreference = "Stop"

    if ($exists) {
        Write-Host "Repositorio ECR ya existe: $Service" -ForegroundColor Yellow
    } else {
        aws ecr create-repository `
            --repository-name $Service `
            --image-scanning-configuration scanOnPush=true `
            --region $Region 1>$null
        if ($LASTEXITCODE -ne 0) { throw "Error creando repositorio ECR: $Service" }
        Write-Host "Repositorio ECR creado: $Service" -ForegroundColor Green
    }
}

Write-Host "`n=== 3. Autenticando Docker con Amazon ECR ===" -ForegroundColor Cyan
$Registry = "$AccountId.dkr.ecr.$Region.amazonaws.com"
aws ecr get-login-password --region $Region | docker login --username AWS --password-stdin $Registry
if ($LASTEXITCODE -ne 0) { throw "Error al autenticar Docker con ECR." }

Write-Host "`n=== 4. Construyendo, etiquetando y subiendo imagenes ===" -ForegroundColor Cyan
foreach ($Service in $Services) {
    $ImageUri = "${Registry}/${Service}:${Tag}"
    $ContextDir = Join-Path $RepoRoot $Service
    Write-Host "-> Construyendo $ImageUri desde $ContextDir ..."
    docker build --platform linux/amd64 -t $ImageUri $ContextDir
    if ($LASTEXITCODE -ne 0) { throw "Fallo la construccion de $Service." }

    Write-Host "-> Subiendo $ImageUri ..."
    docker push $ImageUri
    if ($LASTEXITCODE -ne 0) { throw "Fallo la publicacion de $Service." }
    Write-Host "OK: $ImageUri" -ForegroundColor Green
}

Write-Host "`n=== 5. Verificando imagenes publicadas en ECR ===" -ForegroundColor Cyan
foreach ($Service in $Services) {
    $tags = aws ecr describe-images --repository-name $Service --region $Region --query "imageDetails[*].imageTags[]" --output text
    Write-Host "  $Service -> tags: $tags" -ForegroundColor Green
}

Write-Host "`nTodas las imagenes estan publicadas en ECR." -ForegroundColor Cyan

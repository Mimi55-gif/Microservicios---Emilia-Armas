param(
    [Parameter(Mandatory = $true)]
    [string]$Region,

    [string]$Tag = "latest"
)

$ErrorActionPreference = "Stop"
$accountId = aws sts get-caller-identity --region $Region --query Account --output text
if ($LASTEXITCODE -ne 0) {
    throw "No se pudo consultar la identidad AWS. Configura AWS CLI con un perfil o SSO."
}

$registry = "$accountId.dkr.ecr.$Region.amazonaws.com"
aws ecr get-login-password --region $Region | docker login --username AWS --password-stdin $registry
if ($LASTEXITCODE -ne 0) {
    throw "No se pudo autenticar Docker con ECR."
}

$services = @("users-api", "auth-api", "orders-api", "products-api")
foreach ($service in $services) {
    $image = "${registry}/${service}:${Tag}"
    docker build --platform linux/amd64 -t $image ".\$service"
    if ($LASTEXITCODE -ne 0) {
        throw "Falló la construcción de $service."
    }
    docker push $image
    if ($LASTEXITCODE -ne 0) {
        throw "Falló la publicación de $service."
    }
    Write-Host "Imagen publicada: $image"
}

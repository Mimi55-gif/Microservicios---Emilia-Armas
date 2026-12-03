param(
    [string]$Region = "us-east-1",
    [string]$Tag = "latest",
    [string]$ClusterName = "microservices-fargate",
    [string]$AllowedCidr = "0.0.0.0/0",
    [string]$AuthUsername = "admin",
    [string]$AuthPassword = ""
)

$ErrorActionPreference = "Stop"

function Write-Utf8NoBom {
    param([string]$Path, [string]$Content)
    [System.IO.File]::WriteAllText($Path, $Content, [System.Text.UTF8Encoding]::new($false))
}

function Ensure-Success {
    param([string]$Message)
    if ($LASTEXITCODE -ne 0) { throw $Message }
}

if ([string]::IsNullOrWhiteSpace($AuthPassword)) {
    $secPass = Read-Host "Ingresa la contrasena inicial para Auth API (usuario '$AuthUsername', por ejemplo 1234)" -AsSecureString
    $bstr = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($secPass)
    try {
        $AuthPassword = [System.Runtime.InteropServices.Marshal]::PtrToStringAuto($bstr)
    } finally {
        [System.Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)
    }
    if ([string]::IsNullOrWhiteSpace($AuthPassword)) {
        throw "AuthPassword no puede estar vacio."
    }
}

$Services = @(
    @{ Name = "users-api";    Port = 8000; Table = "users_table" }
    @{ Name = "auth-api";     Port = 8001; Table = "auth_table" }
    @{ Name = "orders-api";   Port = 8002; Table = "orders_table" }
    @{ Name = "products-api"; Port = 8003; Table = "products_table" }
)

Write-Host "=== 1. Identidad AWS y red por defecto ===" -ForegroundColor Cyan
$AccountId = (aws sts get-caller-identity --region $Region --query Account --output text).Trim()
Ensure-Success "No se pudo obtener la identidad AWS."
$Registry = "$AccountId.dkr.ecr.$Region.amazonaws.com"

$VpcId = (aws ec2 describe-vpcs --filters "Name=isDefault,Values=true" --region $Region --query "Vpcs[0].VpcId" --output text).Trim()
Ensure-Success "No se pudo consultar la VPC por defecto."
if ([string]::IsNullOrWhiteSpace($VpcId) -or $VpcId -eq "None") {
    throw "No se encontro una VPC por defecto en la region $Region."
}

$SubnetIdsRaw = (aws ec2 describe-subnets --filters "Name=vpc-id,Values=$VpcId" --region $Region --query "Subnets[?MapPublicIpOnLaunch==``true``].SubnetId" --output text).Trim()
if ([string]::IsNullOrWhiteSpace($SubnetIdsRaw)) {
    $SubnetIdsRaw = (aws ec2 describe-subnets --filters "Name=vpc-id,Values=$VpcId" --region $Region --query "Subnets[*].SubnetId" --output text).Trim()
}
$SubnetIds = ($SubnetIdsRaw -split "\s+") | Select-Object -First 2
if ($SubnetIds.Count -lt 1) { throw "No se encontraron subredes en la VPC $VpcId." }
Write-Host "Cuenta: $AccountId | VPC: $VpcId | Subredes: $($SubnetIds -join ', ')" -ForegroundColor Green

Write-Host "`n=== 2. Creando tablas en Amazon DynamoDB ===" -ForegroundColor Cyan
foreach ($svc in $Services) {
    $ErrorActionPreference = "Continue"
    aws dynamodb describe-table --table-name $svc.Table --region $Region 1>$null 2>$null
    $exists = ($LASTEXITCODE -eq 0)
    $ErrorActionPreference = "Stop"

    if ($exists) {
        Write-Host "Tabla DynamoDB ya existe: $($svc.Table)" -ForegroundColor Yellow
    } else {
        aws dynamodb create-table `
            --table-name $svc.Table `
            --attribute-definitions AttributeName=id,AttributeType=N `
            --key-schema AttributeName=id,KeyType=HASH `
            --billing-mode PAY_PER_REQUEST `
            --region $Region 1>$null
        Ensure-Success "Error creando tabla DynamoDB $($svc.Table)."
        Write-Host "Tabla DynamoDB creada: $($svc.Table)" -ForegroundColor Green
    }
}
foreach ($svc in $Services) {
    aws dynamodb wait table-exists --table-name $svc.Table --region $Region
}

Write-Host "`n=== 3. Guardando credenciales de Auth API en SSM Parameter Store (gratis) ===" -ForegroundColor Cyan
$SsmUserName = "/microservices/auth/username"
$SsmPassName = "/microservices/auth/password"
aws ssm put-parameter --name $SsmUserName --type SecureString --value $AuthUsername --overwrite --region $Region 1>$null
Ensure-Success "Error creando parametro SSM $SsmUserName."
aws ssm put-parameter --name $SsmPassName --type SecureString --value $AuthPassword --overwrite --region $Region 1>$null
Ensure-Success "Error creando parametro SSM $SsmPassName."
$SsmUserArn = "arn:aws:ssm:${Region}:${AccountId}:parameter${SsmUserName}"
$SsmPassArn = "arn:aws:ssm:${Region}:${AccountId}:parameter${SsmPassName}"
Write-Host "Parametros SSM configurados para Auth API." -ForegroundColor Green

Write-Host "`n=== 4. Creando roles IAM (Execution Role + 1 Task Role por microservicio) ===" -ForegroundColor Cyan
$TempDir = Join-Path $env:TEMP "microservices-aws-deploy"
New-Item -ItemType Directory -Force -Path $TempDir | Out-Null

$TrustPolicyFile = Join-Path $TempDir "ecs-trust-policy.json"
$TrustPolicyJson = @'
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Principal": { "Service": "ecs-tasks.amazonaws.com" },
      "Action": "sts:AssumeRole"
    }
  ]
}
'@
Write-Utf8NoBom -Path $TrustPolicyFile -Content $TrustPolicyJson

$ExecRoleName = "microservices-ecs-execution"
$ErrorActionPreference = "Continue"
aws iam get-role --role-name $ExecRoleName 1>$null 2>$null
$execExists = ($LASTEXITCODE -eq 0)
$ErrorActionPreference = "Stop"
if (-not $execExists) {
    aws iam create-role --role-name $ExecRoleName --assume-role-policy-document "file://$TrustPolicyFile" 1>$null
    Ensure-Success "Error creando rol $ExecRoleName."
}
aws iam attach-role-policy --role-name $ExecRoleName --policy-arn "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
Ensure-Success "Error adjuntando AmazonECSTaskExecutionRolePolicy."

$SsmPolicyFile = Join-Path $TempDir "ssm-read-policy.json"
$SsmPolicyJson = @"
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Action": ["ssm:GetParameters", "ssm:GetParameter"],
      "Resource": ["$SsmUserArn", "$SsmPassArn"]
    },
    {
      "Effect": "Allow",
      "Action": ["kms:Decrypt"],
      "Resource": "arn:aws:kms:${Region}:${AccountId}:key/*"
    }
  ]
}
"@
Write-Utf8NoBom -Path $SsmPolicyFile -Content $SsmPolicyJson
aws iam put-role-policy --role-name $ExecRoleName --policy-name "microservices-auth-ssm-read" --policy-document "file://$SsmPolicyFile"
Ensure-Success "Error configurando politica SSM en $ExecRoleName."
$ExecRoleArn = (aws iam get-role --role-name $ExecRoleName --query "Role.Arn" --output text).Trim()
Write-Host "Execution Role listo: $ExecRoleArn" -ForegroundColor Green

$TaskRoleArns = @{}
foreach ($svc in $Services) {
    $RoleName = "microservices-$($svc.Name)-task"
    $ErrorActionPreference = "Continue"
    aws iam get-role --role-name $RoleName 1>$null 2>$null
    $roleExists = ($LASTEXITCODE -eq 0)
    $ErrorActionPreference = "Stop"
    if (-not $roleExists) {
        aws iam create-role --role-name $RoleName --assume-role-policy-document "file://$TrustPolicyFile" 1>$null
        Ensure-Success "Error creando rol $RoleName."
    }

    $TableArn = "arn:aws:dynamodb:${Region}:${AccountId}:table/$($svc.Table)"
    $DynamoPolicyFile = Join-Path $TempDir "dynamo-$($svc.Name).json"
    $DynamoPolicyJson = @"
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Action": [
        "dynamodb:GetItem",
        "dynamodb:PutItem",
        "dynamodb:UpdateItem",
        "dynamodb:DeleteItem",
        "dynamodb:Scan"
      ],
      "Resource": "$TableArn"
    }
  ]
}
"@
    Write-Utf8NoBom -Path $DynamoPolicyFile -Content $DynamoPolicyJson
    aws iam put-role-policy --role-name $RoleName --policy-name "dynamodb-$($svc.Name)-only" --policy-document "file://$DynamoPolicyFile"
    Ensure-Success "Error asignando politica DynamoDB a $RoleName."

    $TaskRoleArns[$svc.Name] = (aws iam get-role --role-name $RoleName --query "Role.Arn" --output text).Trim()
    Write-Host "Task Role listo ($($svc.Name) -> solo $($svc.Table))" -ForegroundColor Green
}

Write-Host "Esperando 10s para propagacion de roles IAM..." -ForegroundColor Yellow
Start-Sleep -Seconds 10

Write-Host "`n=== 5. Creando grupos de logs en CloudWatch ===" -ForegroundColor Cyan
foreach ($svc in $Services) {
    $LogGroup = "/ecs/$($svc.Name)"
    $ErrorActionPreference = "Continue"
    aws logs create-log-group --log-group-name $LogGroup --region $Region 2>$null
    $ErrorActionPreference = "Stop"
    aws logs put-retention-policy --log-group-name $LogGroup --retention-in-days 7 --region $Region
    Write-Host "Log group listo: $LogGroup" -ForegroundColor Green
}

Write-Host "`n=== 6. Creando grupos de seguridad (1 por microservicio) ===" -ForegroundColor Cyan
$SecurityGroupIds = @{}
foreach ($svc in $Services) {
    $SgName = "microservices-$($svc.Name)-sg"
    $SgId = (aws ec2 describe-security-groups `
        --filters "Name=vpc-id,Values=$VpcId" "Name=group-name,Values=$SgName" `
        --region $Region --query "SecurityGroups[0].GroupId" --output text).Trim()

    if ([string]::IsNullOrWhiteSpace($SgId) -or $SgId -eq "None") {
        $SgId = (aws ec2 create-security-group `
            --group-name $SgName `
            --description "Acceso publico para $($svc.Name) puerto $($svc.Port)" `
            --vpc-id $VpcId `
            --region $Region --query "GroupId" --output text).Trim()
        Ensure-Success "Error creando security group $SgName."
    }

    $ErrorActionPreference = "Continue"
    aws ec2 authorize-security-group-ingress `
        --group-id $SgId `
        --protocol tcp `
        --port $svc.Port `
        --cidr $AllowedCidr `
        --region $Region 1>$null 2>$null
    $ErrorActionPreference = "Stop"

    $SecurityGroupIds[$svc.Name] = $SgId
    Write-Host "Security Group listo: $SgName ($SgId) -> TCP/$($svc.Port)" -ForegroundColor Green
}

Write-Host "`n=== 7. Creando cluster ECS y verificando Service-Linked Role ===" -ForegroundColor Cyan
$ErrorActionPreference = "Continue"
aws iam create-service-linked-role --aws-service-name ecs.amazonaws.com 1>$null 2>$null
$ErrorActionPreference = "Stop"

$ClusterStatus = (aws ecs describe-clusters --clusters $ClusterName --region $Region --query "clusters[0].status" --output text).Trim()
if ($ClusterStatus -ne "ACTIVE") {
    aws ecs create-cluster --cluster-name $ClusterName --region $Region 1>$null
    Ensure-Success "Error creando cluster ECS $ClusterName."
}
Write-Host "Cluster ECS activo: $ClusterName" -ForegroundColor Green

Write-Host "`n=== 8. Registrando definiciones de tarea y creando servicios Fargate ===" -ForegroundColor Cyan
$SubnetsJoined = $SubnetIds -join ","
foreach ($svc in $Services) {
    $ContainerDef = @{
        name         = $svc.Name
        image        = "${Registry}/$($svc.Name):${Tag}"
        essential    = $true
        portMappings = @(
            @{
                containerPort = $svc.Port
                hostPort      = $svc.Port
                protocol      = "tcp"
            }
        )
        environment  = @(
            @{ name = "DB_MODE";        value = "dynamodb" }
            @{ name = "DYNAMODB_TABLE"; value = $svc.Table }
            @{ name = "AWS_REGION";     value = $Region }
        )
        logConfiguration = @{
            logDriver = "awslogs"
            options   = @{
                "awslogs-group"         = "/ecs/$($svc.Name)"
                "awslogs-region"        = $Region
                "awslogs-stream-prefix" = "ecs"
            }
        }
    }

    if ($svc.Name -eq "auth-api") {
        $ContainerDef["secrets"] = @(
            @{ name = "AUTH_USERNAME"; valueFrom = $SsmUserArn }
            @{ name = "AUTH_PASSWORD"; valueFrom = $SsmPassArn }
        )
    }

    $TaskDefObj = @{
        family                  = $svc.Name
        networkMode             = "awsvpc"
        requiresCompatibilities = @("FARGATE")
        cpu                     = "256"
        memory                  = "512"
        executionRoleArn        = $ExecRoleArn
        taskRoleArn             = $TaskRoleArns[$svc.Name]
        containerDefinitions    = @($ContainerDef)
    }

    $TaskDefFile = Join-Path $TempDir "taskdef-$($svc.Name).json"
    Write-Utf8NoBom -Path $TaskDefFile -Content ($TaskDefObj | ConvertTo-Json -Depth 10)

    $TaskDefArn = (aws ecs register-task-definition --cli-input-json "file://$TaskDefFile" --region $Region --query "taskDefinition.taskDefinitionArn" --output text).Trim()
    Ensure-Success "Error registrando definicion de tarea para $($svc.Name)."
    Write-Host "Task Definition registrada: $TaskDefArn" -ForegroundColor Green

    $NetConfig = "awsvpcConfiguration={subnets=[$SubnetsJoined],securityGroups=[$($SecurityGroupIds[$svc.Name])],assignPublicIp=ENABLED}"
    $ServiceStatus = (aws ecs describe-services --cluster $ClusterName --services $svc.Name --region $Region --query "services[0].status" --output text).Trim()
    if ($ServiceStatus -eq "ACTIVE") {
        aws ecs update-service `
            --cluster $ClusterName `
            --service $svc.Name `
            --task-definition $TaskDefArn `
            --desired-count 1 `
            --network-configuration $NetConfig `
            --force-new-deployment `
            --region $Region 1>$null
        Ensure-Success "Error actualizando servicio ECS $($svc.Name)."
        Write-Host "Servicio ECS actualizado: $($svc.Name)" -ForegroundColor Yellow
    } else {
        aws ecs create-service `
            --cluster $ClusterName `
            --service-name $svc.Name `
            --task-definition $TaskDefArn `
            --desired-count 1 `
            --launch-type FARGATE `
            --network-configuration $NetConfig `
            --region $Region 1>$null
        Ensure-Success "Error creando servicio ECS $($svc.Name)."
        Write-Host "Servicio ECS creado: $($svc.Name)" -ForegroundColor Green
    }
}

Write-Host "`n=== 9. Esperando a que los 4 servicios Fargate esten estables ===" -ForegroundColor Cyan
aws ecs wait services-stable --cluster $ClusterName --services users-api auth-api orders-api products-api --region $Region
Ensure-Success "Algun servicio no logro estabilizarse. Revisa CloudWatch Logs."

Write-Host "`n=== 10. Endpoints publicos desplegados ===" -ForegroundColor Cyan
foreach ($svc in $Services) {
    $TaskArn = (aws ecs list-tasks --cluster $ClusterName --service-name $svc.Name --desired-status RUNNING --region $Region --query "taskArns[0]" --output text).Trim()
    $EniId = (aws ecs describe-tasks --cluster $ClusterName --tasks $TaskArn --region $Region --query "tasks[0].attachments[0].details[?name=='networkInterfaceId'].value" --output text).Trim()
    $PublicIp = (aws ec2 describe-network-interfaces --network-interface-ids $EniId --region $Region --query "NetworkInterfaces[0].Association.PublicIp" --output text).Trim()
    Write-Host ("  {0,-14} -> http://{1}:{2}  (tabla: {3})" -f $svc.Name, $PublicIp, $svc.Port, $svc.Table) -ForegroundColor Green
}

param(
    [string]$Region = "us-east-1",
    [string]$ClusterName = "microservices-fargate"
)

$ErrorActionPreference = "Continue"

$Services = @(
    @{ Name = "users-api";    Table = "users_table" }
    @{ Name = "auth-api";     Table = "auth_table" }
    @{ Name = "orders-api";   Table = "orders_table" }
    @{ Name = "products-api"; Table = "products_table" }
)

Write-Host "=== 1. Eliminando servicios ECS ===" -ForegroundColor Cyan
foreach ($svc in $Services) {
    aws ecs update-service --cluster $ClusterName --service $svc.Name --desired-count 0 --region $Region 1>$null 2>$null
    aws ecs delete-service --cluster $ClusterName --service $svc.Name --force --region $Region 1>$null 2>$null
    Write-Host "Servicio eliminado: $($svc.Name)"
}

Write-Host "Esperando a que los servicios se eliminen..." -ForegroundColor Yellow
Start-Sleep -Seconds 20

Write-Host "`n=== 2. Eliminando cluster ECS ===" -ForegroundColor Cyan
aws ecs delete-cluster --cluster $ClusterName --region $Region 1>$null 2>$null
Write-Host "Cluster eliminado: $ClusterName"

Write-Host "`n=== 3. Desregistrando definiciones de tarea ===" -ForegroundColor Cyan
foreach ($svc in $Services) {
    $arns = aws ecs list-task-definitions --family-prefix $svc.Name --region $Region --query "taskDefinitionArns[]" --output text
    if (-not [string]::IsNullOrWhiteSpace($arns)) {
        foreach ($arn in ($arns -split "\s+")) {
            aws ecs deregister-task-definition --task-definition $arn --region $Region 1>$null 2>$null
        }
    }
}

Write-Host "`n=== 4. Eliminando grupos de seguridad ===" -ForegroundColor Cyan
$VpcId = (aws ec2 describe-vpcs --filters "Name=isDefault,Values=true" --region $Region --query "Vpcs[0].VpcId" --output text).Trim()
foreach ($svc in $Services) {
    $SgName = "microservices-$($svc.Name)-sg"
    $SgId = (aws ec2 describe-security-groups --filters "Name=vpc-id,Values=$VpcId" "Name=group-name,Values=$SgName" --region $Region --query "SecurityGroups[0].GroupId" --output text 2>$null).Trim()
    if (-not [string]::IsNullOrWhiteSpace($SgId) -and $SgId -ne "None") {
        aws ec2 delete-security-group --group-id $SgId --region $Region 1>$null 2>$null
        Write-Host "Security Group eliminado: $SgName ($SgId)"
    }
}

Write-Host "`n=== 5. Eliminando tablas DynamoDB ===" -ForegroundColor Cyan
foreach ($svc in $Services) {
    aws dynamodb delete-table --table-name $svc.Table --region $Region 1>$null 2>$null
    Write-Host "Tabla DynamoDB eliminada: $($svc.Table)"
}

Write-Host "`n=== 6. Eliminando parametros SSM ===" -ForegroundColor Cyan
aws ssm delete-parameters --names "/microservices/auth/username" "/microservices/auth/password" --region $Region 1>$null 2>$null

Write-Host "`n=== 7. Eliminando repositorios ECR ===" -ForegroundColor Cyan
foreach ($svc in $Services) {
    aws ecr delete-repository --repository-name $svc.Name --force --region $Region 1>$null 2>$null
    Write-Host "Repositorio ECR eliminado: $($svc.Name)"
}

Write-Host "`n=== 8. Eliminando grupos de logs CloudWatch ===" -ForegroundColor Cyan
foreach ($svc in $Services) {
    aws logs delete-log-group --log-group-name "/ecs/$($svc.Name)" --region $Region 1>$null 2>$null
    Write-Host "Log group eliminado: /ecs/$($svc.Name)"
}

Write-Host "`n=== 9. Eliminando roles IAM ===" -ForegroundColor Cyan
$ExecRoleName = "microservices-ecs-execution"
aws iam delete-role-policy --role-name $ExecRoleName --policy-name "microservices-auth-ssm-read" 1>$null 2>$null
aws iam detach-role-policy --role-name $ExecRoleName --policy-arn "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy" 1>$null 2>$null
aws iam delete-role --role-name $ExecRoleName 1>$null 2>$null

foreach ($svc in $Services) {
    $RoleName = "microservices-$($svc.Name)-task"
    aws iam delete-role-policy --role-name $RoleName --policy-name "dynamodb-$($svc.Name)-only" 1>$null 2>$null
    aws iam delete-role --role-name $RoleName 1>$null 2>$null
    Write-Host "Rol IAM eliminado: $RoleName"
}

Write-Host "`nLimpieza finalizada. Verifica en la consola de AWS que no queden recursos activos." -ForegroundColor Green

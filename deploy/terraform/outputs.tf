output "cluster_name" {
  value = aws_ecs_cluster.services.name
}

output "api_ports" {
  value       = { for name, service in local.services : name => service.port }
  description = "Each API is exposed on its mapped port at the current Fargate task public IP."
}

output "ecr_repository_urls" {
  value = { for name, repo in aws_ecr_repository.service : name => repo.repository_url }
}

output "aws_region" {
  description = "AWS region used for the stack."
  value       = var.aws_region
}

output "cluster_name" {
  description = "EKS cluster name."
  value       = module.eks.cluster_name
}

output "cluster_endpoint" {
  description = "EKS cluster endpoint."
  value       = module.eks.cluster_endpoint
}

output "service_a_repository_url" {
  description = "ECR repository URL for service-a."
  value       = aws_ecr_repository.service_a.repository_url
}

output "service_b_repository_url" {
  description = "ECR repository URL for service-b."
  value       = aws_ecr_repository.service_b.repository_url
}

output "ddb_table_name" {
  description = "DynamoDB table used by service-b."
  value       = aws_dynamodb_table.requests.name
}

output "service_b_irsa_role_arn" {
  description = "IRSA role ARN to annotate the service-b service account."
  value       = module.service_b_irsa.iam_role_arn
}

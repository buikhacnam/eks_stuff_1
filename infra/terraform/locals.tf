locals {
  name = "k8s_one"

  azs = [
    "${var.aws_region}a",
    "${var.aws_region}b",
  ]

  tags = {
    Project     = local.name
    ManagedBy   = "terraform"
    Environment = "demo"
  }
}

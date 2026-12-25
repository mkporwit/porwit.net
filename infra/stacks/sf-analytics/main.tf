terraform {
  required_version = ">= 1.6"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }

  backend "s3" {
    bucket         = "jobtracker-tfstate-569397624996"
    key            = "sf-analytics/terraform.tfstate"
    region         = "us-west-2"
    dynamodb_table = "jobtracker-tflock"
    encrypt        = true
  }
}

provider "aws" {
  region              = local.region
  allowed_account_ids = [var.account_id]
}

locals {
  region = "us-west-2"
  name   = "sf-analytics-pilot"

  # Set on every taggable resource, not through default_tags, so that mocked tests can see them.
  tags = {
    Pilot     = "sf-analytics"
    ManagedBy = "opentofu"
  }

  manifest = jsondecode(file("${path.module}/contract/manifest.json"))

  # Everything about a stream derives from this selection, so metrics-only mode holds no trace of lineage.
  streams = { for name, stream in local.manifest.streams : name => stream if name != "lineage-v1" || var.enable_lineage }

  # Object keys of this writer, and of this project as an analyst may read them. Never receipts for the analyst.
  writer_keys = concat(
    [for s in local.streams : "${s.prefix}/${var.project_id}/${var.writer_id}/*"],
    ["receipts/v1/${var.project_id}/${var.writer_id}/*"],
  )
  analyst_keys = [for s in local.streams : "${s.prefix}/${var.project_id}/*"]
}

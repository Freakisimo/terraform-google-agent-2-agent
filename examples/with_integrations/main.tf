provider "google" {
  project = var.project_id
  region  = var.region
}

variable "project_id" {
  type        = string
  description = "Your Google Cloud Project ID."
}

variable "region" {
  type        = string
  default     = "us-central1"
  description = "GCP region."
}

variable "mcp_github_token" {
  type        = string
  sensitive   = true
  description = "Optional authentication token for the external GitHub MCP server."
  default     = "replace-with-real-token"
}

module "a2a_with_integrations" {
  source = "../../"

  project_id = var.project_id
  region     = var.region
  prefix     = "enterprise-a2a"

  # Module-level integration definitions
  integrations = {
    vertex_ai = {
      enabled  = true
      location = var.region
    }

    mcp_servers = {
      "github-tools" = {
        url               = "https://mcp-github.example.com/mcp"
        transport         = "streamable_http"
        auth_secret_value = var.mcp_github_token
      }
      "internal-crm-mcp" = {
        url       = "https://internal-crm-mcp-123456.us-central1.run.app/mcp"
        transport = "sse"
        cloud_run_service = {
          name     = "internal-crm-mcp"
          location = var.region
        }
      }
    }

    external_a2a_agents = {
      "billing-partner" = {
        url             = "https://billing-agent.partner.example.com"
        agent_card_path = "/.well-known/agent-card.json"
      }
    }

    artifacts_storage = {
      enabled        = true
      create_bucket  = true
      retention_days = 30
    }

    firestore = {
      enabled = true
    }

    observability = {
      enabled = true
    }

    application_integration = {
      enabled = true
    }
  }

  # Agents with least-privilege opt-in integrations
  agents = {
    "orchestrator" = {
      image                    = "us-central1-docker.pkg.dev/${var.project_id}/enterprise-a2a-a2a-agents/orchestrator:latest"
      role_description         = "Main orchestrator agent delegating tasks to internal and external A2A agents"
      allow_unauthenticated    = true
      target_agent_invocations = ["analyst"]
      a2a_extensions = [
        "https://a2a-protocol.org/extensions/traceability/v1"
      ]
      integrations = {
        vertex_ai           = true
        firestore           = true
        observability       = true
        external_a2a_agents = ["billing-partner"]
      }
    }

    "analyst" = {
      image                 = "us-central1-docker.pkg.dev/${var.project_id}/enterprise-a2a-a2a-agents/analyst:latest"
      role_description      = "Specialist analyst agent connected to MCP tools, BigQuery, and Artifact Storage"
      allow_unauthenticated = false
      ingress               = "INGRESS_TRAFFIC_INTERNAL_ONLY"
      cpu                   = "2"
      memory                = "2Gi"
      concurrency           = 40
      integrations = {
        vertex_ai               = true
        mcp_servers             = ["github-tools", "internal-crm-mcp"]
        artifacts_storage       = true
        observability           = true
        application_integration = true
        extra_iam_roles = [
          "roles/bigquery.dataViewer",
          "roles/bigquery.jobUser"
        ]
      }
    }
  }
}

output "agent_urls" {
  description = "Cloud Run URLs for deployed A2A agents."
  value       = module.a2a_with_integrations.agent_urls
}

output "agent_card_urls" {
  description = "A2A Agent Card discovery URLs."
  value       = module.a2a_with_integrations.agent_card_urls
}

output "artifacts_bucket" {
  description = "GCS bucket created for A2A task artifacts."
  value       = module.a2a_with_integrations.artifacts_bucket_name
}

output "configured_mcp_servers" {
  description = "Configured MCP servers."
  value       = module.a2a_with_integrations.configured_mcp_servers
}

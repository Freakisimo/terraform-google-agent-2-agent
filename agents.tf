# Project metadata used to build deterministic Cloud Run v2 service URLs without resource cycles
data "google_project" "current" {
  project_id = var.project_id
}

# Dedicated Service Account per A2A Agent
resource "google_service_account" "agent_sa" {
  for_each = var.agents

  project      = var.project_id
  account_id   = "${var.prefix}-${each.key}-sa"
  display_name = "Service Account for A2A Agent: ${each.key}"
}

# Flatten Inter-Agent Invocation Matrix for IAM Bindings
locals {
  agent_invocation_pairs = flatten([
    for source_name, source_agent in var.agents : [
      for target_name in source_agent.target_agent_invocations : {
        source_agent = source_name
        target_agent = target_name
        key          = "${source_name}-invokes-${target_name}"
      }
      if contains(keys(var.agents), target_name)
    ]
  ])
  agent_invocation_map = {
    for pair in local.agent_invocation_pairs : pair.key => pair
  }
}

# Cloud Run v2 Services per Agent
resource "google_cloud_run_v2_service" "agent_service" {
  for_each = var.agents

  project  = var.project_id
  location = var.region
  name     = "${var.prefix}-${each.key}"
  ingress  = each.value.ingress

  template {
    service_account                  = google_service_account.agent_sa[each.key].email
    max_instance_request_concurrency = each.value.concurrency

    scaling {
      min_instance_count = each.value.min_instances
      max_instance_count = each.value.max_instances
    }

    containers {
      image = each.value.image

      ports {
        container_port = each.value.port
      }

      resources {
        limits = {
          cpu    = each.value.cpu
          memory = each.value.memory
        }
      }

      # Standard A2A protocol environment variables
      env {
        name  = "A2A_AGENT_NAME"
        value = each.key
      }

      env {
        name  = "A2A_ROLE_DESCRIPTION"
        value = each.value.role_description
      }

      env {
        name  = "A2A_WELL_KNOWN_URI"
        value = each.value.agent_card_path
      }

      # Optional A2A protocol extension URIs
      dynamic "env" {
        for_each = length(each.value.a2a_extensions) > 0 ? [1] : []
        content {
          name  = "A2A_EXTENSIONS"
          value = join(",", each.value.a2a_extensions)
        }
      }

      # Custom user environment variables
      dynamic "env" {
        for_each = each.value.env_vars
        content {
          name  = env.key
          value = env.value
        }
      }

      # Dynamic injection of downstream target agent deterministic URLs (avoids self-referential cycle)
      dynamic "env" {
        for_each = toset([
          for target in each.value.target_agent_invocations : target
          if contains(keys(var.agents), target)
        ])
        content {
          name  = "A2A_TARGET_${upper(replace(env.value, "-", "_"))}_URL"
          value = "https://${var.prefix}-${env.value}-${data.google_project.current.number}.${var.region}.run.app"
        }
      }

      dynamic "env" {
        for_each = toset([
          for target in each.value.target_agent_invocations : target
          if contains(keys(var.agents), target)
        ])
        content {
          name  = "A2A_TARGET_${upper(replace(env.value, "-", "_"))}_CARD_URL"
          value = "https://${var.prefix}-${env.value}-${data.google_project.current.number}.${var.region}.run.app${var.agents[env.value].agent_card_path}"
        }
      }

      # Shared GCP Project env var when GCP integrations are enabled (avoid duplicate if already in env_vars)
      dynamic "env" {
        for_each = (
          (
            each.value.integrations.vertex_ai ||
            each.value.integrations.firestore ||
            each.value.integrations.observability ||
            each.value.integrations.application_integration
          ) && !contains(keys(each.value.env_vars), "GOOGLE_CLOUD_PROJECT")
        ) ? [1] : []
        content {
          name  = "GOOGLE_CLOUD_PROJECT"
          value = var.project_id
        }
      }

      # Vertex AI / Gemini / ADK integration environment variables
      dynamic "env" {
        for_each = each.value.integrations.vertex_ai ? [1] : []
        content {
          name  = "GOOGLE_CLOUD_LOCATION"
          value = local.vertex_ai_location
        }
      }

      dynamic "env" {
        for_each = each.value.integrations.vertex_ai ? [1] : []
        content {
          name  = "GOOGLE_GENAI_USE_VERTEXAI"
          value = "true"
        }
      }

      # MCP Server integration environment variables
      dynamic "env" {
        for_each = {
          for mcp_name in each.value.integrations.mcp_servers :
          mcp_name => var.integrations.mcp_servers[mcp_name]
          if contains(keys(var.integrations.mcp_servers), mcp_name)
        }
        content {
          name  = "A2A_MCP_${upper(replace(env.key, "-", "_"))}_URL"
          value = env.value.url
        }
      }

      dynamic "env" {
        for_each = {
          for mcp_name in each.value.integrations.mcp_servers :
          mcp_name => var.integrations.mcp_servers[mcp_name]
          if contains(keys(var.integrations.mcp_servers), mcp_name)
        }
        content {
          name  = "A2A_MCP_${upper(replace(env.key, "-", "_"))}_TRANSPORT"
          value = env.value.transport
        }
      }

      dynamic "env" {
        for_each = {
          for mcp_name in each.value.integrations.mcp_servers :
          mcp_name => var.integrations.mcp_servers[mcp_name]
          if contains(keys(var.integrations.mcp_servers), mcp_name) && var.integrations.mcp_servers[mcp_name].auth_secret_value != null
        }
        content {
          name = "A2A_MCP_${upper(replace(env.key, "-", "_"))}_AUTH_TOKEN"
          value_source {
            secret_key_ref {
              secret  = google_secret_manager_secret.mcp_auth_secrets[env.key].secret_id
              version = "latest"
            }
          }
        }
      }

      # External A2A Agent integration environment variables
      dynamic "env" {
        for_each = {
          for ext_name in each.value.integrations.external_a2a_agents :
          ext_name => var.integrations.external_a2a_agents[ext_name]
          if contains(keys(var.integrations.external_a2a_agents), ext_name)
        }
        content {
          name  = "A2A_EXTERNAL_${upper(replace(env.key, "-", "_"))}_URL"
          value = env.value.url
        }
      }

      dynamic "env" {
        for_each = {
          for ext_name in each.value.integrations.external_a2a_agents :
          ext_name => var.integrations.external_a2a_agents[ext_name]
          if contains(keys(var.integrations.external_a2a_agents), ext_name)
        }
        content {
          name  = "A2A_EXTERNAL_${upper(replace(env.key, "-", "_"))}_CARD_URL"
          value = "${trimsuffix(env.value.url, "/")}${env.value.agent_card_path}"
        }
      }

      dynamic "env" {
        for_each = {
          for ext_name in each.value.integrations.external_a2a_agents :
          ext_name => var.integrations.external_a2a_agents[ext_name]
          if contains(keys(var.integrations.external_a2a_agents), ext_name) && var.integrations.external_a2a_agents[ext_name].auth_secret_value != null
        }
        content {
          name = "A2A_EXTERNAL_${upper(replace(env.key, "-", "_"))}_AUTH_TOKEN"
          value_source {
            secret_key_ref {
              secret  = google_secret_manager_secret.external_a2a_auth_secrets[env.key].secret_id
              version = "latest"
            }
          }
        }
      }

      # Cloud Storage Artifacts Bucket integration
      dynamic "env" {
        for_each = each.value.integrations.artifacts_storage && local.artifacts_bucket_name != null ? [1] : []
        content {
          name  = "A2A_ARTIFACTS_BUCKET"
          value = local.artifacts_bucket_name
        }
      }

      # Firestore state/memory integration
      dynamic "env" {
        for_each = each.value.integrations.firestore ? [1] : []
        content {
          name  = "A2A_FIRESTORE_ENABLED"
          value = "true"
        }
      }

      # Observability (Cloud Trace / OpenTelemetry) integration
      dynamic "env" {
        for_each = each.value.integrations.observability ? [1] : []
        content {
          name  = "A2A_OBSERVABILITY_ENABLED"
          value = "true"
        }
      }

      dynamic "env" {
        for_each = each.value.integrations.observability ? [1] : []
        content {
          name  = "OTEL_SERVICE_NAME"
          value = "${var.prefix}-${each.key}"
        }
      }

      # Google Cloud Application Integration
      dynamic "env" {
        for_each = each.value.integrations.application_integration ? [1] : []
        content {
          name  = "A2A_APP_INTEGRATION_ENABLED"
          value = "true"
        }
      }

      # Injection of configuration script secret (if provided)
      dynamic "env" {
        for_each = each.value.config_script != null ? [1] : []
        content {
          name = "A2A_CONFIG_SCRIPT"
          value_source {
            secret_key_ref {
              secret  = google_secret_manager_secret.config_scripts[each.key].secret_id
              version = "latest"
            }
          }
        }
      }

      # Injection of additional key-value secrets
      dynamic "env" {
        for_each = each.value.secrets
        content {
          name = env.key
          value_source {
            secret_key_ref {
              secret  = google_secret_manager_secret.agent_kv_secrets["${each.key}-${env.key}"].secret_id
              version = "latest"
            }
          }
        }
      }
    }
  }

  labels = merge(var.labels, {
    agent = each.key
  })

  depends_on = [
    google_project_service.required_services,
    google_project_service.integration_services,
    google_secret_manager_secret_iam_member.agent_config_access,
    google_secret_manager_secret_iam_member.agent_kv_secret_access,
    google_secret_manager_secret_iam_member.agent_mcp_secret_access,
    google_secret_manager_secret_iam_member.agent_external_a2a_secret_access
  ]
}

# IAM Invocation Permissions: Unauthenticated Public Invocation (if allow_unauthenticated = true)
resource "google_cloud_run_v2_service_iam_member" "public_invoker" {
  for_each = {
    for k, v in var.agents : k => v
    if v.allow_unauthenticated
  }

  project  = var.project_id
  location = var.region
  name     = google_cloud_run_v2_service.agent_service[each.key].name
  role     = "roles/run.invoker"
  member   = "allUsers"
}

# IAM Invocation Permissions: Authenticated Inter-Agent Invocation (based on `target_agent_invocations`)
resource "google_cloud_run_v2_service_iam_member" "inter_agent_invoker" {
  for_each = local.agent_invocation_map

  project  = var.project_id
  location = var.region
  name     = google_cloud_run_v2_service.agent_service[each.value.target_agent].name
  role     = "roles/run.invoker"
  member   = "serviceAccount:${google_service_account.agent_sa[each.value.source_agent].email}"
}

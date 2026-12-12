# Integration Locals & Conditional Service Activation
locals {
  any_agent_vertex_ai       = anytrue([for _, a in var.agents : a.integrations.vertex_ai])
  any_agent_firestore       = anytrue([for _, a in var.agents : a.integrations.firestore])
  any_agent_observability   = anytrue([for _, a in var.agents : a.integrations.observability])
  any_agent_app_integration = anytrue([for _, a in var.agents : a.integrations.application_integration])
  any_agent_artifacts       = anytrue([for _, a in var.agents : a.integrations.artifacts_storage])

  enable_vertex_ai_api       = var.integrations.vertex_ai.enabled || local.any_agent_vertex_ai
  enable_firestore_api       = var.integrations.firestore.enabled || local.any_agent_firestore
  enable_observability_apis  = var.integrations.observability.enabled || local.any_agent_observability
  enable_app_integration_api = var.integrations.application_integration.enabled || local.any_agent_app_integration
  enable_artifacts_storage   = var.integrations.artifacts_storage.enabled || local.any_agent_artifacts

  vertex_ai_location = coalesce(var.integrations.vertex_ai.location, var.region)

  artifacts_bucket_name = local.enable_artifacts_storage ? (
    var.integrations.artifacts_storage.bucket_name != null
    ? var.integrations.artifacts_storage.bucket_name
    : "${var.project_id}-${var.prefix}-a2a-artifacts"
  ) : null

  integration_apis = toset(concat(
    local.enable_vertex_ai_api ? ["aiplatform.googleapis.com"] : [],
    local.enable_firestore_api ? ["firestore.googleapis.com"] : [],
    local.enable_artifacts_storage ? ["storage.googleapis.com"] : [],
    local.enable_observability_apis ? ["cloudtrace.googleapis.com", "monitoring.googleapis.com", "logging.googleapis.com"] : [],
    local.enable_app_integration_api ? ["integrations.googleapis.com"] : []
  ))

  # Agent <-> MCP Server bindings
  agent_mcp_pairs = flatten([
    for agent_name, agent in var.agents : [
      for mcp_name in agent.integrations.mcp_servers : {
        agent_name = agent_name
        mcp_name   = mcp_name
        server     = var.integrations.mcp_servers[mcp_name]
        key        = "${agent_name}-mcp-${mcp_name}"
      }
      if contains(keys(var.integrations.mcp_servers), mcp_name)
    ]
  ])

  agent_mcp_secret_access_map = {
    for pair in local.agent_mcp_pairs : pair.key => pair
    if pair.server.auth_secret_value != null
  }

  agent_mcp_cloud_run_invoker_map = {
    for pair in local.agent_mcp_pairs : pair.key => pair
    if pair.server.cloud_run_service != null
  }

  # Agent <-> External A2A Agent bindings
  agent_external_a2a_pairs = flatten([
    for agent_name, agent in var.agents : [
      for ext_name in agent.integrations.external_a2a_agents : {
        agent_name = agent_name
        ext_name   = ext_name
        external   = var.integrations.external_a2a_agents[ext_name]
        key        = "${agent_name}-ext-${ext_name}"
      }
      if contains(keys(var.integrations.external_a2a_agents), ext_name)
    ]
  ])

  agent_external_a2a_secret_access_map = {
    for pair in local.agent_external_a2a_pairs : pair.key => pair
    if pair.external.auth_secret_value != null
  }

  # Observability IAM role matrix per opted-in agent
  observability_roles = [
    "roles/cloudtrace.agent",
    "roles/monitoring.metricWriter",
    "roles/logging.logWriter"
  ]

  agent_observability_role_pairs = flatten([
    for agent_name, agent in var.agents : [
      for role in local.observability_roles : {
        agent_name = agent_name
        role       = role
        key        = "${agent_name}-${role}"
      }
    ]
    if agent.integrations.observability
  ])

  agent_observability_role_map = {
    for pair in local.agent_observability_role_pairs : pair.key => pair
  }

  # Custom extra IAM roles per agent
  agent_extra_role_pairs = flatten([
    for agent_name, agent in var.agents : [
      for role in agent.integrations.extra_iam_roles : {
        agent_name = agent_name
        role       = role
        key        = "${agent_name}-${role}"
      }
    ]
  ])

  agent_extra_role_map = {
    for pair in local.agent_extra_role_pairs : pair.key => pair
  }
}

# Conditionally Enable GCP APIs Required by Active Integrations
resource "google_project_service" "integration_services" {
  for_each = local.integration_apis

  project            = var.project_id
  service            = each.key
  disable_on_destroy = false
}

# -----------------------------------------------------------------------------
# Cloud Storage Bucket for A2A Task Artifacts
# -----------------------------------------------------------------------------
resource "google_storage_bucket" "artifacts" {
  count = local.enable_artifacts_storage && var.integrations.artifacts_storage.create_bucket ? 1 : 0

  project                     = var.project_id
  name                        = local.artifacts_bucket_name
  location                    = var.region
  force_destroy               = var.integrations.artifacts_storage.force_destroy
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"

  dynamic "lifecycle_rule" {
    for_each = var.integrations.artifacts_storage.retention_days != null ? [1] : []
    content {
      condition {
        age = var.integrations.artifacts_storage.retention_days
      }
      action {
        type = "Delete"
      }
    }
  }

  labels = merge(var.labels, {
    purpose = "a2a-artifacts"
  })

  depends_on = [google_project_service.integration_services]
}

resource "google_storage_bucket_iam_member" "agent_artifacts_access" {
  for_each = {
    for k, v in var.agents : k => v
    if v.integrations.artifacts_storage && local.artifacts_bucket_name != null
  }

  bucket = var.integrations.artifacts_storage.create_bucket ? google_storage_bucket.artifacts[0].name : local.artifacts_bucket_name
  role   = "roles/storage.objectUser"
  member = "serviceAccount:${google_service_account.agent_sa[each.key].email}"
}

# -----------------------------------------------------------------------------
# MCP Server Authentication Secrets & IAM Bindings
# -----------------------------------------------------------------------------
resource "google_secret_manager_secret" "mcp_auth_secrets" {
  for_each = {
    for k, v in var.integrations.mcp_servers : k => v
    if v.auth_secret_value != null
  }

  project   = var.project_id
  secret_id = "${var.prefix}-mcp-${each.key}-auth"

  replication {
    auto {}
  }

  labels = merge(var.labels, {
    integration = "mcp"
    mcp_server  = each.key
  })

  depends_on = [google_project_service.required_services]
}

resource "google_secret_manager_secret_version" "mcp_auth_secrets" {
  for_each = {
    for k, v in var.integrations.mcp_servers : k => v
    if v.auth_secret_value != null
  }

  secret      = google_secret_manager_secret.mcp_auth_secrets[each.key].id
  secret_data = each.value.auth_secret_value
}

resource "google_secret_manager_secret_iam_member" "agent_mcp_secret_access" {
  for_each = local.agent_mcp_secret_access_map

  project   = var.project_id
  secret_id = google_secret_manager_secret.mcp_auth_secrets[each.value.mcp_name].secret_id
  role      = "roles/secretmanager.secretAccessor"
  member    = "serviceAccount:${google_service_account.agent_sa[each.value.agent_name].email}"
}

resource "google_cloud_run_v2_service_iam_member" "mcp_cloud_run_invoker" {
  for_each = local.agent_mcp_cloud_run_invoker_map

  project  = var.project_id
  location = coalesce(each.value.server.cloud_run_service.location, var.region)
  name     = each.value.server.cloud_run_service.name
  role     = "roles/run.invoker"
  member   = "serviceAccount:${google_service_account.agent_sa[each.value.agent_name].email}"
}

# -----------------------------------------------------------------------------
# External A2A Agent Authentication Secrets & IAM Bindings
# -----------------------------------------------------------------------------
resource "google_secret_manager_secret" "external_a2a_auth_secrets" {
  for_each = {
    for k, v in var.integrations.external_a2a_agents : k => v
    if v.auth_secret_value != null
  }

  project   = var.project_id
  secret_id = "${var.prefix}-ext-a2a-${each.key}-auth"

  replication {
    auto {}
  }

  labels = merge(var.labels, {
    integration    = "external-a2a"
    external_agent = each.key
  })

  depends_on = [google_project_service.required_services]
}

resource "google_secret_manager_secret_version" "external_a2a_auth_secrets" {
  for_each = {
    for k, v in var.integrations.external_a2a_agents : k => v
    if v.auth_secret_value != null
  }

  secret      = google_secret_manager_secret.external_a2a_auth_secrets[each.key].id
  secret_data = each.value.auth_secret_value
}

resource "google_secret_manager_secret_iam_member" "agent_external_a2a_secret_access" {
  for_each = local.agent_external_a2a_secret_access_map

  project   = var.project_id
  secret_id = google_secret_manager_secret.external_a2a_auth_secrets[each.value.ext_name].secret_id
  role      = "roles/secretmanager.secretAccessor"
  member    = "serviceAccount:${google_service_account.agent_sa[each.value.agent_name].email}"
}

# -----------------------------------------------------------------------------
# Per-Agent GCP Service IAM Bindings (Least Privilege)
# -----------------------------------------------------------------------------

# Vertex AI (Gemini / ADK)
resource "google_project_iam_member" "agent_vertex_ai_user" {
  for_each = {
    for k, v in var.agents : k => v
    if v.integrations.vertex_ai
  }

  project = var.project_id
  role    = "roles/aiplatform.user"
  member  = "serviceAccount:${google_service_account.agent_sa[each.key].email}"

  depends_on = [google_project_service.integration_services]
}

# Firestore (Agent Session Memory / Task State)
resource "google_project_iam_member" "agent_firestore_user" {
  for_each = {
    for k, v in var.agents : k => v
    if v.integrations.firestore
  }

  project = var.project_id
  role    = "roles/datastore.user"
  member  = "serviceAccount:${google_service_account.agent_sa[each.key].email}"

  depends_on = [google_project_service.integration_services]
}

# Observability (Cloud Trace, Cloud Monitoring, Cloud Logging)
resource "google_project_iam_member" "agent_observability_roles" {
  for_each = local.agent_observability_role_map

  project = var.project_id
  role    = each.value.role
  member  = "serviceAccount:${google_service_account.agent_sa[each.value.agent_name].email}"

  depends_on = [google_project_service.integration_services]
}

# Google Cloud Application Integration
resource "google_project_iam_member" "agent_app_integration_invoker" {
  for_each = {
    for k, v in var.agents : k => v
    if v.integrations.application_integration
  }

  project = var.project_id
  role    = "roles/integrations.integrationInvoker"
  member  = "serviceAccount:${google_service_account.agent_sa[each.key].email}"

  depends_on = [google_project_service.integration_services]
}

# Custom Extra IAM Roles per Agent (e.g., BigQuery, Cloud SQL)
resource "google_project_iam_member" "agent_extra_roles" {
  for_each = local.agent_extra_role_map

  project = var.project_id
  role    = each.value.role
  member  = "serviceAccount:${google_service_account.agent_sa[each.value.agent_name].email}"
}

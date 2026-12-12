variable "project_id" {
  type        = string
  description = "The GCP Project ID where the A2A infrastructure will be deployed."
}

variable "region" {
  type        = string
  default     = "us-central1"
  description = "The GCP region where Cloud Run and Artifact Registry resources will be created."
}

variable "prefix" {
  type        = string
  default     = "a2a"
  description = "Naming prefix for all resources created by this module."
}

variable "agents" {
  type = map(object({
    image                    = string
    port                     = optional(number, 8080)
    cpu                      = optional(string, "1")
    memory                   = optional(string, "512Mi")
    min_instances            = optional(number, 0)
    max_instances            = optional(number, 10)
    concurrency              = optional(number, 80)
    allow_unauthenticated    = optional(bool, false)
    ingress                  = optional(string, "INGRESS_TRAFFIC_ALL")
    role_description         = optional(string, "Specialized A2A agent")
    agent_card_path          = optional(string, "/.well-known/agent-card.json")
    a2a_extensions           = optional(list(string), [])
    config_script            = optional(string, null)
    env_vars                 = optional(map(string), {})
    secrets                  = optional(map(string), {})
    target_agent_invocations = optional(list(string), [])
    integrations = optional(object({
      vertex_ai               = optional(bool, false)
      mcp_servers             = optional(list(string), [])
      external_a2a_agents     = optional(list(string), [])
      artifacts_storage       = optional(bool, false)
      firestore               = optional(bool, false)
      observability           = optional(bool, false)
      application_integration = optional(bool, false)
      extra_iam_roles         = optional(list(string), [])
    }), {})
  }))
  default     = {}
  description = <<EOF
Map of agent definitions for the A2A protocol.
The key is the unique agent identifier (e.g. "investigator", "validator", "compiler").
Each agent accepts:
  - image: Docker image URI in Artifact Registry / GCR / Docker Hub.
  - port: Port exposed by the container (default 8080).
  - cpu / memory: Resource limits assigned to Cloud Run (e.g. "1", "512Mi").
  - min_instances / max_instances: Autoscaling configuration bounds.
  - concurrency: Maximum concurrent requests per container instance (default 80).
  - allow_unauthenticated: If true, allows public HTTP invocation. If false, requires IAM authentication (A2A standard).
  - ingress: Cloud Run ingress setting ("INGRESS_TRAFFIC_ALL", "INGRESS_TRAFFIC_INTERNAL_ONLY", or "INGRESS_TRAFFIC_INTERNAL_LOAD_BALANCER").
  - role_description: Description or metadata of the agent's specialization.
  - agent_card_path: Well-known Agent Card discovery path (default "/.well-known/agent-card.json").
  - a2a_extensions: List of supported A2A protocol extension URIs (e.g. "https://a2a-protocol.org/extensions/...").
  - config_script: Startup script, system prompt, or configuration file content (stored in Secret Manager).
  - env_vars: Environment variables injected into the container.
  - secrets: Map of secret key-value pairs injected via Secret Manager.
  - target_agent_invocations: List of other agent names in this map that this agent is explicitly granted IAM permissions to invoke via IAM (roles/run.invoker).
  - integrations: Per-agent opt-in configuration for module integrations (vertex_ai, mcp_servers, external_a2a_agents, artifacts_storage, firestore, observability, application_integration, extra_iam_roles).
EOF

  validation {
    condition = alltrue([
      for _, agent in var.agents : contains([
        "INGRESS_TRAFFIC_ALL",
        "INGRESS_TRAFFIC_INTERNAL_ONLY",
        "INGRESS_TRAFFIC_INTERNAL_LOAD_BALANCER"
      ], agent.ingress)
    ])
    error_message = "Agent ingress must be one of INGRESS_TRAFFIC_ALL, INGRESS_TRAFFIC_INTERNAL_ONLY, or INGRESS_TRAFFIC_INTERNAL_LOAD_BALANCER."
  }
}

variable "integrations" {
  type = object({
    vertex_ai = optional(object({
      enabled  = optional(bool, false)
      location = optional(string, null)
    }), {})

    mcp_servers = optional(map(object({
      url               = string
      transport         = optional(string, "streamable_http")
      auth_secret_value = optional(string, null)
      cloud_run_service = optional(object({
        name     = string
        location = optional(string, null)
      }), null)
    })), {})

    external_a2a_agents = optional(map(object({
      url               = string
      agent_card_path   = optional(string, "/.well-known/agent-card.json")
      auth_secret_value = optional(string, null)
    })), {})

    artifacts_storage = optional(object({
      enabled        = optional(bool, false)
      create_bucket  = optional(bool, true)
      bucket_name    = optional(string, null)
      force_destroy  = optional(bool, false)
      retention_days = optional(number, null)
    }), {})

    firestore = optional(object({
      enabled = optional(bool, false)
    }), {})

    observability = optional(object({
      enabled = optional(bool, false)
    }), {})

    application_integration = optional(object({
      enabled = optional(bool, false)
    }), {})
  })
  default     = {}
  description = <<EOF
Module-level integration configurations for A2A agents:
  - vertex_ai: Enables Vertex AI API and configures location for Gemini/ADK integration.
  - mcp_servers: Map of Model Context Protocol (MCP) servers (URL, transport, optional Secret Manager token, optional Cloud Run IAM invoker binding).
  - external_a2a_agents: Map of remote/external A2A agents (URL, Agent Card path, optional Secret Manager token).
  - artifacts_storage: Optional Cloud Storage bucket (managed or existing) for storing A2A task artifacts.
  - firestore: Enables Firestore API and IAM access for agent session memory and task state persistence.
  - observability: Enables Cloud Trace, Cloud Monitoring, and Cloud Logging IAM bindings plus OpenTelemetry env vars.
  - application_integration: Enables Google Cloud Application Integration API and invoker IAM bindings.
EOF

  validation {
    condition = alltrue([
      for _, srv in var.integrations.mcp_servers : contains(["streamable_http", "sse"], srv.transport)
    ])
    error_message = "MCP server transport must be either 'streamable_http' or 'sse'."
  }
}

variable "enable_artifact_registry" {
  type        = bool
  default     = true
  description = "Whether to create an Artifact Registry repository for agent container images."
}

variable "artifact_registry_name" {
  type        = string
  default     = "a2a-agents"
  description = "Name of the Artifact Registry repository."
}

variable "enable_pubsub" {
  type        = bool
  default     = false
  description = "Enables asynchronous Pub/Sub messaging infrastructure for inter-agent task pipelines."
}

variable "pubsub_topics" {
  type = list(object({
    name        = string
    subscribers = optional(list(string), [])
  }))
  default     = []
  description = <<EOF
List of Pub/Sub topics and their subscribing agents for asynchronous event pipeline communication.
Example:
  pubsub_topics = [
    {
      name        = "research-completed"
      subscribers = ["validator"]
    }
  ]
EOF
}

variable "labels" {
  type = map(string)
  default = {
    managed_by = "terraform"
    protocol   = "agent-to-agent"
  }
  description = "Common labels applied to supported GCP resources."
}

# Google Agent-to-Agent (A2A) Protocol Infrastructure - Terraform Module

This Terraform module provisions end-to-end infrastructure on Google Cloud Platform (GCP) for deploying multi-agent AI systems built on Google's **Agent-to-Agent (A2A) Protocol**.

It allows you to deploy containerized autonomous agent architectures (Cloud Run v2), manage inter-agent synchronous security & invocation policies via IAM (OAuth2/OIDC), securely inject system prompts & runtime configs using Secret Manager, enable event-driven asynchronous pipelines with Google Cloud Pub/Sub, and declaratively configure **GCP, MCP, and External A2A integrations** with least-privilege IAM per agent.

---

## 🏗️ Architecture & A2A Communication Flow

```
                                    +-------------------------------------------------+
                                    |         Google Cloud Project (GCP)              |
                                    |                                                 |
                                    |  +-------------------------------------------+  |
  [ Client / User / API Gateway ]   |  Artifact Registry Repository                |  |
                 |                  |  (A2A Agent Docker Container Images)         |  |
                 | (HTTPS/OIDC)     +-------------------------------------------+  |
                 v                                                                    |
  +-------------------------------+         (Synchronous HTTPS/JSON-RPC IAM OIDC)      |
  |  Agent 1: Orchestrator        | ------------------------------------------+       |
  |  (Cloud Run v2)               |                                           |       |
  |  - Vertex AI / Firestore      |                                           v       |
  |  - Agent Card URI Exposed     |                           +-------------------------------+
  +-------------------------------+                           |  Agent 2: Specialist          |
         |                |                                   |  (Cloud Run v2)               |
         | (External A2A) | (Async Pub/Sub Event)             |  - MCP Servers & GCS Artifacts|
         v                v                                   |  - Cloud Trace / OTEL         |
  +-------------+  +-------------------------------+          +-------------------------------+
  | Remote A2A  |  |  Pub/Sub Topic & Subscription |
  | Agents      |  +-------------------------------+
  +-------------+
```

---

## ✨ Features

- 🤖 **Dynamic Agent Provisioning:** Deploys any number of specialized agents declared in a clean, declarative Terraform map.
- 🔒 **Least-Privilege Security (IAM):** Generates dedicated Service Accounts per agent and enforces `roles/run.invoker` permissions strictly between authorized agents (`target_agent_invocations`).
- 🔌 **Declarative Integrations (`integrations`):** Built-in opt-in support for **Vertex AI (Gemini/ADK)**, **Model Context Protocol (MCP) servers**, **External A2A Agents**, **Cloud Storage (A2A artifacts)**, **Firestore (session/task state)**, **Cloud Observability (Trace/Monitoring/Logging)**, **Google Cloud Application Integration**, and custom `extra_iam_roles`.
- 📜 **Prompt & Script Injection:** Automatically stores setup scripts, system prompts, and integration auth tokens in **Secret Manager** and mounts them securely into container environments.
- 📦 **Integrated Artifact Registry:** Creates a private Docker repository optimized for hosting agent images.
- ⚡ **Asynchronous Event Pipelines (Pub/Sub):** Connects agents using Pub/Sub topics and OIDC-authenticated Push subscriptions routed to agent endpoints.
- 🌐 **Standard A2A Agent Card & Extensions:** Automatically defines and exposes the discovery URI `A2A_WELL_KNOWN_URI` (default `/.well-known/agent-card.json`, customizable), `A2A_EXTENSIONS`, and deterministic target URLs (`A2A_TARGET_<NAME>_URL`, `A2A_TARGET_<NAME>_CARD_URL`).

---

## 🔌 Supported Integrations

Configure shared integration settings at the module level (`integrations`), then opt in per agent under `agents.<name>.integrations` to enforce least-privilege IAM:

| Integration | GCP APIs Enabled | Per-Agent IAM Role(s) | Injected Environment Variables |
| :--- | :--- | :--- | :--- |
| **Vertex AI** (`vertex_ai`) | `aiplatform.googleapis.com` | `roles/aiplatform.user` | `GOOGLE_CLOUD_PROJECT`, `GOOGLE_CLOUD_LOCATION`, `GOOGLE_GENAI_USE_VERTEXAI=true` |
| **MCP Servers** (`mcp_servers`) | `secretmanager.googleapis.com` (if auth token set) | `roles/secretmanager.secretAccessor`, `roles/run.invoker` (if Cloud Run) | `A2A_MCP_<NAME>_URL`, `A2A_MCP_<NAME>_TRANSPORT`, `A2A_MCP_<NAME>_AUTH_TOKEN` |
| **External A2A** (`external_a2a_agents`) | `secretmanager.googleapis.com` (if auth token set) | `roles/secretmanager.secretAccessor` | `A2A_EXTERNAL_<NAME>_URL`, `A2A_EXTERNAL_<NAME>_CARD_URL`, `A2A_EXTERNAL_<NAME>_AUTH_TOKEN` |
| **Artifacts Storage** (`artifacts_storage`) | `storage.googleapis.com` | `roles/storage.objectUser` (bucket-scoped) | `A2A_ARTIFACTS_BUCKET` |
| **Firestore** (`firestore`) | `firestore.googleapis.com` | `roles/datastore.user` | `A2A_FIRESTORE_ENABLED=true`, `GOOGLE_CLOUD_PROJECT` |
| **Observability** (`observability`) | `cloudtrace.googleapis.com`, `monitoring.googleapis.com`, `logging.googleapis.com` | `roles/cloudtrace.agent`, `roles/monitoring.metricWriter`, `roles/logging.logWriter` | `A2A_OBSERVABILITY_ENABLED=true`, `OTEL_SERVICE_NAME` |
| **Application Integration** (`application_integration`) | `integrations.googleapis.com` | `roles/integrations.integrationInvoker` | `A2A_APP_INTEGRATION_ENABLED=true` |
| **Custom Roles** (`extra_iam_roles`) | N/A | Any project-level GCP IAM roles specified | N/A |

---

## 🚀 Usage Examples

### 1. Basic Usage (Orchestrator + Worker)

```hcl
module "a2a" {
  source  = "Freakisimo/agent-2-agent/google"
  version = "~> 1.1.0"

  project_id = "my-gcp-project-id"
  region     = "us-central1"
  prefix     = "my-system"

  agents = {
    "orchestrator" = {
      image                    = "us-central1-docker.pkg.dev/my-gcp-project-id/my-system-a2a-agents/orchestrator:latest"
      role_description         = "Main Orchestrator Agent that routes requests"
      allow_unauthenticated    = true
      target_agent_invocations = ["worker"]
    }

    "worker" = {
      image                 = "us-central1-docker.pkg.dev/my-gcp-project-id/my-system-a2a-agents/worker:latest"
      role_description      = "Specialized worker agent"
      allow_unauthenticated = false
      cpu                   = "2"
      memory                = "1Gi"
    }
  }
}
```

### 2. Full Integrations (Vertex AI, MCP Servers, External A2A, Firestore & Artifacts Storage)

Check out the full runnable example in [`examples/with_integrations/main.tf`](examples/with_integrations/main.tf).

### 3. Specialized Multi-Agent Pipeline (Investigator ➔ Validator ➔ Compiler/KPIs)

Check out the full runnable example in [`examples/specialized_pipeline/main.tf`](examples/specialized_pipeline/main.tf).

---

## 📋 Inputs

| Name | Description | Type | Default | Required |
| :--- | :--- | :--- | :--- | :---: |
| `project_id` | GCP Project ID | `string` | N/A | **Yes** |
| `region` | GCP region for resource deployment | `string` | `"us-central1"` | No |
| `prefix` | Resource naming prefix | `string` | `"a2a"` | No |
| `agents` | Map of A2A agent definitions (including per-agent `integrations`, `agent_card_path`, `a2a_extensions`, `ingress`) | `map(object)` | `{}` | No |
| `integrations` | Module-level integration configuration (`vertex_ai`, `mcp_servers`, `external_a2a_agents`, `artifacts_storage`, `firestore`, `observability`, `application_integration`) | `object` | `{}` | No |
| `enable_artifact_registry` | Create Artifact Registry repository | `bool` | `true` | No |
| `artifact_registry_name` | Name of the Artifact Registry repository | `string` | `"a2a-agents"` | No |
| `enable_pubsub` | Enable asynchronous Pub/Sub event bus | `bool` | `false` | No |
| `pubsub_topics` | List of Pub/Sub topics and subscribers | `list(object)` | `[]` | No |
| `labels` | Labels applied to GCP resources | `map(string)` | `{ managed_by = "terraform", protocol = "agent-to-agent" }` | No |

---

## 📤 Outputs

| Name | Description |
| :--- | :--- |
| `agent_urls` | Map of agent names to their Cloud Run invocation URIs. |
| `agent_card_urls` | URLs of Agent Card specifications (`agent_card_path`) per agent. |
| `agent_service_accounts` | Dedicated Service Account emails generated per agent. |
| `artifact_registry_url` | URI of the Artifact Registry Docker repository. |
| `pubsub_topic_ids` | IDs of created Pub/Sub topics. |
| `artifacts_bucket_name` | Name of the Cloud Storage bucket configured for A2A task artifacts. |
| `configured_mcp_servers` | Map of configured MCP server endpoints and transports. |
| `configured_external_a2a_agents` | Map of configured external A2A agent URLs and Agent Card discovery endpoints. |

---

## 📄 License

Apache License 2.0. See [LICENSE](LICENSE) for full details.

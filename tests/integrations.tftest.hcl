mock_provider "google" {
  mock_data "google_project" {
    defaults = {
      number = "123456789012"
    }
  }
}

mock_provider "google-beta" {}

# 1. Backward-compatible basic deployment (no integrations, with inter-agent invocation)
run "basic_backward_compatible" {
  command = plan

  variables {
    project_id = "test-project-id"
    region     = "us-central1"
    prefix     = "test-a2a"

    agents = {
      "orchestrator" = {
        image                    = "us-central1-docker.pkg.dev/test-project-id/repo/orchestrator:latest"
        allow_unauthenticated    = true
        target_agent_invocations = ["worker"]
      }
      "worker" = {
        image                 = "us-central1-docker.pkg.dev/test-project-id/repo/worker:latest"
        allow_unauthenticated = false
        concurrency           = 50
      }
    }
  }

  assert {
    condition     = length(google_project_service.integration_services) == 0
    error_message = "No integration APIs should be enabled when integrations are not configured."
  }

  assert {
    condition     = length(google_storage_bucket.artifacts) == 0
    error_message = "Artifacts bucket should not be created when artifacts_storage is disabled."
  }

  assert {
    condition     = google_cloud_run_v2_service.agent_service["worker"].template[0].max_instance_request_concurrency == 50
    error_message = "Worker concurrency should be wired to max_instance_request_concurrency."
  }

  assert {
    condition = contains(
      [for e in google_cloud_run_v2_service.agent_service["orchestrator"].template[0].containers[0].env : e.name],
      "A2A_TARGET_WORKER_URL"
    )
    error_message = "Orchestrator should receive A2A_TARGET_WORKER_URL without resource cycles."
  }
}

# 2. Full integrations deployment + multi-topic Pub/Sub
run "full_integrations_plan" {
  command = plan

  variables {
    project_id    = "test-project-id"
    region        = "us-central1"
    prefix        = "ent-a2a"
    enable_pubsub = true

    pubsub_topics = [
      {
        name        = "stage-one"
        subscribers = ["analyst"]
      },
      {
        name        = "stage-two"
        subscribers = ["orchestrator"]
      }
    ]

    integrations = {
      vertex_ai = {
        enabled  = true
        location = "us-east1"
      }
      mcp_servers = {
        "github" = {
          url               = "https://mcp.example.com/github"
          transport         = "streamable_http"
          auth_secret_value = "dummy-token"
        }
        "crm" = {
          url       = "https://crm-mcp-123456.us-central1.run.app/mcp"
          transport = "sse"
          cloud_run_service = {
            name = "crm-mcp"
          }
        }
      }
      external_a2a_agents = {
        "partner" = {
          url               = "https://partner.example.com"
          agent_card_path   = "/.well-known/agent-card.json"
          auth_secret_value = "partner-token"
        }
      }
      artifacts_storage = {
        enabled        = true
        create_bucket  = true
        retention_days = 14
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

    agents = {
      "orchestrator" = {
        image                    = "us-central1-docker.pkg.dev/test-project-id/repo/orchestrator:latest"
        allow_unauthenticated    = true
        target_agent_invocations = ["analyst"]
        a2a_extensions           = ["https://a2a-protocol.org/extensions/traceability/v1"]
        integrations = {
          vertex_ai           = true
          firestore           = true
          observability       = true
          external_a2a_agents = ["partner"]
        }
      }
      "analyst" = {
        image                 = "us-central1-docker.pkg.dev/test-project-id/repo/analyst:latest"
        allow_unauthenticated = false
        ingress               = "INGRESS_TRAFFIC_INTERNAL_ONLY"
        integrations = {
          vertex_ai               = true
          mcp_servers             = ["github", "crm"]
          artifacts_storage       = true
          application_integration = true
          extra_iam_roles         = ["roles/bigquery.dataViewer"]
        }
      }
    }
  }

  assert {
    condition     = contains(keys(google_project_service.integration_services), "aiplatform.googleapis.com")
    error_message = "Vertex AI API must be enabled."
  }

  assert {
    condition     = contains(keys(google_project_service.integration_services), "firestore.googleapis.com")
    error_message = "Firestore API must be enabled."
  }

  assert {
    condition     = contains(keys(google_project_service.integration_services), "integrations.googleapis.com")
    error_message = "Application Integration API must be enabled."
  }

  assert {
    condition     = length(google_storage_bucket.artifacts) == 1
    error_message = "Artifacts GCS bucket must be created."
  }

  assert {
    condition     = length(google_storage_bucket_iam_member.agent_artifacts_access) == 1
    error_message = "Only opted-in agents (analyst) should receive artifacts bucket IAM access."
  }

  assert {
    condition     = length(google_secret_manager_secret_iam_member.agent_mcp_secret_access) == 1
    error_message = "Analyst should receive Secret Manager access for the authenticated MCP server."
  }

  assert {
    condition     = length(google_cloud_run_v2_service_iam_member.mcp_cloud_run_invoker) == 1
    error_message = "Analyst should receive roles/run.invoker for the Cloud Run MCP server."
  }

  assert {
    condition     = length(google_secret_manager_secret_iam_member.agent_external_a2a_secret_access) == 1
    error_message = "Orchestrator should receive Secret Manager access for the external A2A agent."
  }

  assert {
    condition     = length(google_project_iam_member.agent_extra_roles) == 1
    error_message = "Analyst should receive its custom extra IAM role."
  }

  assert {
    condition     = length(google_pubsub_topic_iam_member.publisher_access) == 4
    error_message = "Both agents should receive publisher access across both Pub/Sub topics (2x2=4)."
  }

  assert {
    condition     = length(google_cloud_run_v2_service_iam_member.pubsub_push_invoker) == 2
    error_message = "Both subscribing agents should receive roles/run.invoker for Pub/Sub push OIDC."
  }
}

# 3. Validation failure for invalid MCP transport
run "invalid_mcp_transport_rejected" {
  command = plan

  variables {
    project_id = "test-project-id"
    integrations = {
      mcp_servers = {
        "bad" = {
          url       = "https://mcp.example.com"
          transport = "invalid_transport"
        }
      }
    }
  }

  expect_failures = [
    var.integrations
  ]
}

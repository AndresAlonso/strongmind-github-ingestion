class HomeController < ApplicationController
  def show
    render json: {
      service: "strongmind-github-ingestion",
      source_mode: ENV.fetch("GITHUB_SOURCE_MODE", "live"),
      object_storage_enabled: Storage::ObjectStore.enabled_by_config?,
      object_storage_backend: Storage::ObjectStore.backend_label,
      endpoints: {
        health: "/health",
        push_events: "/push_events",
        pipeline_jobs: "/pipeline_jobs"
      },
      reviewer_commands: {
        start: "docker compose up --build",
        ingest: "docker compose run --rm ingest",
        test: "docker compose run --rm test"
      },
      documentation: {
        readme: "README.md",
        design_brief: "DESIGN_BRIEF.md",
        architecture_reference: "docs/architecture.md"
      }
    }
  end
end

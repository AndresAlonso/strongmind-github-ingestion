module Ingest
  class EnqueueEnrichmentJobs
    def initialize(event)
      @event = event
    end

    def call
      enqueue_actor_job if event.actor_api_url.present? && !GithubActor.current_for?(event.actor_api_url)
      enqueue_repository_job if event.repo_api_url.present? && !GithubRepository.current_for?(event.repo_api_url)
      event.refresh_enrichment_status!
    end

    private

    attr_reader :event

    def enqueue_actor_job
      PipelineJob.enqueue_unique!(
        job_type: "enrich_actor",
        resource_key: event.actor_api_url,
        payload: { "url" => event.actor_api_url }
      )
    end

    def enqueue_repository_job
      PipelineJob.enqueue_unique!(
        job_type: "enrich_repository",
        resource_key: event.repo_api_url,
        payload: { "url" => event.repo_api_url }
      )
    end
  end
end

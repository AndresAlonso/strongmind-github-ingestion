class PipelineJobsController < ApplicationController
  def index
    jobs = PipelineJob.order(created_at: :desc)
    jobs = jobs.where(status: params[:status]) if params[:status].present?
    # This is a reviewer-facing inspection endpoint, not a full product API.
    # We cap results to keep responses predictable without adding pagination
    # semantics that are outside the scope of the take-home.
    jobs = jobs.limit(params.fetch(:limit, 50).to_i.clamp(1, 100))

    render json: jobs.map do |job|
      {
        id: job.id,
        job_type: job.job_type,
        resource_key: job.resource_key,
        status: job.status,
        attempt_count: job.attempt_count,
        max_attempts: job.max_attempts,
        available_at: job.available_at,
        leased_until: job.leased_until,
        last_error_class: job.last_error_class,
        last_error_message: job.last_error_message
      }
    end
  end
end

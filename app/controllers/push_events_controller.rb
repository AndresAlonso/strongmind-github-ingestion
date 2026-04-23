class PushEventsController < ApplicationController
  def index
    limit = params.fetch(:limit, 50).to_i.clamp(1, 100)
    render json: GithubPushEvent.recent.limit(limit).map { |event| serialize_event(event) }
  end

  def show
    event = GithubPushEvent.find_by!(github_event_id: params[:id])
    render json: serialize_event(event).merge(raw_payload: event.raw_payload)
  end

  private

  def serialize_event(event)
    {
      github_event_id: event.github_event_id,
      event_type: event.event_type,
      status: event.status,
      created_at_github: event.created_at_github,
      repository_id: event.repository_id,
      repository_name: event.repository_name,
      push_id: event.push_id,
      ref: event.ref,
      head: event.head,
      before: event.before,
      actor_api_url: event.actor_api_url,
      repo_api_url: event.repo_api_url,
      rejection_reason: event.rejection_reason,
      enriched_at: event.enriched_at
    }
  end
end

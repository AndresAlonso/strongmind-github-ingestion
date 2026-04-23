module Ingest
  class RefreshPushEventStatuses
    def initialize(actor_api_url: nil, repo_api_url: nil)
      @actor_api_url = actor_api_url
      @repo_api_url = repo_api_url
    end

    def call
      scope.update_all(update_sql)
    end

    private

    attr_reader :actor_api_url, :repo_api_url

    def scope
      base_scope = GithubPushEvent.where.not(status: "rejected")
      return base_scope.where(actor_api_url:) if actor_api_url.present? && repo_api_url.blank?
      return base_scope.where(repo_api_url:) if repo_api_url.present? && actor_api_url.blank?

      base_scope.where(actor_api_url:).or(base_scope.where(repo_api_url:))
    end

    def update_sql
      <<~SQL.squish
        status = CASE
          WHEN #{actor_fresh_sql} AND #{repo_fresh_sql} THEN 'enriched'
          WHEN #{actor_fresh_sql} OR #{repo_fresh_sql} THEN 'partial_enrichment'
          ELSE 'enrichment_pending'
        END,
        enriched_at = CASE
          WHEN #{actor_fresh_sql} AND #{repo_fresh_sql} THEN #{quoted_timestamp}
          ELSE NULL
        END,
        updated_at = #{quoted_timestamp}
      SQL
    end

    def actor_fresh_sql
      <<~SQL.squish
        (
          github_push_events.actor_api_url IS NULL OR EXISTS (
            SELECT 1
            FROM github_actors
            WHERE github_actors.api_url = github_push_events.actor_api_url
              AND github_actors.refresh_after > #{quoted_now}
          )
        )
      SQL
    end

    def repo_fresh_sql
      <<~SQL.squish
        (
          github_push_events.repo_api_url IS NULL OR EXISTS (
            SELECT 1
            FROM github_repositories
            WHERE github_repositories.api_url = github_push_events.repo_api_url
              AND github_repositories.refresh_after > #{quoted_now}
          )
        )
      SQL
    end

    def quoted_now
      @quoted_now ||= ApplicationRecord.connection.quote(Time.current)
    end

    def quoted_timestamp
      "#{quoted_now}::timestamp"
    end
  end
end

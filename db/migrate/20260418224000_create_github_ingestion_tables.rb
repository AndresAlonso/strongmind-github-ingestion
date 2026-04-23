class CreateGithubIngestionTables < ActiveRecord::Migration[8.1]
  def change
    create_table :github_feed_cursors do |t|
      t.string :name, null: false
      t.string :etag
      t.integer :last_status
      t.datetime :last_polled_at
      t.datetime :next_poll_after
      t.integer :rate_limit_remaining
      t.datetime :rate_limit_reset_at
      t.string :last_error_class
      t.text :last_error_message

      t.timestamps
    end
    add_index :github_feed_cursors, :name, unique: true

    create_table :object_blobs do |t|
      t.text :storage_key, null: false
      t.string :bucket, null: false
      t.text :source_url, null: false
      t.string :content_sha256, null: false
      t.text :etag
      t.string :content_type
      t.bigint :byte_size
      t.datetime :fetched_at
      t.datetime :expires_at
      t.datetime :last_accessed_at
      t.boolean :referenced, null: false, default: true

      t.timestamps
    end
    add_index :object_blobs, :storage_key, unique: true
    add_index :object_blobs, :content_sha256
    add_index :object_blobs,
              :updated_at,
              where: "referenced = false",
              name: "index_object_blobs_on_updated_at_when_unreferenced"
    add_check_constraint :object_blobs, "byte_size IS NULL OR byte_size >= 0", name: "object_blobs_byte_size_non_negative"

    create_table :github_actors do |t|
      t.bigint :github_actor_id
      t.text :api_url, null: false
      t.string :login
      t.string :display_login
      t.text :avatar_url
      t.text :html_url
      t.string :actor_type
      t.boolean :site_admin
      t.text :etag
      t.datetime :fetched_at
      t.datetime :refresh_after
      t.references :avatar_blob, foreign_key: { to_table: :object_blobs }
      t.jsonb :raw_payload, null: false, default: {}

      t.timestamps
    end
    add_index :github_actors, :api_url, unique: true
    add_index :github_actors,
              :github_actor_id,
              unique: true,
              where: "github_actor_id IS NOT NULL",
              name: "index_github_actors_on_github_actor_id_unique"

    create_table :github_repositories do |t|
      t.bigint :github_repository_id
      t.text :api_url, null: false
      t.text :full_name
      t.boolean :private
      t.boolean :fork
      t.string :language
      t.string :default_branch
      t.integer :stargazers_count
      t.integer :watchers_count
      t.integer :forks_count
      t.integer :open_issues_count
      t.boolean :archived
      t.boolean :disabled
      t.text :etag
      t.datetime :fetched_at
      t.datetime :refresh_after
      t.jsonb :raw_payload, null: false, default: {}

      t.timestamps
    end
    add_index :github_repositories, :api_url, unique: true
    add_index :github_repositories,
              :github_repository_id,
              unique: true,
              where: "github_repository_id IS NOT NULL",
              name: "index_github_repositories_on_repository_id_unique"

    create_table :github_push_events do |t|
      t.string :github_event_id, null: false
      t.string :event_type, null: false
      t.boolean :public
      t.datetime :created_at_github
      t.text :actor_api_url
      t.text :repo_api_url
      t.bigint :repository_id
      t.text :repository_name
      t.bigint :push_id
      t.text :ref
      t.string :head
      t.string :before
      t.string :status, null: false, default: "persisted"
      t.datetime :enriched_at
      t.string :rejection_reason
      t.jsonb :raw_payload, null: false, default: {}

      t.timestamps
    end
    add_index :github_push_events, :github_event_id, unique: true
    add_index :github_push_events, :repository_id
    add_index :github_push_events, :push_id
    add_index :github_push_events, :ref
    add_index :github_push_events, :head
    add_index :github_push_events, :before
    add_index :github_push_events, :created_at_github
    add_index :github_push_events, %i[repository_id created_at_github]
    add_index :github_push_events,
              :actor_api_url,
              where: "status <> 'rejected'",
              name: "index_github_push_events_on_actor_api_url_active"
    add_index :github_push_events,
              :repo_api_url,
              where: "status <> 'rejected'",
              name: "index_github_push_events_on_repo_api_url_active"
    add_index :github_push_events, %i[created_at_github created_at], name: "index_github_push_events_on_recent_order"
    add_check_constraint :github_push_events,
                         "status IN ('persisted', 'enrichment_pending', 'enriched', 'partial_enrichment', 'rejected')",
                         name: "github_push_events_status_check"

    create_table :pipeline_jobs do |t|
      t.string :job_type, null: false
      t.string :resource_key, null: false
      t.string :dedupe_key, null: false
      t.jsonb :payload, null: false, default: {}
      t.string :status, null: false, default: "queued"
      t.integer :attempt_count, null: false, default: 0
      t.integer :max_attempts, null: false, default: 5
      t.datetime :available_at, null: false
      t.datetime :leased_until
      t.string :last_error_class
      t.text :last_error_message

      t.timestamps
    end
    add_index :pipeline_jobs, %i[status available_at]
    add_index :pipeline_jobs, %i[status leased_until], name: "index_pipeline_jobs_on_status_and_lease"
    add_index :pipeline_jobs, :resource_key
    add_index :pipeline_jobs,
              :dedupe_key,
              unique: true,
              where: "status IN ('queued', 'retry_scheduled', 'running')",
              name: "index_pipeline_jobs_on_active_dedupe_key"
    add_check_constraint :pipeline_jobs,
                         "status IN ('queued', 'retry_scheduled', 'running', 'completed', 'dead_lettered')",
                         name: "pipeline_jobs_status_check"
    add_check_constraint :pipeline_jobs, "attempt_count >= 0", name: "pipeline_jobs_attempt_count_non_negative"
    add_check_constraint :pipeline_jobs, "max_attempts > 0", name: "pipeline_jobs_max_attempts_positive"

    create_table :github_event_rejections do |t|
      t.string :github_event_id
      t.string :reason, null: false
      t.jsonb :raw_payload, null: false, default: {}
      t.datetime :detected_at, null: false

      t.timestamps
    end
    add_index :github_event_rejections, :github_event_id, unique: true
  end
end

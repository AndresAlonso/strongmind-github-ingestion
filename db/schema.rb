# This file is auto-generated from the current state of the database. Instead
# of editing this file, please use the migrations feature of Active Record to
# incrementally modify your database, and then regenerate this schema definition.
#
# This file is the source Rails uses to define your schema when running `bin/rails
# db:schema:load`. When creating a new database, `bin/rails db:schema:load` tends to
# be faster and is potentially less error prone than running all of your
# migrations from scratch. Old migrations may fail to apply correctly if those
# migrations use external dependencies or application code.
#
# It's strongly recommended that you check this file into your version control system.

ActiveRecord::Schema[8.1].define(version: 2026_04_18_224000) do
  # These are extensions that must be enabled in order to support this database
  enable_extension "pg_catalog.plpgsql"

  create_table "github_actors", force: :cascade do |t|
    t.string "actor_type"
    t.text "api_url", null: false
    t.bigint "avatar_blob_id"
    t.text "avatar_url"
    t.datetime "created_at", null: false
    t.string "display_login"
    t.text "etag"
    t.datetime "fetched_at"
    t.bigint "github_actor_id"
    t.text "html_url"
    t.string "login"
    t.jsonb "raw_payload", default: {}, null: false
    t.datetime "refresh_after"
    t.boolean "site_admin"
    t.datetime "updated_at", null: false
    t.index ["api_url"], name: "index_github_actors_on_api_url", unique: true
    t.index ["avatar_blob_id"], name: "index_github_actors_on_avatar_blob_id"
    t.index ["github_actor_id"], name: "index_github_actors_on_github_actor_id_unique", unique: true, where: "(github_actor_id IS NOT NULL)"
  end

  create_table "github_event_rejections", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.datetime "detected_at", null: false
    t.string "github_event_id"
    t.jsonb "raw_payload", default: {}, null: false
    t.string "reason", null: false
    t.datetime "updated_at", null: false
    t.index ["github_event_id"], name: "index_github_event_rejections_on_github_event_id", unique: true
  end

  create_table "github_feed_cursors", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "etag"
    t.string "last_error_class"
    t.text "last_error_message"
    t.datetime "last_polled_at"
    t.integer "last_status"
    t.string "name", null: false
    t.datetime "next_poll_after"
    t.integer "rate_limit_remaining"
    t.datetime "rate_limit_reset_at"
    t.datetime "updated_at", null: false
    t.index ["name"], name: "index_github_feed_cursors_on_name", unique: true
  end

  create_table "github_push_events", force: :cascade do |t|
    t.text "actor_api_url"
    t.string "before"
    t.datetime "created_at", null: false
    t.datetime "created_at_github"
    t.datetime "enriched_at"
    t.string "event_type", null: false
    t.string "github_event_id", null: false
    t.string "head"
    t.boolean "public"
    t.bigint "push_id"
    t.jsonb "raw_payload", default: {}, null: false
    t.text "ref"
    t.string "rejection_reason"
    t.text "repo_api_url"
    t.bigint "repository_id"
    t.text "repository_name"
    t.string "status", default: "persisted", null: false
    t.datetime "updated_at", null: false
    t.index ["actor_api_url"], name: "index_github_push_events_on_actor_api_url_active", where: "((status)::text <> 'rejected'::text)"
    t.index ["before"], name: "index_github_push_events_on_before"
    t.index ["created_at_github", "created_at"], name: "index_github_push_events_on_recent_order"
    t.index ["created_at_github"], name: "index_github_push_events_on_created_at_github"
    t.index ["github_event_id"], name: "index_github_push_events_on_github_event_id", unique: true
    t.index ["head"], name: "index_github_push_events_on_head"
    t.index ["push_id"], name: "index_github_push_events_on_push_id"
    t.index ["ref"], name: "index_github_push_events_on_ref"
    t.index ["repo_api_url"], name: "index_github_push_events_on_repo_api_url_active", where: "((status)::text <> 'rejected'::text)"
    t.index ["repository_id", "created_at_github"], name: "idx_on_repository_id_created_at_github_40ce83697f"
    t.index ["repository_id"], name: "index_github_push_events_on_repository_id"
    t.check_constraint "status::text = ANY (ARRAY['persisted'::character varying, 'enrichment_pending'::character varying, 'enriched'::character varying, 'partial_enrichment'::character varying, 'rejected'::character varying]::text[])", name: "github_push_events_status_check"
  end

  create_table "github_repositories", force: :cascade do |t|
    t.text "api_url", null: false
    t.boolean "archived"
    t.datetime "created_at", null: false
    t.string "default_branch"
    t.boolean "disabled"
    t.text "etag"
    t.datetime "fetched_at"
    t.boolean "fork"
    t.integer "forks_count"
    t.text "full_name"
    t.bigint "github_repository_id"
    t.string "language"
    t.integer "open_issues_count"
    t.boolean "private"
    t.jsonb "raw_payload", default: {}, null: false
    t.datetime "refresh_after"
    t.integer "stargazers_count"
    t.datetime "updated_at", null: false
    t.integer "watchers_count"
    t.index ["api_url"], name: "index_github_repositories_on_api_url", unique: true
    t.index ["github_repository_id"], name: "index_github_repositories_on_repository_id_unique", unique: true, where: "(github_repository_id IS NOT NULL)"
  end

  create_table "object_blobs", force: :cascade do |t|
    t.string "bucket", null: false
    t.bigint "byte_size"
    t.string "content_sha256", null: false
    t.string "content_type"
    t.datetime "created_at", null: false
    t.text "etag"
    t.datetime "expires_at"
    t.datetime "fetched_at"
    t.datetime "last_accessed_at"
    t.boolean "referenced", default: true, null: false
    t.text "source_url", null: false
    t.text "storage_key", null: false
    t.datetime "updated_at", null: false
    t.index ["content_sha256"], name: "index_object_blobs_on_content_sha256"
    t.index ["storage_key"], name: "index_object_blobs_on_storage_key", unique: true
    t.index ["updated_at"], name: "index_object_blobs_on_updated_at_when_unreferenced", where: "(referenced = false)"
    t.check_constraint "byte_size IS NULL OR byte_size >= 0", name: "object_blobs_byte_size_non_negative"
  end

  create_table "pipeline_jobs", force: :cascade do |t|
    t.integer "attempt_count", default: 0, null: false
    t.datetime "available_at", null: false
    t.datetime "created_at", null: false
    t.string "dedupe_key", null: false
    t.string "job_type", null: false
    t.string "last_error_class"
    t.text "last_error_message"
    t.datetime "leased_until"
    t.integer "max_attempts", default: 5, null: false
    t.jsonb "payload", default: {}, null: false
    t.string "resource_key", null: false
    t.string "status", default: "queued", null: false
    t.datetime "updated_at", null: false
    t.index ["dedupe_key"], name: "index_pipeline_jobs_on_active_dedupe_key", unique: true, where: "((status)::text = ANY ((ARRAY['queued'::character varying, 'retry_scheduled'::character varying, 'running'::character varying])::text[]))"
    t.index ["resource_key"], name: "index_pipeline_jobs_on_resource_key"
    t.index ["status", "available_at"], name: "index_pipeline_jobs_on_status_and_available_at"
    t.index ["status", "leased_until"], name: "index_pipeline_jobs_on_status_and_lease"
    t.check_constraint "attempt_count >= 0", name: "pipeline_jobs_attempt_count_non_negative"
    t.check_constraint "max_attempts > 0", name: "pipeline_jobs_max_attempts_positive"
    t.check_constraint "status::text = ANY (ARRAY['queued'::character varying, 'retry_scheduled'::character varying, 'running'::character varying, 'completed'::character varying, 'dead_lettered'::character varying]::text[])", name: "pipeline_jobs_status_check"
  end

  add_foreign_key "github_actors", "object_blobs", column: "avatar_blob_id"
end

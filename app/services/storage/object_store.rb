require "aws-sdk-s3"
require "digest"

module Storage
  class ObjectStore
    class BucketConfigurationError < StandardError; end

    DEFAULT_BUCKET = "strongmind-assets"
    DEFAULT_REGION = "us-east-1"

    def self.enabled_by_config?
      ActiveModel::Type::Boolean.new.cast(config_value("OBJECT_STORAGE_ENABLED", default: "true"))
    end

    def self.backend_label
      config_value("OBJECT_STORAGE_ENDPOINT", legacy: "MINIO_ENDPOINT").present? ? "s3_compatible" : "aws_s3"
    end

    def self.bucket_name
      config_value("OBJECT_STORAGE_BUCKET", legacy: "MINIO_BUCKET", default: DEFAULT_BUCKET)
    end

    def self.auto_create_bucket?
      ActiveModel::Type::Boolean.new.cast(config_value("OBJECT_STORAGE_AUTO_CREATE_BUCKET", default: "true"))
    end

    def self.config_value(primary_key, legacy: nil, default: nil)
      ENV[primary_key].presence || (legacy && ENV[legacy].presence) || default
    end

    def initialize(
      client: nil,
      bucket: self.class.bucket_name,
      enabled: self.class.enabled_by_config?,
      auto_create_bucket: self.class.auto_create_bucket?
    )
      @client = client
      @bucket = bucket.presence || raise(ArgumentError, "Object storage bucket must be configured")
      @enabled = enabled
      @auto_create_bucket = auto_create_bucket
      @bucket_ensured = false
    end

    def enabled?
      @enabled
    end

    def upsert_blob!(storage_key:, body:, source_url:, etag:, content_type:)
      ensure_bucket!
      client.put_object(bucket:, key: storage_key, body:, content_type:)

      blob = ObjectBlob.find_or_initialize_by(storage_key:)
      blob.assign_attributes(
        bucket:,
        source_url:,
        content_sha256: Digest::SHA256.hexdigest(body),
        etag:,
        content_type:,
        byte_size: body.bytesize,
        fetched_at: Time.current,
        last_accessed_at: Time.current,
        referenced: true
      )
      blob.save!
      blob
    end

    def delete_blob!(blob)
      client.delete_object(bucket: blob.bucket, key: blob.storage_key)
      blob.destroy!
    end

    private

    attr_reader :bucket, :auto_create_bucket

    def client
      @client ||= default_client
    end

    def default_client
      Aws::S3::Client.new(**client_options)
    end

    def client_options
      endpoint = self.class.config_value("OBJECT_STORAGE_ENDPOINT", legacy: "MINIO_ENDPOINT")
      access_key_id = self.class.config_value("OBJECT_STORAGE_ACCESS_KEY", legacy: "MINIO_ACCESS_KEY")
      secret_access_key = self.class.config_value("OBJECT_STORAGE_SECRET_KEY", legacy: "MINIO_SECRET_KEY")

      if access_key_id.present? ^ secret_access_key.present?
        raise ArgumentError, "Object storage access key and secret key must be configured together"
      end

      {
        access_key_id:,
        secret_access_key:,
        endpoint:,
        region: self.class.config_value("OBJECT_STORAGE_REGION", default: DEFAULT_REGION),
        force_path_style: ActiveModel::Type::Boolean.new.cast(
          self.class.config_value("OBJECT_STORAGE_FORCE_PATH_STYLE", default: "true")
        )
      }.compact
    end

    def ensure_bucket!
      return if @bucket_ensured

      client.head_bucket(bucket:)
      @bucket_ensured = true
    rescue Aws::S3::Errors::NotFound, Aws::S3::Errors::NoSuchBucket
      raise unless auto_create_bucket

      create_bucket!
    end

    def create_bucket!
      client.create_bucket(bucket:)
      @bucket_ensured = true
    rescue Aws::S3::Errors::BucketAlreadyOwnedByYou
      @bucket_ensured = true
    rescue Aws::S3::Errors::BucketAlreadyExists
      raise BucketConfigurationError,
        "Object storage bucket #{bucket} already exists outside this account or region; configure an existing bucket and disable auto creation"
    end
  end
end

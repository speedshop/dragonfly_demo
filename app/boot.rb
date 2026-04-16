# frozen_string_literal: true

require "digest"
require "json"
require "redis"
require "securerandom"
require "sidekiq"
require "socket"
require "time"

module MigrationLab
  module_function

  def app_name
    ENV.fetch("APP_NAME", "sidekiq-dragonfly-migration-lab")
  end

  def active_backend
    ENV.fetch("ACTIVE_BACKEND", "unknown")
  end

  def queue_redis_url
    ENV.fetch("QUEUE_REDIS_URL")
  end

  def state_redis_url
    ENV.fetch("STATE_REDIS_URL")
  end

  def queue_redis_config
    {
      url: queue_redis_url,
      network_timeout: 5,
      pool_timeout: 5,
      size: Integer(ENV.fetch("WORKER_CONCURRENCY", "12")) + 4
    }
  end

  def state_redis
    @state_redis ||= Redis.new(url: state_redis_url, reconnect_attempts: 2, timeout: 5)
  end

  def state_mutation_list_limit
    Integer(ENV.fetch("STATE_MUTATION_LIST_LIMIT", "250"))
  end

  def log(event, extra = {})
    puts JSON.generate(
      {
        ts: Time.now.utc.iso8601(3),
        app: app_name,
        backend: active_backend,
        queue_redis_url: queue_redis_url,
        state_redis_url: state_redis_url,
        host: Socket.gethostname,
        event: event
      }.merge(extra)
    )
  end

  def fake_payload(source: "producer")
    {
      "trace_id" => SecureRandom.uuid,
      "source" => source,
      "tenant" => %w[acme globex initech umbrella wonka starlabs].sample,
      "seed" => SecureRandom.hex(12),
      "hash_iterations" => rand(5_000..14_000),
      "sleep_ms" => rand(20..120),
      "created_at" => Time.now.utc.iso8601(3)
    }
  end

  def mutate_state(job:, jid:, payload:, mode:)
    timestamp = Time.now.utc.iso8601(3)
    mutation_seq = state_redis.incr("demo:state:mutation_seq")
    state_redis.pipelined do |redis|
      redis.hincrby("demo:metrics:jobs", "#{active_backend}:processed", 1)
      redis.hincrby("demo:metrics:jobs", "#{job}", 1)
      redis.hincrby("demo:tenant:#{payload.fetch("tenant")}", "processed", 1)
      redis.zadd("demo:tenant:last_seen", Time.now.to_f, payload.fetch("tenant"))
      redis.lpush(
        "demo:recent_jobs",
        JSON.generate(
          trace_id: payload.fetch("trace_id"),
          job: job,
          jid: jid,
          backend: active_backend,
          mode: mode,
          processed_at: timestamp
        )
      )
      redis.ltrim("demo:recent_jobs", 0, state_mutation_list_limit - 1)
      redis.setex(
        "demo:trace:#{payload.fetch("trace_id")}",
        900,
        JSON.generate(job: job, backend: active_backend, jid: jid, processed_at: timestamp)
      )
      redis.set("demo:last_processed_backend", active_backend)
      redis.set("demo:last_processed_trace_id", payload.fetch("trace_id"))
      redis.set("demo:last_processed_at", timestamp)
      redis.set("demo:last_mutation_seq", mutation_seq)
    end
    mutation_seq
  end

  def write_producer_heartbeat(cycle)
    state_redis.pipelined do |redis|
      redis.setex("demo:producer:heartbeat:#{active_backend}", 30, Time.now.utc.iso8601(3))
      redis.set("demo:producer:last_cycle:#{active_backend}", cycle)
    end
  end
end

Sidekiq.configure_client do |config|
  config.redis = MigrationLab.queue_redis_config
end

Sidekiq.configure_server do |config|
  config.redis = MigrationLab.queue_redis_config
end

Dir[File.expand_path("jobs/*.rb", __dir__)].sort.each do |file|
  require file
end

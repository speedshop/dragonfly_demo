# frozen_string_literal: true

require "json"
require "optparse"
require "redis"
require "sidekiq"
require "sidekiq/api"
require "time"

module DemoSupport
  module_function

  def parse_options(argv, defaults = {})
    options = defaults.dup
    parser = OptionParser.new do |opts|
      opts.on("--queue-url URL") { |value| options[:queue_url] = value }
      opts.on("--state-url URL") { |value| options[:state_url] = value }
      opts.on("--source-url URL") { |value| options[:source_url] = value }
      opts.on("--dest-url URL") { |value| options[:dest_url] = value }
      opts.on("--megabytes N", Integer) { |value| options[:megabytes] = value }
      opts.on("--timeout N", Integer) { |value| options[:timeout] = value }
      opts.on("--baseline N", Integer) { |value| options[:baseline] = value }
      opts.on("--format FORMAT") { |value| options[:format] = value }
    end
    parser.parse!(argv)
    options
  end

  def queue_report(url)
    Sidekiq.logger.level = Logger::WARN if Sidekiq.respond_to?(:logger) && Sidekiq.logger
    Sidekiq.configure_client { |config| config.redis = { url: url, size: 5, network_timeout: 5, pool_timeout: 5 } }
    stats = Sidekiq::Stats.new

    workers = Sidekiq::Workers.new.size
    scheduled = Sidekiq::ScheduledSet.new.size
    retries = Sidekiq::RetrySet.new.size

    {
      generated_at: Time.now.utc.iso8601,
      queue_url: url,
      processed: stats.processed,
      failed: stats.failed,
      enqueued: stats.enqueued,
      busy: workers,
      scheduled: scheduled,
      retries: retries,
      dead: Sidekiq::DeadSet.new.size,
      process_count: Sidekiq::ProcessSet.new.size,
      safe_to_cutover: stats.enqueued.zero? && workers.zero? && scheduled.zero? && retries.zero?
    }
  end

  def state_report(url)
    redis = redis_for(url)
    info = redis.info("memory")
    {
      generated_at: Time.now.utc.iso8601,
      state_url: url,
      dbsize: redis.dbsize,
      used_memory: info.fetch("used_memory", 0).to_i,
      used_memory_human: info.fetch("used_memory_human", "0B"),
      seed_complete: redis.get("demo:seed:complete") == "1",
      seed_target_mb: redis.get("demo:seed:target_mb").to_i,
      seeded_bytes: redis.get("demo:seed:bytes").to_i,
      seeded_blob_count: redis.get("demo:seed:blob_count").to_i,
      mutation_seq: redis.get("demo:state:mutation_seq").to_i,
      last_processed_backend: redis.get("demo:last_processed_backend"),
      last_processed_at: redis.get("demo:last_processed_at")
    }
  end

  def compare_state(source_url, dest_url)
    source = state_report(source_url)
    dest = state_report(dest_url)
    target_bytes = [source[:seeded_bytes], 1].max
    target_blobs = [source[:seeded_blob_count], 1].max

    byte_ratio = [dest[:seeded_bytes].to_f / target_bytes, 1.0].min
    blob_ratio = [dest[:seeded_blob_count].to_f / target_blobs, 1.0].min
    mutation_gap = source[:mutation_seq] - dest[:mutation_seq]

    {
      generated_at: Time.now.utc.iso8601,
      source: source,
      dest: dest,
      copy_ratio: [byte_ratio, blob_ratio].min.round(4),
      mutation_gap: mutation_gap,
      seed_copied: dest[:seed_complete] && dest[:seeded_blob_count] >= source[:seeded_blob_count] && dest[:seeded_bytes] >= source[:seeded_bytes],
      caught_up: dest[:seed_complete] && dest[:seeded_blob_count] == source[:seeded_blob_count] && dest[:seeded_bytes] == source[:seeded_bytes] && mutation_gap.zero?
    }
  end

  def redis_for(url)
    Redis.new(url: url, reconnect_attempts: 2, timeout: 5)
  end

  def emit(report, format)
    case format
    when "shell"
      flatten(report).sort.each do |key, value|
        puts "#{key}=#{value}"
      end
    else
      puts JSON.pretty_generate(report)
    end
  end

  def flatten(object, prefix = nil, result = {})
    case object
    when Hash
      object.each do |key, value|
        flatten(value, [prefix, key].compact.join("_"), result)
      end
    else
      result[prefix] = object
    end
    result
  end
end

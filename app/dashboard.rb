# frozen_string_literal: true

require "erb"
require "sidekiq/api"

module MigrationLab
  class Dashboard
    TEMPLATE = ERB.new(<<~HTML)
      <!DOCTYPE html>
      <html lang="en">
        <head>
          <meta charset="utf-8">
          <meta name="viewport" content="width=device-width, initial-scale=1">
          <title>Migration Lab</title>
          <style>
            body { font-family: Inter, system-ui, sans-serif; max-width: 900px; margin: 2rem auto; padding: 0 1rem; background: #0f172a; color: #f8fafc; }
            .card { background: #1e293b; border-radius: 12px; padding: 1rem 1.25rem; margin-bottom: 1rem; }
            code { background: #020617; padding: 0.15rem 0.35rem; border-radius: 6px; }
          </style>
        </head>
        <body>
          <h1>Sidekiq → Dragonfly migration lab</h1>
          <div class="card">
            <div><strong>Active backend:</strong> <code><%= active_backend %></code></div>
            <div><strong>Queue Redis:</strong> <code><%= queue_redis_url %></code></div>
            <div><strong>State Redis:</strong> <code><%= state_redis_url %></code></div>
            <div><strong>Processed:</strong> <%= processed %></div>
            <div><strong>Enqueued:</strong> <%= enqueued %></div>
            <div><strong>Busy:</strong> <%= busy %></div>
          </div>
          <div class="card">
            Use <code>./bin/run_demo.fish</code> for the full pre-copy + switchover demo.
          </div>
        </body>
      </html>
    HTML

    def call(_env)
      stats = Sidekiq::Stats.new
      body = TEMPLATE.result_with_hash(
        active_backend: MigrationLab.active_backend,
        queue_redis_url: MigrationLab.queue_redis_url,
        state_redis_url: MigrationLab.state_redis_url,
        processed: stats.processed,
        enqueued: stats.enqueued,
        busy: stats.workers_size
      )
      [200, { "content-type" => "text/html; charset=utf-8" }, [body]]
    end
  end
end

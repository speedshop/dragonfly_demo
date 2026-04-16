# frozen_string_literal: true

require_relative "boot"

interval = Integer(ENV.fetch("PRODUCER_INTERVAL_MS", "35")) / 1000.0
burst_every = Integer(ENV.fetch("PRODUCER_BURST_EVERY", "50"))
burst_size = Integer(ENV.fetch("PRODUCER_BURST_SIZE", "6"))

MigrationLab.log(
  "producer_booted",
  interval_seconds: interval,
  burst_every: burst_every,
  burst_size: burst_size
)

stop = false
%w[INT TERM].each do |signal_name|
  Signal.trap(signal_name) do
    stop = true
    MigrationLab.log("producer_stopping", signal: signal_name)
  end
end

def enqueue_one
  payload = MigrationLab.fake_payload
  if rand < 0.35
    ["CpuJob", "critical", CpuJob.perform_async(payload)]
  else
    ["IoJob", "default", IoJob.perform_async(payload)]
  end
end

cycle = 0
until stop
  begin
    cycle += 1
    job, queue, jid = enqueue_one
    MigrationLab.log("job_enqueued", cycle: cycle, job: job, queue: queue, jid: jid)

    if (cycle % burst_every).zero?
      burst_size.times { enqueue_one }
      MigrationLab.log("burst_enqueued", cycle: cycle, burst_size: burst_size)
    end

    MigrationLab.write_producer_heartbeat(cycle) if (cycle % 10).zero?
    sleep(interval)
  rescue StandardError => e
    MigrationLab.log("producer_error", error_class: e.class.name, message: e.message)
    sleep(1)
  end
end

MigrationLab.log("producer_stopped")

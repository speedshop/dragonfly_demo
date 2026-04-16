# frozen_string_literal: true

class IoJob
  include Sidekiq::Job

  sidekiq_options queue: "default", retry: false

  def perform(payload = {})
    sleep(Integer(payload.fetch("sleep_ms", 50)) / 1000.0)
    mutation_seq = MigrationLab.mutate_state(job: self.class.name, jid: jid, payload: payload, mode: "io")

    MigrationLab.log(
      "job_completed",
      job: self.class.name,
      jid: jid,
      queue: "default",
      trace_id: payload["trace_id"],
      tenant: payload["tenant"],
      mutation_seq: mutation_seq
    )
  end
end

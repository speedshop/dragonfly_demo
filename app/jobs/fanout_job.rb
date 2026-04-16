# frozen_string_literal: true

class FanoutJob
  include Sidekiq::Job

  sidekiq_options queue: "default", retry: false

  def perform(payload = {})
    mutation_seq = MigrationLab.mutate_state(job: self.class.name, jid: jid, payload: payload, mode: "fanout")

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

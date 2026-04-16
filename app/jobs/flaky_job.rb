# frozen_string_literal: true

class FlakyJob
  include Sidekiq::Job

  sidekiq_options queue: "low", retry: false

  def perform(payload = {})
    mutation_seq = MigrationLab.mutate_state(job: self.class.name, jid: jid, payload: payload, mode: "aux")

    MigrationLab.log(
      "job_completed",
      job: self.class.name,
      jid: jid,
      queue: "low",
      trace_id: payload["trace_id"],
      tenant: payload["tenant"],
      mutation_seq: mutation_seq
    )
  end
end

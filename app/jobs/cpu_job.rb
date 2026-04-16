# frozen_string_literal: true

class CpuJob
  include Sidekiq::Job

  sidekiq_options queue: "critical", retry: false

  def perform(payload = {})
    iterations = Integer(payload.fetch("hash_iterations", 9_000))
    digest = payload.fetch("seed", SecureRandom.hex(12))

    iterations.times do
      digest = Digest::SHA256.hexdigest(digest)
    end

    mutation_seq = MigrationLab.mutate_state(job: self.class.name, jid: jid, payload: payload, mode: "cpu")

    MigrationLab.log(
      "job_completed",
      job: self.class.name,
      jid: jid,
      queue: "critical",
      trace_id: payload["trace_id"],
      tenant: payload["tenant"],
      mutation_seq: mutation_seq,
      digest_prefix: digest[0, 12]
    )
  end
end

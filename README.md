# dragonfly_demo

A Dockerized demo of a **Redis → Dragonfly** migration strategy for a generic Rails app:

- **pre-copy where useful**
- **explicit switchover where correctness matters**

This repo is intentionally not Bento-specific. It models a more general Rails shape:

1. a **queue Redis** used by Sidekiq
2. a **state Redis** used for non-queue application data
3. a **new Dragonfly world** ready to take over both roles

During the demo:

- the old app starts on Redis
- Sidekiq is actively processing fake work
- ~1GB of fake app-state is loaded into the old state Redis
- RedisShake pre-copies that state into Dragonfly
- the old producer is paused
- old Sidekiq work is drained
- the script waits for the state copy to fully catch up
- workers/producers are started on Dragonfly
- the old Redis services are stood down

The whole thing is designed to run as a single command and finish in well under 5 minutes.

## Requirements

- Docker
- Docker Compose
- fish shell

## How to run it

```bash
cp .env.example .env
./bin/run_demo.fish
```

That command will:

1. build the app image
2. boot Redis + Dragonfly containers
3. seed the old state Redis
4. start the old Sidekiq world
5. run RedisShake for pre-copy
6. perform the explicit cutover
7. print a timing summary
8. write a machine-readable report to `tmp/demo-report.json`

## Optional tuning

Smaller run:

```bash
DEMO_DATA_MB=256 ./bin/run_demo.fish
```

Useful env vars from `.env.example`:

- `DEMO_DATA_MB`
- `PRODUCER_INTERVAL_MS`
- `PRODUCER_BURST_EVERY`
- `PRODUCER_BURST_SIZE`
- `WORKER_CONCURRENCY`
- `STATE_MUTATION_LIST_LIMIT`

## What the demo is showing

This repo separates Redis usage into two broad categories.

### 1. Queue/coordination Redis
Used by Sidekiq workers and producers.

This is **not** live-mirrored during cutover. Instead the demo does a controlled stop/drain/switch. That matches the safer pattern for real Rails apps where queue correctness matters.

### 2. App-state Redis
Used for large, mutable, non-queue data.

This **is** pre-copied into Dragonfly with RedisShake using `scan_reader + ksn`, then brought fully in sync before cutover completes.

## What gets measured

The demo prints:

- **pre-copy seeded** — time until the app-state pre-copy is fully copied
- **queue drain** — time to stop new old-world work and drain old queue ownership
- **hard downtime** — time from old worker stop until Dragonfly-backed processing is confirmed
- **cutover total** — total switchover window
- **demo total** — full run time

It also prints:

- a **state sync snapshot at cutover**
- a **final Dragonfly state snapshot after cutover**
- a final Dragonfly queue snapshot

## Full-run result observed

I validated the full default run with:

- `DEMO_DATA_MB=1024`
- one-command execution via `./bin/run_demo.fish`

Observed result on this machine:

- demo completed successfully end-to-end
- total demo time: **~17.43s**
- pre-copy seeded: **~1.39s**
- queue drain: **~2.84s**
- hard downtime: **~12.19s**
- cutover total: **~15.02s**
- source Redis memory at cutover: **~1.25G**
- Dragonfly memory at cutover: **~898MiB**
- old Redis services were stopped at the end of the run

Notes on that result:

- This demo is intentionally favorable: local Docker, synthetic workload, and a tightly-scoped data model.
- A real production Rails app will usually have more network latency, more uneven key sizes, and more operational coordination.
- Still, the result is useful because it demonstrates the **shape** of the migration and where the unavoidable downtime actually is.

## Files you’ll care about

- `bin/run_demo.fish` — the one-command orchestrator
- `compose.yml` — the entire Docker world
- `config/redisshake/state-shake.toml` — RedisShake config for pre-copying state Redis
- `bin/seed_state` — seeds the old Redis state dataset
- `bin/queue_report` — inspects Sidekiq queue state
- `bin/state_report` — inspects app-state Redis/Dragonfly state
- `bin/compare_state_copy` — compares old state Redis vs new Dragonfly state

## Learnings for a real Rails migration

These are the main lessons from building and validating this demo.

### 1. Don’t treat all Redis usage the same
In a real Rails app, Redis often does multiple jobs:

- Sidekiq queues and scheduling
- cache-like app state
- rate limiting / locks / feature flags
- ActionCable pubsub
- uniqueness or deduplication state

Those categories should not all be migrated with the same tactic.

### 2. Pre-copy is best for app-state, not queue ownership
Pre-copy worked well here for the large state Redis. It is a reasonable pattern for:

- strings / hashes / sets / sorted sets
- app state where continuity matters
- data that benefits from being mostly warmed in Dragonfly before cutover

But for Sidekiq queue ownership, a live mirror is much harder to reason about correctly.

### 3. Sidekiq usually wants an explicit cutover
For a generic Rails app using Sidekiq, the safer pattern is usually:

1. stop new enqueueing to the old backend
2. drain old workers
3. stop old workers
4. verify queue/scheduled/retry state
5. point workers/producers at the new backend
6. resume processing

That is the core pattern this demo models.

### 4. Accept that some hard downtime may still be the simplest safe option
The important thing is not “zero downtime at all costs.” The important thing is a migration you can explain and verify.

This demo’s measured downtime is the period between:

- old worker stop
- first confirmed processing on Dragonfly

That is often the cleanest operational definition of cutover downtime for a queue-backed Rails app.

### 5. ActionCable/pubsub usually wants a restart-style cutover
This repo doesn’t model ActionCable directly, but the lesson still applies:

- pubsub doesn’t meaningfully “drain” the way queues do
- trying to run old and new pubsub backends at once often creates partial visibility bugs

For many Rails apps, a coordinated reconnect/restart cutover is safer.

### 6. Measure state parity before declaring victory
A migration should have explicit checks for things like:

- key counts
- copied bytes / memory footprint
- mutation lag or sequence gap
- queue emptiness / worker busy count

This demo waits for full state catch-up before switching. In a real system, you want equivalent preflight checks.

### 7. Dragonfly memory behavior may differ from Redis
In the validated full run, Dragonfly held the copied 1GB-ish dataset in noticeably less memory than Redis.

That is encouraging, but don’t overgeneralize from one workload. Real production datasets may differ depending on:

- key shape
- value sizes
- expiration patterns
- data structure mix
- fragmentation behavior

Benchmark your own workload.

### 8. RedisShake has tradeoffs when PSYNC is unavailable
This demo uses RedisShake in a scan-based mode with keyspace notifications because that matches the “pre-copy where useful” story.

For real migrations, remember:

- PSYNC-based replication is preferable when available
- scan + KSN is more operationally delicate
- source write pressure matters
- you need to understand notification coverage and failure modes

Use it where it helps, not as a blanket answer for every Redis role.

### 9. Practice the cutover as an operational drill
The biggest value of a demo like this is not the code. It’s the runbook rehearsal:

- what gets paused first
- what gets drained
- what gets verified
- what marks downtime start and end
- what signals success
- what gets shut down last

That’s the real thing you want to have confidence in before touching production.

## Cleanup

To stop and remove everything manually:

```bash
docker compose down -v --remove-orphans
```

## License

MIT

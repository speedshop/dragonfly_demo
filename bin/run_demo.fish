#!/usr/bin/env fish

set -l repo_dir (cd (dirname (status --current-filename))/.. && pwd)
cd $repo_dir

set -l queue_old redis://redis-queue-old:6379/0
set -l queue_new redis://dragonfly-queue-new:6379/0
set -l state_old redis://redis-state-old:6379/0
set -l state_new redis://dragonfly-state-new:6379/0
set -l demo_data_mb (set -q DEMO_DATA_MB; and echo $DEMO_DATA_MB; or echo 1024)

function have_gum
    command -sq gum
end

function say --argument-names message
    if have_gum
        gum style --foreground 212 --bold $message
    else
        echo $message
    end
end

function substep --argument-names message
    if have_gum
        gum style --foreground 246 $message
    else
        echo "  $message"
    end
end

function fail --argument-names message
    echo $message >&2
    exit 1
end

function value_for --argument-names key
    set -l lines $argv[2..-1]
    printf '%s\n' $lines | string match -r "^$key=.*" | string replace -r "^$key=" ""
end

function now_float
    docker compose exec -T toolbox ruby -e 'printf("%.3f", Process.clock_gettime(Process::CLOCK_REALTIME))'
end

function queue_report_shell --argument-names url
    docker compose exec -T toolbox env QUEUE_REDIS_URL=$url bundle exec ruby bin/queue_report --format shell
end

function state_compare_shell --argument-names source_url dest_url
    docker compose exec -T toolbox env SOURCE_STATE_URL=$source_url DEST_STATE_URL=$dest_url bundle exec ruby bin/compare_state_copy --format shell
end

function state_report_shell --argument-names url
    docker compose exec -T toolbox env STATE_REDIS_URL=$url bundle exec ruby bin/state_report --format shell
end

say "Resetting demo containers and volumes"
docker compose down -v --remove-orphans >/dev/null 2>&1

say "Building the demo image"
docker compose build >/dev/null 2>&1 || fail "failed to build demo image"

say "Booting the demo world"
docker compose up -d toolbox redis-queue-old redis-state-old dragonfly-queue-new dragonfly-state-new worker-old producer-old >/dev/null 2>&1 || fail "failed to boot demo world"

say "Seeding ~$demo_data_mb MB of fake app state into old Redis"
docker compose exec -T toolbox env STATE_REDIS_URL=$state_old DEMO_DATA_MB=$demo_data_mb bundle exec ruby bin/seed_state --megabytes $demo_data_mb || fail "failed to seed state"

say "Letting the old world hum for a few seconds"
sleep 5

say "Starting RedisShake pre-copy for state Redis → Dragonfly"
set -l precopy_started_at (now_float)
docker compose up -d redisshake-state >/dev/null 2>&1 || fail "failed to start RedisShake"

set -l copy_ratio 0
while true
    set -l compare_lines (state_compare_shell $state_old $state_new)
    set copy_ratio (value_for copy_ratio $compare_lines)
    set -l mutation_gap (value_for mutation_gap $compare_lines)
    set -l seed_copied (value_for seed_copied $compare_lines)
    substep "pre-copy ratio=$copy_ratio mutation_gap=$mutation_gap"
    if test "$seed_copied" = "true"
        break
    end
    sleep 2
end
set -l precopy_seed_finished_at (now_float)

say "Beginning explicit switchover"
set -l cutover_started_at (now_float)

substep "Pausing old producer"
docker compose stop producer-old >/dev/null 2>&1 || fail "failed to stop old producer"

substep "Draining old Sidekiq queues"
while true
    set -l queue_lines (queue_report_shell $queue_old)
    set -l enqueued (value_for enqueued $queue_lines)
    set -l busy (value_for busy $queue_lines)
    set -l safe_to_cutover (value_for safe_to_cutover $queue_lines)
    substep "old queue enqueued=$enqueued busy=$busy"
    if test "$safe_to_cutover" = "true"
        break
    end
    sleep 2
end

substep "Stopping old worker"
docker compose stop worker-old >/dev/null 2>&1 || fail "failed to stop old worker"
set -l hard_downtime_started_at (now_float)

substep "Waiting for final state sync catch-up"
set -l precutover_state_compare
while true
    set -l compare_lines (state_compare_shell $state_old $state_new)
    set -l caught_up (value_for caught_up $compare_lines)
    set -l mutation_gap (value_for mutation_gap $compare_lines)
    substep "final catch-up mutation_gap=$mutation_gap"
    if test "$caught_up" = "true"
        set precutover_state_compare $compare_lines
        break
    end
    sleep 1
end
set -l state_caught_up_at (now_float)

substep "Stopping RedisShake"
docker compose stop redisshake-state >/dev/null 2>&1 || fail "failed to stop RedisShake"

substep "Starting Dragonfly-backed worker + producer"
set -l new_baseline_state_lines (state_report_shell $state_new)
set -l new_baseline_mutation_seq (value_for mutation_seq $new_baseline_state_lines)
docker compose up -d worker-new producer-new >/dev/null 2>&1 || fail "failed to start Dragonfly app services"

while true
    set -l new_queue_lines (queue_report_shell $queue_new)
    set -l new_enqueued (value_for enqueued $new_queue_lines)
    set -l new_busy (value_for busy $new_queue_lines)
    set -l new_state_lines (state_report_shell $state_new)
    set -l last_backend (value_for last_processed_backend $new_state_lines)
    set -l new_mutation_seq (value_for mutation_seq $new_state_lines)
    substep "new queue enqueued=$new_enqueued busy=$new_busy last_backend=$last_backend mutation_seq=$new_mutation_seq"
    if test "$last_backend" = "new"
        if test $new_mutation_seq -gt $new_baseline_mutation_seq
            break
        end
    end
    sleep 1
end
set -l hard_downtime_ended_at (now_float)

set -l final_new_queue (queue_report_shell $queue_new)
set -l final_new_state (state_report_shell $state_new)

substep "Standing down old Redis services"
docker compose stop redis-queue-old redis-state-old >/dev/null 2>&1 || fail "failed to stop old Redis services"
set -l demo_finished_at (now_float)

set -l precopy_seed_seconds (math "$precopy_seed_finished_at - $precopy_started_at")
set -l drain_seconds (math "$hard_downtime_started_at - $cutover_started_at")
set -l hard_downtime_seconds (math "$hard_downtime_ended_at - $hard_downtime_started_at")
set -l cutover_seconds (math "$hard_downtime_ended_at - $cutover_started_at")
set -l total_seconds (math "$demo_finished_at - $precopy_started_at")
set -l source_memory_human (value_for source_used_memory_human $precutover_state_compare)
set -l dest_memory_human (value_for dest_used_memory_human $precutover_state_compare)
set -l seeded_bytes (value_for source_seeded_bytes $precutover_state_compare)
set -l seeded_blob_count (value_for source_seeded_blob_count $precutover_state_compare)

mkdir -p tmp
printf '{\n  "demo_data_mb": %s,\n  "seeded_bytes": %s,\n  "seeded_blob_count": %s,\n  "source_memory_human_at_cutover": "%s",\n  "dragonfly_memory_human_at_cutover": "%s",\n  "precopy_seed_seconds": %.3f,\n  "drain_seconds": %.3f,\n  "hard_downtime_seconds": %.3f,\n  "cutover_seconds": %.3f,\n  "total_seconds": %.3f\n}\n' \
  $demo_data_mb $seeded_bytes $seeded_blob_count $source_memory_human $dest_memory_human $precopy_seed_seconds $drain_seconds $hard_downtime_seconds $cutover_seconds $total_seconds > tmp/demo-report.json

say "Demo complete"
substep "pre-copy seeded  : $precopy_seed_seconds s"
substep "queue drain      : $drain_seconds s"
substep "hard downtime    : $hard_downtime_seconds s"
substep "cutover total    : $cutover_seconds s"
substep "demo total       : $total_seconds s"
substep "report           : tmp/demo-report.json"

say "Final Dragonfly queue snapshot"
printf '%s\n' $final_new_queue

say "State sync snapshot at cutover"
printf '%s\n' $precutover_state_compare

say "Final Dragonfly state snapshot"
printf '%s\n' $final_new_state

say "Remaining services"
docker compose ps

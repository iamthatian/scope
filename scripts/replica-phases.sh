# Shared fixture phases. Each invocation opens a fresh process.
run_peer A seed
run_peer A send
run_peer B receive
run_peer A retry
for side in A B; do
  run_peer "$side" offline
  run_peer "$side" send
  run_peer "$side" retry
done
for side in A B; do
  run_peer "$side" receive
done
for side in A B; do
  run_peer "$side" verify
done

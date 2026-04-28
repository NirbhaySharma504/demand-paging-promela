#!/usr/bin/env bash
# Run SPIN verification for every LTL property in demand_paging.pml
# and dump per-property logs into ./logs/.

set -e
mkdir -p logs

MODEL=demand_paging.pml
SAFETY_PROPS=(no_alias pt_frame_sync single_load fifo_inv)
LIVENESS_PROPS=(fault_progress)

echo "==> spin -a $MODEL"
spin -a "$MODEL" > /dev/null

echo "==> compiling pan.c"
cc -O2 -o pan pan.c

run_prop () {
    local name=$1
    local extra_flags=$2
    echo
    echo "=========================================="
    echo "Verifying $name  (flags: $extra_flags)"
    echo "=========================================="
    ./pan -a -m1000000 -w28 $extra_flags -N "$name" 2>&1 | tee "logs/${name}.txt" \
        | grep -E "errors:|max search|stored$|transitions"
}

for p in "${SAFETY_PROPS[@]}"; do
    run_prop "$p" ""
done

for p in "${LIVENESS_PROPS[@]}"; do
    # -f enables weak-fairness for liveness checking
    run_prop "$p" "-f"
done

echo
echo "==> done.  Per-property logs are in ./logs/"
echo "   summary:"
for f in logs/*.txt; do
    line=$(grep "errors:" "$f" | head -1)
    printf "   %-22s %s\n" "$(basename "$f")" "$line"
done

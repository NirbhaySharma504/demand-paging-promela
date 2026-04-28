#!/usr/bin/env bash
# SPIN verification driver for demand_paging.pml
# Runs every LTL property, writes per-property logs, and prints a tabular summary.

set -e
mkdir -p logs

MODEL=demand_paging.pml
SAFETY_PROPS=(no_alias pt_frame_sync single_load fifo_inv)
LIVENESS_PROPS=(fault_progress)
ALL_PROPS=("${SAFETY_PROPS[@]}" "${LIVENESS_PROPS[@]}")

RESULT_FILE=verification_results.txt

# ---------- color setup (true-color, bypasses terminal theme palette) ----------
if [[ -t 1 ]]; then
    # 24-bit truecolor escapes: \033[38;2;R;G;Bm
    HEADER=$'\033[1;38;2;120;220;255m'   # bright cyan/teal — banner titles
    LTL=$'\033[1;38;2;240;200;90m'       # warm gold — "pan: ltl formula …"
    STATS=$'\033[38;2;130;230;160m'      # mint green — state/transition counts
    DEPTH=$'\033[38;2;180;230;140m'      # lime — depth reached
    OK=$'\033[1;38;2;100;230;130m'       # bright green — errors: 0
    FAIL=$'\033[1;38;2;255;90;90m'       # bright red — errors: ≥1
    KEY=$'\033[38;2;200;200;230m'        # soft white — keywords
    DIVIDER=$'\033[38;2;90;120;160m'     # muted blue — banner rules
    DIMC=$'\033[38;2;130;130;140m'       # gray — version/quiet info
    RESET=$'\033[0m'
else
    HEADER= LTL= STATS= DEPTH= OK= FAIL= KEY= DIVIDER= DIMC= RESET=
fi

colorize() {
    if [[ -z "$RESET" ]]; then
        cat
        return
    fi
    sed -E \
        -e "s/^(  Checking: .*)$/${HEADER}\1${RESET}/" \
        -e "s/^(={10,}|-{10,})$/${DIVIDER}\1${RESET}/" \
        -e "s/^(--+)$/${DIVIDER}\1${RESET}/" \
        -e "s/(pan: ltl formula [A-Za-z_][A-Za-z0-9_]*)/${LTL}\1${RESET}/" \
        -e "s/(errors: 0)/${OK}\1${RESET}/g" \
        -e "s/(errors: [1-9][0-9]*)/${FAIL}\1${RESET}/g" \
        -e "s/(depth reached [0-9,]+)/${DEPTH}\1${RESET}/g" \
        -e "s/^([[:space:]]+[0-9,]+ states, stored.*)$/${STATS}\1${RESET}/" \
        -e "s/^([[:space:]]+[0-9,]+ states, matched.*)$/${STATS}\1${RESET}/" \
        -e "s/^([[:space:]]+[0-9,]+ transitions.*)$/${STATS}\1${RESET}/" \
        -e "s/^(  ALL .*VERIFIED SUCCESSFULLY)$/${OK}\1${RESET}/" \
        -e "s/^([[:space:]]*[0-9]+\/[0-9]+ properties passed.*)$/${FAIL}\1${RESET}/" \
        -e "s/(\(Spin Version[^)]+\))/${DIMC}\1${RESET}/" \
        -e "s/^(unreached in .+)$/${DIMC}\1${RESET}/" \
        -e "s/^(\([0-9]+ of [0-9]+ states\))$/${DIMC}\1${RESET}/" \
        -e "s/^(pan: elapsed time .*)$/${DIMC}\1${RESET}/" \
        -e "s/^(pan: rate .*)$/${DIMC}\1${RESET}/" \
        -e "s/^(hash conflicts:.*)$/${DIMC}\1${RESET}/"
}

banner() {
    echo
    echo "--------------------------------------------"
    echo "  $1"
    echo "--------------------------------------------"
}

big_banner() {
    echo "============================================"
    echo "  $1"
    echo "============================================"
}

# ---------- generate verifier ----------
echo "==> spin -a $MODEL"
spin -a "$MODEL" > /dev/null

echo "==> cc -O2 -o pan pan.c"
cc -O2 -o pan pan.c

# ---------- run each property ----------
run_prop () {
    local name=$1
    local extra_flags=$2
    banner "Checking: $name" | colorize
    ./pan -a -m1000000 -w28 $extra_flags -N "$name" 2>&1 \
        | tee "logs/${name}.txt" \
        | colorize
}

for p in "${SAFETY_PROPS[@]}"; do
    run_prop "$p" ""
done

for p in "${LIVENESS_PROPS[@]}"; do
    run_prop "$p" "-f"
done

# ---------- summary ----------
extract_states () { grep -E "states, stored" "$1" | head -1 | awk '{print $1}'; }
extract_depth  () { grep -E "depth reached"   "$1" | head -1 | sed -E 's/.*depth reached ([0-9,]+).*/\1/'; }
extract_errors () { grep -Eo "errors: [0-9]+"  "$1" | head -1; }
prop_type () {
    case "$1" in
        fault_progress) echo "Liveness" ;;
        *)              echo "Safety"   ;;
    esac
}
fmt_num () { awk -v n="$1" 'BEGIN { printf "%'\''d", n }'; }

{
    echo
    big_banner "SPIN Verification - Demand Paging (FIFO)"
    echo
    printf "  %-18s %-10s %12s %10s   %s\n" "Property" "Type" "States" "Depth" "Result"
    printf "  %-18s %-10s %12s %10s   %s\n" "------------------" "--------" "------------" "----------" "------------"

    pass_count=0
    max_states=0
    for p in "${ALL_PROPS[@]}"; do
        log="logs/${p}.txt"
        raw_states=$(extract_states "$log")
        raw_depth=$(extract_depth "$log")
        err=$(extract_errors "$log")
        type=$(prop_type "$p")

        states_fmt=$(fmt_num "$raw_states")
        depth_fmt=$(fmt_num "${raw_depth//,/}")

        if [[ "$err" == "errors: 0" ]]; then
            mark="ok"
            pass_count=$((pass_count + 1))
            (( raw_states > max_states )) && max_states="$raw_states"
        else
            mark="FAIL"
        fi

        printf "  %-18s %-10s %12s %10s   %-10s %s\n" \
               "$p" "$type" "$states_fmt" "$depth_fmt" "$err" "$mark"
    done

    echo
    total=${#ALL_PROPS[@]}
    if [[ "$pass_count" -eq "$total" ]]; then
        echo "  ALL ${total} PROPERTIES VERIFIED SUCCESSFULLY"
    else
        echo "  ${pass_count}/${total} properties passed"
    fi
    echo "  Total states explored: up to $(fmt_num "$max_states")"
    echo "  $(spin -V 2>/dev/null | head -1)"
    echo
    big_banner "Done. Results saved to: ${RESULT_FILE}"
} | tee "$RESULT_FILE" | colorize

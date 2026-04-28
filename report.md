# Demand Paging with FIFO Page Replacement — SPIN/Promela Verification Report

## 1. Topic and motivation

The system modeled is **demand paging with FIFO page replacement**, a core component of an operating system's virtual memory subsystem. Multiple processes issue accesses to virtual pages; on a miss, a single page-fault handler loads the requested page into a physical frame, evicting an existing one (in FIFO order) when memory is full.

We chose this over the example interrupt-handling system because demand paging exposes a richer set of concurrency properties: page-table consistency, frame ownership, in-flight load coordination, and replacement-policy correctness all interact, and they admit non-trivial liveness as well as safety formulas.

## 2. Configuration

| Parameter | Value | Reason |
|---|---|---|
| `NPROC` | 2 | Smallest count that exhibits inter-process races |
| `NFRAMES` | 2 | Bounded physical memory |
| `NPAGES` | 3 | `NPAGES > NFRAMES` forces eviction; smallest count that does so |
| Replacement | FIFO | Simple, deterministic; sufficient to demonstrate property patterns |

The configuration is deliberately small. The reachable state space is roughly **1.33 million states** — fully exhaustively verified by SPIN in well under a minute on a laptop.

## 3. Modeling approach

### Components (Promela)

- `proctype Process(byte me)` — one instance per simulated process. Loops forever, non-deterministically picking a virtual page (`vp ∈ {0,1,2}`) and either hitting (PTE valid) or faulting (sends `(me, vp)` on `fault_q`, then blocks on `done_ch[me]`).
- `proctype PFHandler()` — a single fault-handler instance. Reads `fault_q`, finds a free frame or evicts the FIFO head, installs the new page, and replies on `done_ch`.
- `init` — initializes shared state (`frames[i].free = true`, `booted = true`) inside one `atomic` block, then spawns the three processes.

### Shared state

- `pt[NPROC]` — per-process page table (`valid[NPAGES]`, `frame[NPAGES]`).
- `frames[NFRAMES]` — frame ownership (`free`, `owner`, `owner_vpage`).
- `fifo[]`, `fifo_count` — FIFO replacement order.
- `loading[NPROC*NPAGES]` — per-PTE in-flight load flag.
- `fault_pending[NPROC]` — process is awaiting service (used by liveness).
- `booted` — gates LTL invariants past the pre-init default state.

### Channels

- `fault_q : [4] of {byte, byte}` — buffered fault requests.
- `done_ch[NPROC] : [1] of {bit}` — per-process wake-up signal.

### Atomicity decisions

The eviction-and-install sequence is wrapped in a single `atomic { … }` block. This was a deliberate fix: an earlier model split the "mark frame free" and "decrement `fifo_count`" steps into separate atomic regions, which left a transient state in which `fifo_count` was off by one — caught by the `fifo_inv` LTL formula during verification (see §6).

The `loading[i] = true` step is also atomic with the preceding `assert(!loading[i])` so the assertion meaningfully guards the state transition.

## 4. Properties

Five LTL formulas are specified at the bottom of `demand_paging.pml`. All are gated on `booted` so they describe steady-state behavior, not the artificial pre-init state.

| ID | Type | Formula (informal) |
|----|------|--------------------|
| **P1 – `no_alias`** | Safety | `[] (booted → no two valid PTEs share the same frame)` |
| **P2 – `pt_frame_sync`** | Safety | `[] (booted → every valid PTE points to a non-free frame whose owner matches that PTE)` |
| **P3 – `single_load`** | Safety | `[] (booted → at most one in-flight load at a time)` |
| **P4 – `fault_progress`** | Liveness (under weak fairness) | `[] ((fault_pending[p] → ◇ ¬fault_pending[p]))` for each process `p` |
| **P5 – `fifo_inv`** | Safety | `[] (booted → fifo_count == count of non-free frames)` |

P1, P2, P5 directly encode the invariants required for the page table and frame pool to be consistent. P3 verifies that the in-flight load protocol is race-free. P4 is a non-trivial liveness property — verifying it required SPIN's weak-fairness flag (`pan -f`) to rule out scheduler-induced starvation.

## 5. Verification results

All five properties verify with **0 errors** under exhaustive search. The negative test (§6) confirms that the properties are not vacuous.

| Property | States stored | Transitions | Depth reached | Errors |
|---|---:|---:|---:|---:|
| `no_alias`        | 1,334,983 | 2,576,980 | 463,594 | **0** |
| `pt_frame_sync`   | 1,334,983 | 2,576,980 | 463,594 | **0** |
| `single_load`     | 1,334,983 | 2,576,980 | 463,594 | **0** |
| `fifo_inv`        | 1,334,983 | 2,576,980 | 463,594 | **0** |
| `fault_progress` (with `-f`) | (visited) | 27,762,241 | 463,614 | **0** |

State-vector size: 128 bytes. Total memory: ~290 MB per run. Search settings: `-m1000000 -w28`.

Per-property SPIN logs are in `logs/`.

## 6. Bug found by verification — and a deliberately reintroduced one

### 6.1 Found during development: transient FIFO-count violation

The first verification run of `fifo_inv` failed at depth 153. The SPIN counterexample (replayed with `spin -t -p`) showed that during eviction, `frames[target].free` was set to `true` and `fifo_count` was not yet decremented in the *same* atomic step — leaving a momentarily observable state in which `fifo_count = 2` but only one frame was non-free.

Although this transient state would have been invisible to a real OS observer, the LTL invariant captured it exactly as written. We addressed it by combining eviction and install into one atomic block. This was a useful demonstration that the property had real diagnostic value.

### 6.2 Negative test: forgetting to invalidate the victim PTE

To confirm that the properties are not vacuously true, we created `demand_paging_buggy.pml` with one line removed: the eviction code no longer sets `pt[victim_proc].valid[victim_vp] = false`. Real OSes have shipped with bugs of this exact shape.

SPIN finds a violation of `pt_frame_sync` after only 66 explored states and 142 transitions:

```
pan:1: assertion violated   (at depth 142)
State-vector 128 byte, depth reached 142, errors: 1
       66 states, stored
```

The full trail is in `logs/buggy_pt_frame_sync.txt`. The counterexample shows the victim process's PTE still claims `valid=true` for a frame whose `owner` field has been overwritten to the new requester.

## 7. Reproducing the verification

```bash
# Install SPIN (macOS): brew install spin
# Linux: apt-get install spin

./verify.sh                       # runs all five properties, writes logs/*.txt
spin -t -p demand_paging.pml      # replay any counterexample (none, in clean run)
```

The script generates `pan.c`, compiles it, and invokes the verifier once per property — using `-f` (weak fairness) for the liveness property.

## 8. Files in this submission

| File | Purpose |
|---|---|
| `demand_paging.pml` | The Promela model and all five LTL formulas (verified clean) |
| `demand_paging_buggy.pml` | Same model with the victim-PTE invalidation removed (negative test) |
| `verify.sh` | Driver script: `spin -a` → `cc` → `./pan` for each property |
| `logs/*.txt` | Per-property verification output |
| `report.md` | This report |

## 9. Discussion

Two observations from this exercise:

1. **State explosion is real but tractable here.** The 1.3M-state space is well within reach for an exhaustive proof at this scale, but bumping `NPROC` to 3 or `NFRAMES` to 4 would push the verification into bitstate hashing or partial-order territory. This is a useful concrete experience of why model-checking research focuses on reduction techniques.

2. **Atomicity granularity is a property, not a detail.** The eviction-bug we found in §6.1 was the model designer's mistake, not the protocol's — but a real OS that decomposed eviction across multiple lock-free operations could produce the same observable trace. SPIN flagged it without us anticipating it, which is the model-checking value proposition in miniature.

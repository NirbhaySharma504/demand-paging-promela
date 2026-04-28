# Demand Paging with FIFO Page Replacement — SPIN/Promela Verification

Formal Verification course project. We model an operating-system **demand-paging** subsystem in Promela and use SPIN to exhaustively verify five LTL properties — four safety, one liveness — covering page-table consistency, frame-allocation race-freedom, FIFO bookkeeping, and progress.

---

## 1. What this project is

When a process accesses a virtual page that isn't currently in physical memory, the OS triggers a *page fault*: a fault handler loads the page into a free frame, evicting an existing one (in FIFO order) when memory is full. This is a genuinely concurrent subsystem — multiple processes fault into a shared frame pool, fault handlers run alongside the processes, and replacement creates eviction-vs-access races.

We model it in [Promela](https://spinroot.com/) and use [SPIN](https://spinroot.com/) (model checker) to prove that the protocol satisfies five formal properties under **all possible interleavings** at our chosen configuration.

### Configuration

| Parameter | Value | Why |
|---|---|---|
| `NPROC` | 2 | Smallest count that exposes inter-process races |
| `NFRAMES` | 2 | Bounded physical memory |
| `NPAGES` | 3 (per process) | `NPAGES > NFRAMES` forces eviction; smallest such value |
| Replacement policy | FIFO | Simple, deterministic |

This gives a reachable state space of ~1.33 million states — comfortably within SPIN's reach for full exhaustive verification.

---

## 2. Files in this directory

| File | Purpose |
|---|---|
| `demand_paging.pml` | The Promela model — components, channels, shared state, and all 5 LTL formulas |
| `demand_paging_buggy.pml` | Same model with one line of correctness removed; used to demonstrate the properties have bite |
| `verify.sh` | Driver script: runs SPIN on every property and writes per-property logs |
| `logs/` | Per-property verification output, including the negative-test result |
| `report.md` | Full writeup (rubric-aligned: components, properties, results, discussion) |
| `README.md` | This file |

---

## 3. The model — what it represents

### Components (Promela `proctype`s)

- **`proctype Process(byte me)`** — one instance per simulated user process. Loops forever, non-deterministically choosing a virtual page (`vp ∈ {0, 1, 2}`). On a hit (`pt[me].valid[vp]`) the access succeeds; on a miss it sends `(me, vp)` on the fault channel, then blocks on its per-process completion channel.
- **`proctype PFHandler()`** — single fault-handler instance. Reads from `fault_q`, finds a free frame or evicts the FIFO head, installs the new page in the chosen frame, then signals the requesting process via `done_ch`.
- **`init`** — initializes shared state and spawns `PFHandler` + two `Process` instances.

### Shared state

- `pt[NPROC]` — per-process page table (`valid[NPAGES]` flags + `frame[NPAGES]` indices)
- `frames[NFRAMES]` — frame pool (each: `free`, `owner`, `owner_vpage`)
- `fifo[]`, `fifo_count` — FIFO replacement queue (head = next eviction victim)
- `loading[NPROC*NPAGES]` — per-PTE in-flight load flag
- `fault_pending[NPROC]` — process is awaiting fault service (used by liveness property)
- `booted` — set true after `init` finishes; LTL invariants are gated on this so they don't spuriously fail at the pre-init default state

### Channels

- `fault_q : [4] of {byte, byte}` — buffered fault requests `(pid, vpage)`
- `done_ch[NPROC] : [1] of {bit}` — per-process wake-up

### Atomicity

The full eviction + install sequence is wrapped in a single `atomic { … }` block. (An earlier model split it across two atomic regions, which left a transient state in which `fifo_count` was off by one — caught by the `fifo_inv` property during development; see §6.)

---

## 4. The five LTL properties

All five are gated on `booted` so they describe steady-state behavior, not the artificial pre-init state.

| ID | Name | Type | What it says (informal) |
|----|------|------|--------------------------|
| **P1** | `no_alias` | safety | No two valid PTEs map to the same physical frame |
| **P2** | `pt_frame_sync` | safety | Every valid PTE points to a non-free frame whose `owner` field agrees with the PTE |
| **P3** | `single_load` | safety | At most one in-flight load at any time (no double-load races) |
| **P4** | `fault_progress` | **liveness** (under weak fairness) | Every issued page fault is eventually serviced |
| **P5** | `fifo_inv` | safety | The FIFO queue length equals the count of non-free frames |

P1, P2, P5 encode the structural invariants that make the page table and frame pool consistent. P3 verifies the in-flight load protocol is race-free. **P4 is the liveness property** — it requires SPIN's weak-fairness flag (`pan -f`) and rules out scheduler-induced starvation.

---

## 5. Verification results

All five properties verify with **0 errors** under exhaustive search.

| Property | Type | States stored | Transitions | Depth reached | Errors |
|---|---|---:|---:|---:|---:|
| `no_alias`        | safety | 1,334,983 | 2,576,980  | 463,594 | **0** |
| `pt_frame_sync`   | safety | 1,334,983 | 2,576,980  | 463,594 | **0** |
| `single_load`     | safety | 1,334,983 | 2,576,980  | 463,594 | **0** |
| `fifo_inv`        | safety | 1,334,983 | 2,576,980  | 463,594 | **0** |
| `fault_progress`  | liveness (`-f`) | (visited) | 27,762,241 | 463,614 | **0** |

State-vector size: 128 bytes. Per-run memory: ~290 MB. Search settings: `-m1000000 -w28`.

Per-property full SPIN logs are in `logs/`.

---

## 6. Bugs found during verification (and a deliberately reintroduced one)

### 6.1 Found while building the model: transient FIFO-count violation

The first run of `fifo_inv` failed at depth 153. SPIN's counterexample (replayed via `spin -t -p`) showed that during eviction, the victim frame was marked free and the FIFO queue was shifted in **separate** atomic regions, leaving a momentary state where `fifo_count = 2` but only one frame was non-free.

This transient would not be observable to a real OS, but the LTL formula caught it exactly as written. We fixed it by combining eviction + install into one atomic block. Useful demonstration that the property has real diagnostic value.

### 6.2 Deliberate negative test: forgetting to invalidate the victim PTE

To confirm the properties aren't vacuously true, we created `demand_paging_buggy.pml` with one line removed: the eviction code no longer sets `pt[victim_proc].valid[victim_vp] = false`. (This is exactly the kind of bug that has shipped in real OS code.)

SPIN flags a violation of `pt_frame_sync` after only 66 states / 142 transitions — almost immediately:

```
pan:1: assertion violated   (at depth 142)
State-vector 128 byte, depth reached 142, errors: 1
       66 states, stored
```

Full trail: `logs/buggy_pt_frame_sync.txt`. The counterexample shows the victim's PTE still claims its page is mapped to a frame whose `owner` field has been overwritten to the new requester.

---

## 7. How to reproduce

### Prerequisites
```bash
# macOS
brew install spin

# Linux
sudo apt-get install spin
```

You also need a C compiler (`cc`) — both macOS Xcode CLT and standard Linux toolchains include one.

### Run all 5 verifications
```bash
./verify.sh
```

This:
1. Translates `demand_paging.pml` to a C verifier (`spin -a → pan.c`)
2. Compiles `pan.c` with `cc`
3. Runs `./pan -a -m1000000 -w28 -N <prop>` for each safety property and `./pan -a -f -N fault_progress` for the liveness property (with weak fairness)
4. Writes per-property output to `logs/<prop>.txt`
5. Prints a summary table

Expected runtime: ~1–2 minutes total on a modern laptop.

### Reproduce the negative test
```bash
spin -a demand_paging_buggy.pml
cc -O2 -o pan_buggy pan.c
./pan_buggy -a -m100000 -N pt_frame_sync
```

Expected: `errors: 1` after ~66 states.

### Replay a counterexample
If a verifier reports an error, SPIN writes a `.trail` file. Replay with:
```bash
spin -t -p demand_paging.pml          # for the clean model
spin -t -p demand_paging_buggy.pml    # for the buggy model
```

---

## 8. Mapping to the assignment rubric

| Rubric criterion | Marks | Where |
|---|---|---|
| Correct modelling | 5 | `demand_paging.pml` — concurrent `Process`/`PFHandler` `proctype`s, channels, shared-state interactions, atomic regions chosen deliberately |
| Property specification | 2 | 5 LTL formulas — 4 safety + 1 liveness (with weak fairness), gated on `booted` |
| Verification & analysis | 2 | All 5 properties verified clean, ~1.33M states; one bug found during development; one deliberately injected and caught — see §6 |
| Submission of code & report | 1 | This README, `report.md`, `demand_paging*.pml`, `verify.sh`, `logs/` |

---

## 9. Notes and limitations

- **Scope chosen deliberately small.** `NPROC=2`, `NFRAMES=2`, `NPAGES=3` is the smallest configuration that exhibits all the interesting interleavings (forced eviction + concurrent faults). Larger configurations grow the state space rapidly.
- **What we don't model.** Backing-store contents and read/write data (no property depends on them); TLB layer; multi-level page tables; dirty bits and write-back. We prototyped a dirty-bit + write-back extension but it pushed state space into the 80M+ range at this configuration; it would need either a smaller config (`NPAGES=2`) or bitstate hashing to verify exhaustively.
- **Why "always serviced" is liveness, not safety.** A fault could be enqueued and never served if the scheduler always picks the wrong process. Without weak fairness (`pan -f`), SPIN finds this trivial counterexample. Under weak fairness — the realistic assumption that no process is starved indefinitely — `fault_progress` holds.

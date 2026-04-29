/*
 * Demand Paging with FIFO Page Replacement
 * Formal Verification assignment — SPIN/Promela model
 *
 * Configuration: 2 processes, 2 physical frames, 3 virtual pages per process.
 * The 3>2 ratio forces eviction; 2 processes expose concurrent-fault races.
 */

/* The system defines 2 processes, 2 frames, 3 pages, and thus 6 page table entries */
#define NPROC   2 // 2 processes running concurrently
#define NFRAMES 2 // 2 physical memory frames available
#define NPAGES  3 // each process has 3 virtual pages
#define NPTE    (NPROC * NPAGES)   /* total page-table entries = 6 (2*3)*/

/* ---------- shared state ---------- */

// For each process
typedef PageTable {
    bool valid[NPAGES]; // is the page in memory?
    byte frame[NPAGES]; // which frame it maps to
};

// Each frame has
typedef Frame {
    bool free; // free or occupied
    byte owner; // which process owns it
    byte owner_vpage; // which page is inside it
};

// Global memory
PageTable pt[NPROC];
Frame     frames[NFRAMES];

/* FIFO replacement queue: fifo[0..fifo_count-1] are frame indices in the order they were filled. fifo[0] is the next eviction victim. */
byte fifo[NFRAMES];
byte fifo_count = 0;

/* Per-(proc,page) in-flight load flag — flat-indexed me*NPAGES + vp */

// Tracks the pages being loaded. Index = process * NPAGES + page.
// This prevents double loading
bool loading[NPTE];

/* Per-process "I issued a fault and am awaiting service" flag (for liveness) */
// True if the process is waiting for page fault resolution
bool fault_pending[NPROC];

/* Eviction trace, used by FIFO invariant property */
// flags used for verifying FIFO correctness
bool eviction_event = false; // set to true when evicting
byte eviction_actual_frame; // which frame was evicted

/* Set to true once init has finished initializing shared state.
   LTL invariants are gated on this so they don't check the
   pre-initialization state where typedef defaults (e.g. free=false)
   spuriously violate them. */
bool booted = false;

/* ---------- channels ---------- */

chan fault_q     = [4] of { byte, byte };  // Queue holds up to 4 fault requests (process, page)
chan done_ch[NPROC] = [1] of { bit }; // One-slot channel per process for completion signal

/* ---------- processes ---------- */
// Each process behaviout
proctype Process(byte me) {
    byte vp;
    do
    ::  /* pick any virtual page */
        // Non deterministic. SPIN explores all
        if
        :: vp = 0
        :: vp = 1
        :: vp = 2
        fi;

        if
        :: pt[me].valid[vp] ->
            /* TLB/page-table hit — access succeeds, nothing to model */
            skip
        :: else ->
            /* Miss → page fault */
            fault_pending[me] = true; // Mark waiting
            fault_q ! me, vp; // Send a request
            done_ch[me] ? _; // Wait for handler
            fault_pending[me] = false // Clear flag
        fi
    od
}

// Page Fault Handler
proctype PFHandler() {
    byte me, vp; // which process, which page faulted
    byte i; // loop counter
    byte target_frame; // frame to install page into
    byte victim_proc, victim_vp; // frame owner to evict (if needed)
    byte k; // FIFO shift counter
    bool found_free; // did we find a free frame?

    do
    :: fault_q ? me, vp -> // Block until a fault arrives
        atomic {
            assert(!loading[me * NPAGES + vp]); // Sanity: page shouldn't be loading
            loading[me * NPAGES + vp] = true // Mark as in-flight
        };

        /* Search for a free frame */
        found_free = false;
        i = 0;
        do
        :: (i < NFRAMES) && !found_free -> // Linearly scans frames (0-1). if any frame is free, record it as target frame.
            if
            :: frames[i].free ->
                target_frame = i; // Found a free frame
                found_free = true
            :: else -> skip
            fi;
            i++
        :: else -> break
        od;

        /* Evict (if needed) and install in a single atomic block so
           the FIFO/free-count invariant is never momentarily broken. */
        atomic {
            if
            :: !found_free ->
                target_frame = fifo[0];
                victim_proc  = frames[target_frame].owner;
                victim_vp    = frames[target_frame].owner_vpage;

                eviction_event        = true;
                eviction_actual_frame = target_frame;
                pt[victim_proc].valid[victim_vp] = false;

                /* Pop head of FIFO queue */
                k = 0;
                do
                :: (k < fifo_count - 1) ->
                    fifo[k] = fifo[k + 1];
                    k++
                :: else -> break
                od;
                fifo_count--

            :: else -> skip
            fi;

            /* Install the new page in target_frame */
            frames[target_frame].free        = false;
            frames[target_frame].owner       = me;
            frames[target_frame].owner_vpage = vp;
            pt[me].frame[vp] = target_frame;
            pt[me].valid[vp] = true;
            fifo[fifo_count] = target_frame;
            fifo_count++;
            loading[me * NPAGES + vp] = false;
            eviction_event = false
        };

        done_ch[me] ! 1
    od
}

/* ---------- bootstrap ---------- */

init {
    byte i;
    atomic {
        i = 0;
        do
        :: i < NFRAMES ->
            frames[i].free = true;
            i++
        :: else -> break
        od;
        booted = true;
        run PFHandler();
        run Process(0);
        run Process(1)
    }
}

/* ============================================================
 * LTL properties
 * ============================================================ */

/* P1 — No frame aliasing: no two valid PTEs map to the same frame.
   Enumerated over all unordered PTE pairs (15 pairs for NPROC=2, NPAGES=3). */
#define ALIAS_PAIR(p1,v1,p2,v2) \
    (pt[p1].valid[v1] && pt[p2].valid[v2] && pt[p1].frame[v1] == pt[p2].frame[v2])

#define NO_ALIAS \
    (!ALIAS_PAIR(0,0,0,1) && !ALIAS_PAIR(0,0,0,2) && !ALIAS_PAIR(0,1,0,2) && \
     !ALIAS_PAIR(1,0,1,1) && !ALIAS_PAIR(1,0,1,2) && !ALIAS_PAIR(1,1,1,2) && \
     !ALIAS_PAIR(0,0,1,0) && !ALIAS_PAIR(0,0,1,1) && !ALIAS_PAIR(0,0,1,2) && \
     !ALIAS_PAIR(0,1,1,0) && !ALIAS_PAIR(0,1,1,1) && !ALIAS_PAIR(0,1,1,2) && \
     !ALIAS_PAIR(0,2,1,0) && !ALIAS_PAIR(0,2,1,1) && !ALIAS_PAIR(0,2,1,2))

ltl no_alias { [] (booted -> NO_ALIAS) }

/* P2 — Page-table / frame consistency: every valid PTE references a frame
   that is non-free and whose owner matches. */
#define PTE_OK(p,v) \
    (!pt[p].valid[v] || \
     (!frames[pt[p].frame[v]].free && \
      frames[pt[p].frame[v]].owner   == p && \
      frames[pt[p].frame[v]].owner_vpage == v))

#define PT_FRAME_SYNC \
    (PTE_OK(0,0) && PTE_OK(0,1) && PTE_OK(0,2) && \
     PTE_OK(1,0) && PTE_OK(1,1) && PTE_OK(1,2))

ltl pt_frame_sync { [] (booted -> PT_FRAME_SYNC) }

/* P3 — Single in-flight load: at most one (proc,page) is being loaded at a time. */
#define LOAD_COUNT \
    (loading[0] + loading[1] + loading[2] + loading[3] + loading[4] + loading[5])

ltl single_load { [] (booted -> (LOAD_COUNT <= 1)) }

/* P4 — Liveness: every issued page fault is eventually serviced.
   Verify with weak fairness:  ./pan -a -f -N fault_progress  */
ltl fault_progress {
    [] ((fault_pending[0] -> <> !fault_pending[0]) &&
        (fault_pending[1] -> <> !fault_pending[1]))
}

/* P5 — FIFO bookkeeping invariant: the queue length equals the number of
   non-free frames.  A break in this invariant means the eviction code
   has lost or duplicated a frame in the FIFO order. */
#define FIFO_INV \
    (fifo_count == ((!frames[0].free) + (!frames[1].free)))

ltl fifo_inv { [] (booted -> FIFO_INV) }

/*
 * Demand Paging with FIFO Page Replacement
 * Formal Verification assignment — SPIN/Promela model
 *
 * Configuration: 2 processes, 2 physical frames, 3 virtual pages per process.
 * The 3>2 ratio forces eviction; 2 processes expose concurrent-fault races.
 */

#define NPROC   2
#define NFRAMES 2
#define NPAGES  3
#define NPTE    (NPROC * NPAGES)   /* total page-table entries */

/* ---------- shared state ---------- */

typedef PageTable {
    bool valid[NPAGES];
    byte frame[NPAGES];
};

typedef Frame {
    bool free;
    byte owner;
    byte owner_vpage;
};

PageTable pt[NPROC];
Frame     frames[NFRAMES];

/* FIFO replacement queue: fifo[0..fifo_count-1] are frame indices
   in the order they were filled. fifo[0] is the next eviction victim. */
byte fifo[NFRAMES];
byte fifo_count = 0;

/* Per-(proc,page) in-flight load flag — flat-indexed me*NPAGES + vp */
bool loading[NPTE];

/* Per-process "I issued a fault and am awaiting service" flag (for liveness) */
bool fault_pending[NPROC];

/* Eviction trace, used by FIFO invariant property */
bool eviction_event = false;
byte eviction_actual_frame;

/* Set to true once init has finished initializing shared state.
   LTL invariants are gated on this so they don't check the
   pre-initialization state where typedef defaults (e.g. free=false)
   spuriously violate them. */
bool booted = false;

/* ---------- channels ---------- */

chan fault_q     = [4] of { byte, byte };  /* (me, vpage) */
chan done_ch[NPROC] = [1] of { bit };

/* ---------- processes ---------- */

proctype Process(byte me) {
    byte vp;
    do
    ::  /* pick any virtual page */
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
            fault_pending[me] = true;
            fault_q ! me, vp;
            done_ch[me] ? _;
            fault_pending[me] = false
        fi
    od
}

proctype PFHandler() {
    byte me, vp;
    byte i;
    byte target_frame;
    byte victim_proc, victim_vp;
    byte k;
    bool found_free;

    do
    :: fault_q ? me, vp ->
        if
        :: pt[me].valid[vp] ->
            /* Page already loaded (e.g., a concurrent fault loaded it).
               Nothing to do; just wake the requester. */
            done_ch[me] ! 1

        :: else ->
            atomic {
                assert(!loading[me * NPAGES + vp]);
                loading[me * NPAGES + vp] = true
            };

            /* Search for a free frame */
            found_free = false;
            i = 0;
            do
            :: (i < NFRAMES) && !found_free ->
                if
                :: frames[i].free ->
                    target_frame = i;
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
                    /* BUG injected: forgot to invalidate the victim's PTE.
                       The victim still believes its page is mapped to a
                       frame that has been reassigned to another (proc,page). */
                    /* pt[victim_proc].valid[victim_vp] = false; */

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
        fi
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

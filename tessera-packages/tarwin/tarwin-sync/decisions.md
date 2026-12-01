# Synchronization decisions proposed for the train log

| Id | Decision | Reason |
| --- | --- | --- |
| SY-006 | Kernel mutex waiters use one intrusive FIFO chain plus a free chain, while the fixed waiter array also carries a binary maximum-precedence heap: an entry's `heapSlot` is heap storage for the position with that entry's index, and `heapIndex` is the occupying waiter's own position. Queue handoff remains FIFO rather than priority order; among equal-precedence waiters inheritance may name any highest-precedence waiter. | §15.1 requires FIFO sleeping-mutex handoff and priority inheritance but not queue representation. Scanning slots or the chain for admission, cancellation or the highest donation made hot paths capacity-dependent. The intrusive heap uses the already-bounded waiter storage, keeps handoff order exact, and makes donation removal and maximum lookup logarithmic without allocation; equal-priority ties do not change the inherited priority. |

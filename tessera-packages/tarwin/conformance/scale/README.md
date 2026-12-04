# Tarwin massive-scale conformance

Tarwin §34 conformance evidence for the §32 populations *sustained* rather
than boundary-admitted. The limits conformance suite in
`tarwin/conformance/tests/LimitsConformanceTests` proves the boundaries are
exact; this suite proves the kernel primitives stay correct while the full
populations live at once:

| Case | Population |
| --- | --- |
| Handles | A default 65,536-slot table and a maximum 1,048,576-slot table filled to their exact populations, pinned through the epoch reader, closed and refilled with generation reuse exact, churned over tens of thousands of close/install cycles |
| Channels | The maximum 65,536-message queue filled to the message count and 4 MiB payload bounds at once and drained in exact FIFO order; circular-buffer wraparound over 200,000 messages; varied-size framing at 8,192 messages |
| Ports | The maximum 65,536-slot completion port filled with pending operations, completed in reverse order, drained exactly once each; per-object submission order at full population; cancellation of half a full port by key |
| Timers | The maximum 65,536-armed-timer process queue drained in exact deadline order; cancellation of half a full queue exact per key; arm/cancel/drain churn |
| Threads | The per-process default 8,192 threads resident on one run queue, every one dispatched under EEVDF fairness with bounded dominance; removal never dispatched; sleep/wake churn; class precedence over thousands of background threads |
| Mappings | 4,096 live mappings in one user address space, every one resolving by lookup, unmap/remap reuse exact, refusal at full population clean; churn at 2,048 |
| Connections | 2,000 channel pairs open at once, every one carrying verified round-trip traffic in both directions while the whole population stays open |

These are host component evidence over the production kernel primitives
(`TarwinObject`, `TarwinIPC`, `TarwinSched`, `TarwinTime`, `TarwinMM`); the
on-target acceptance keys still require execution on Tarwin.

Run with `swift test` in this directory, or one suite with
`swift test --filter <test name>`.

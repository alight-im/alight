# LibTessera on Tarwin

The user-facing API surface of the Tarwin kernel (Tarwin.md section 31):
every call of LibTessera's 135-call index as a typed Swift method, the
records those calls exchange, and the parts of LibTessera that run without
entering the kernel.

Module `LibTesseraNative`. Embedded-Swift friendly: no allocation, no
existentials, typed throws (`TesseraError`).

## Shape

`LibTessera<Gate>` owns the gate that traps (`NativeGate` from
`libtessera/app/Backend/Tarwin`). Each method marshals its arguments in the
kernel's word order (section 10.2; more than the register count goes through
the A.3 argument block), enters once, and decodes the result.

| File | Domain (section 31 row) |
| --- | --- |
| `Types.swift` | Handle, Rights, Signals, object types, errors, Buffer, wire helpers |
| `Kernel.swift` | `LibTessera<Gate>`, register and argument-block calls |
| `Objects.swift` | Handles, `Object.*`, Event, EventPair |
| `Ports.swift`, `PortRings.swift` | Ports and completions; waiting through the mapped rings |
| `Memory.swift` | Memory objects and mappings |
| `Threads.swift` | Threads, wait-on-address, the owner lock (priority inheritance) |
| `ThreadCreation.swift` | Thread creation composed here (section 11.3): guarded stack, static TLS layout, control block, reclaiming exited threads |
| `Time.swift` | Clocks, the time page, timers |
| `WireFormat.swift`, `Channels.swift` | Channel wire format v1, channel calls, serving synchronous calls (section 16.4) |
| `Processes.swift`, `Startup.swift` | Processes, jobs, the startup message, entitlements |
| `SystemChannel.swift` | The `tessera.system` protocol: requests and events |
| `Namespace.swift`, `Files.swift` | Nodes, watches, files |
| `Grants.swift` | Grants, picker, authorization, settings |
| `Network.swift` | Endpoints |
| `Streams.swift` | Devices and streams |
| `Power.swift` | Power record, the power page, wake locks |
| `Random.swift` | Per-thread generators with reseed on a generation change |
| `Diagnostics.swift` | Log, trace, crash reporter, debug, `System.info` |

## Tests

`Tests/LibTesseraNativeTests` runs the surface against the kernel's own
entry dispatcher (`TarwinSyscall.dispatchCall`) and call providers
(`TarwinKernelCalls`, `TarwinObjectCalls`, `TarwinIPCObservers`) on all three instruction sets, so each call's words
are decoded by kernel code; the remaining tests cover the no-trap paths.

    nice -n 10 swift test -j 2 --filter LibTesseraNativeTests

## Benchmark

    nice -n 10 swift run -c release -j 2 libtessera-bench

prints the user-side cost per operation (marshalling, wire format, path
check, entitlement lookup, uncontended lock, shared-page reads, serving a
call, TLS layout and a whole thread spawn with its reclaim).

Choices made where the specification is silent are LT-001 to LT-016 in
`../docs/decisions.md`.

# Conformance guest

The image the QEMU-suite executor (`tarwin-qemu-suite-adapter`) boots with
`-kernel`. It is Embedded Swift linked with the kernel packages themselves, for
aarch64, x64 and rv64, and it implements the guest half of the
`tarwin-qemu-suite` contract described in the [conformance README](../README.md):
it reads the collection, plan and definitions from firmware configuration,
runs the planned cases it implements in plan order, writes the framed
transcript to the first serial port and powers the machine off.

```sh
sh conformance/guest/build.sh <build> <image-directory> [aarch64|x64|rv64 ...]
sh conformance/check-limits-guest.sh
sh conformance/check-objects-ipc-guest.sh
```

`build.sh` writes `<image-directory>/<build>.<arch>.elf`. It needs `swiftc`
with the Embedded standard libraries, `clang`, `ld.lld` and `nice` on `PATH`
(`SWIFTC`, `CLANG`, `LLD` override the lookups). Compiling the kernel modules
takes a few minutes per architecture; set `TARWIN_GUEST_CACHE` to a directory
to keep them between builds.

## Layout

| Path | Holds |
| --- | --- |
| `boot/<arch>.S`, `boot/<arch>.ld` | Reset entry, trap entry and secondary-processor entry, and the link map. The only assembly. |
| `Sources/GuestRuntime` | The heap and the C routines Embedded Swift expects. `Heap.swift` is also built for the host and tested in `GuestEvidenceTests`. |
| `Sources/GuestPlatform` | Serial port, firmware configuration, power-off and processor start for the three QEMU machines. |
| `Sources/GuestSuite` | The transcript writer, SHA-256 of the inputs, the case runner and trap reporting. |
| `Sources/GuestCases` | The cases. `LimitEngine.swift` measures a limit; `Limits.swift` names the kernel mechanism behind each §32 limit; `ObjectsAndIPC.swift` holds the Objects and IPC cases. |
| `run-plan.sh` | Builds the image, boots it on the three QEMU machines with a plan of the named cases and scores the serial logs; the `check-*-guest.sh` scripts call it. `TARWIN_GUEST_KEEP` names a directory to copy the serial logs to. |
| `Sources/GuestMain` | Entry from the boot stub. |

## What a case proves

A case passes only when every observation it made on the machine held. A
planned key with no case gets no frame and the run ends `incomplete`, so the
controller reports it NOT VERIFIED. A trap inside a case ends that case as
`fail` with the trap registers as its capture.

The limit cases hold no expected numbers. For each limit the engine drives the
kernel mechanism that enforces it until the kernel refuses, records the last
accepted and first refused counts, checks that the refusal changed nothing,
releases everything, and then repeats the exercise from every processor of the
machine at once. The controller's sealed definitions decide whether the
measured boundary is the specified one.

NUMA nodes, default threads per process and mappings per process have no case
yet: no kernel package holds a mechanism that enforces them.

The Objects and IPC cases run the kernel's object and IPC packages on the
machine:

| Key | What the machine does |
| --- | --- |
| `objects.types-rights-signals` | Asks the kernel to create an object of every type code, checks each generic right is admitted alone and refused when absent, and checks an observer armed for each signal receives exactly it. Writes the `tarwin-object-coverage` prefix the controller scores. |
| `objects.handle-lifetime` | Install, lookup, duplicate (never with more rights), replace, close, slot reuse with a stale name, an operation outliving its handle, table exhaustion and drain. |
| `ipc.channel` | Order and message boundaries, a full queue, both directions, handle transfer between two tables (refused without Transfer, refused twice in one message, all-or-nothing), a full receiver table, and peer closure. |
| `ipc.port` | User packets up to the port's depth in order, packet kinds, delivery through a completion ring that fills and drains, and close. |
| `ipc.ring` | Exact capacity over several laps of the cursors, order and content of every record, endpoint direction, a dishonest peer cursor, and refused geometry. |

They call the packages directly: threads, processes and the system-call
boundary are not part of the image, so synchronous calls, cancellation and
peer death have no case. Each case also checks that it left the heap as it
found it.

## Adding a case

Add a `GuestCase("<catalog key>") { context in ... }` to the list
`guestCases()` returns, import the kernel module it exercises (add the module
to `kernel_modules` in `build.sh` if it is not there), and write the capture
in the format the controller's checker for that key expects.

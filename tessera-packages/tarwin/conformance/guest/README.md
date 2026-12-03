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
| `Sources/GuestCases` | The cases. `LimitEngine.swift` measures a limit; `Limits.swift` names the kernel mechanism behind each §32 limit. |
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

## Adding a case

Add a `GuestCase("<catalog key>") { context in ... }` to the list
`guestCases()` returns, import the kernel module it exercises (add the module
to `kernel_modules` in `build.sh` if it is not there), and write the capture
in the format the controller's checker for that key expects.

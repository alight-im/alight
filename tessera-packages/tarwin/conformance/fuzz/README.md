# Tarwin malformed-input harnesses

`tarwin-fuzz` feeds valid, tampered and arbitrary bytes to the kernel's input
surfaces and checks what comes back against the specification
(`tessera/roadmap/Tarwin.md` sections 25.2, 30 and 34.1). It uses only the
public products of the packages it tests.

| Target | Surface | Package under test | What must hold |
| --- | --- | --- | --- |
| `image` | ELF profile, loader records, certificate DER, chain JSON, canonical base64 | `tarwin-loader` | An accepted image satisfies every section 7.1 rule; every returned range lies inside the input; loader tables tile their section; DER lengths are minimal; base64 re-encodes to its input |
| `syscall-entry` | aarch64 `svc`, x64 `syscall`, rv64 `ecall` entry | `tarwin-syscall` | No handler runs for a trap outside LibTessera, a non-syscall trap, an unassigned call or a bad argument block; a valid call delivers exactly the section 10.2 words and writes back only the result registers |
| `net` | TCP segments, UDP datagrams, IPv4/IPv6 fragments and reassembly, ICMP errors and echoes, neighbor requests, driver frame records | `tarwin-net` | Nothing is accepted against its own bytes: bad header, length or checksum, a fragment taken for a whole packet, a payload range outside the packet; reassembly stays inside its datagram and byte limits and returns exactly the bytes that were split, in any arrival order; a reply is never addressed to its sender's impersonated self |
| `filesystem` | Volume protocol records and entries, TRFS volumes on tampered and failing media, ustar archives, FAT volumes, exFAT boot regions | `trfs` | Accepted records re-encode to their input and never carry a zero identity, a wrapping range or an unsafe name; a TRFS volume mounted against its expected root answers exactly as the untampered volume or fails, and takes no writes; a read-only volume finds every entry it lists, keeps sizes inside the medium and never reads past the end of a file |
| `hypervisor` | The section 23.3 machine calls, x64 port I/O and nested-fault exits, AArch64 data aborts, RISC-V guest page faults, hypercall syndromes, guest ranges and machine configurations | `tarwin-hv` | An operation runs only on the object its handle names, with the right it needs, after its arguments passed, and with exactly those arguments; a refused or failed call leaves the caller's memory untouched and publishes no handle; a successful one writes exactly its result; a decoded exit matches the trap state, never reports an unregistered address as MMIO, and never fetches outside the faulting instruction |
| `ring-peer` | The kernel end of an Appendix A.4 ring while the other side rewrites the header, cursors, idle words and records between kernel steps; a port's submission drain; submission record framing | `tarwin-ipc` | The kernel attaches only to a sound, unused ring; every step is the one the format gives for the peer cursor it read; a peer caught once never transfers again; a record read equals the slot's bytes; the kernel writes only its own cursor, idle word and record slot; a drain stays within its budget and offers a refused record again unchanged |
| `hardening` | Raw page-table words offered to the gated writer on the three architectures against physical memory of known roles; gate passes whose alias, validation and store fail; rights, entitlement and code-signing state updates; user copies with arbitrary ranges and a copy from inside the copy; per-CPU boot hardening evidence | `tarwin-security` | A stored entry, read as the processor reads it, never makes memory writable and executable, a code page writable, kernel memory reachable from user mode, unsigned memory executable, or a table pointer leave protected page-table memory; the store happens only with interrupts masked and the alias open, and a failed close ends all later writes; protected rights only narrow; the kernel touches user memory only inside both ranges and inside the access window, once; boot is complete only when every CPU has every section 25.2 row |
| `panic` | Panic cause bytes; frame chains on corrupted stacks; the per-CPU capture area with CPU numbers and offsets outside its geometry; firmware watchdog action tables and the register accesses they cause; recovery sessions; the panic sequence on a machine whose CPUs, clock and panic path fail | `tarwin-panic` | An accepted cause is canonical and checksummed; a backtrace reads only aligned words inside the stacks, upward, crossing to the interrupted stack at most once, and ends; nothing is written outside the capture area and an unpublished slot is never read as captured; a refused table touches no register and an accepted one touches only the registers it names, within their fields, with a countdown no shorter than asked; a slot is reset only for a valid boot set, erase needs the credential and runs in order; a panic masks first, stops the others, writes one record under the first cause, then resets, with every wait bounded |
| `probe` | Signed probe manifests; native probe images, canonical and then patched, cut or extended; attachment requests whose hook, cost, maps, quota and composition callbacks disagree; array, per-CPU array, hash-table, ring and packet helpers called with arbitrary words; a ring whose consumer and producer cursors are hostile; hook hits returning arbitrary verdict words and instruction counts; trap text extents; the cost algebra | `tarwin-probe` | Nothing over section 32's instruction or map limits, or built for another hook, target, train or hardening word, is accepted; an accepted image is byte for byte the one canonical image of its text, entry and manifest, enters on a landing pad inside read-and-execute text, and is read only inside its bytes; a probe attaches only with the `Probe` resource, a verified signature and maps equal to the declared ones inside the quota, and every pin taken on a refused attach is released once; a helper call the verifier would not have accepted faults, changes no byte and fails the hit; a store changes only its element, a hash table holds exactly the inserted keys in canonical slots, a ring writes one record slot per accepted emit and never follows a consumer cursor ahead of its head; a consumer never follows a head behind it or more than a ring ahead and releases only accepted records; a hit enters only an armed image with the hook's own context, fails over its signed bound, and its verdict stays inside the hook's section 27.3 effects |
| `probe-verifier` | Term graphs given to the compile service's verifier with every forbidden construct, edges that point forward, at themselves or before the graph, context, packet and map accesses at and past each bound, effects at hooks that lack them, and loop bounds up to 2^64 - 1; verification artifacts written and then patched, cut or extended; image emission with a misplaced entry, processor flags, a manifest of the wrong size and an output that stops | `tarwin-probe/compiler` | A verified graph holds no forbidden construct, unbounded loop, cycle, access outside its context lanes or declared maps, or effect its hook lacks, and its worst case is exactly the harness's own count and within 1,000,000 instructions; a graph made only of terms inside the profile is never refused; an artifact parses only inside its bytes and only in the one spelling the writer produces, and carries a graph to the same verdict; an emitted image is byte for byte the canonical image, is taken by the kernel's parser, and is never reported after a failed write |
| `boot` | The boot information block of Appendix A.1 with each field patched, misplaced, cut or extended; the whole handoff with a memory map that is unsorted, overlapping, wrapping, of unknown types, longer than its mapping or missing the regions that hold the block and the boot set, and a producing train outside the release window; flattened device trees patched, cut or extended; memory banks and reservations staged from trees with unsupported cell counts, empty or wrapping ranges and a refusing sink; the protected slot variable damaged with and without a repaired checksum; slot states, security versions and release windows outside their ranges | `tarwin-boot` | A block is accepted only whole, page aligned, with the magic, revision, size, a valid train and slot, a memory map and a boot set that do not wrap and every reserved byte zero, and reads back byte for byte; a decoder that refused a byte stays refused; a handoff is accepted only when its map is sorted, valid, inside its mapping, and holds the block and the boot set in regions of their own type, from a train inside the window; a tree walk reads only inside the blob, ends, serves only names and values inside the blob and never continues after its end; staged ranges are never empty or wrapping and a sink refusal fails the staging; the slot variable is accepted only intact, in range and in its one spelling; no abandoned or corrupt slot is booted, each unconfirmed boot is counted, unconfirmed boots run out, an unauthenticated or rolled-back boot set is refused and the floor never falls or rises without a confirmed authentic boot |

## Running

```
swift build -c release --product tarwin-fuzz
.build/release/tarwin-fuzz --list
.build/release/tarwin-fuzz --target image --iterations 1000000
.build/release/tarwin-fuzz --continuous --health fuzz.health
.build/release/tarwin-fuzz --target image --replay <hex>
.build/release/tarwin-fuzz --benchmark
```

A run exits 0 when no property was violated, 1 otherwise, and prints each
counterexample as hexadecimal for `--replay`. `--health` writes one
`tarwin-fuzz-health v1` prefix per target, followed by its corpus.
`--continuous` reseeds every round and stops at the first counterexample.
`--benchmark` reports executions per second for each target at two run
lengths; the two rates must agree, because the cost of an execution does not
depend on how long the run has been going.

## Adding a target

Conform a caseless enum to `FuzzTarget` (`Sources/FuzzCore/Engine.swift`):
decode the bytes with `FuzzBytes` so every input means something, drive the
public interface, report the behavior classes reached with `edge` and each
violated property with `require`. Seeds must include inputs the kernel
accepts, so mutation starts inside the format rather than at its first check.
Register the target in `Sources/FuzzTargets/Targets.swift`.

## Open findings

A defect the harness finds in a package it does not own stays a failure of
`tarwin-fuzz` and of that target's health until the package is fixed. The
target's test lists it as a known issue, so every other property stays
enforced and the test fails again once the defect is gone.

| Target | Failure | Defect | Replay |
| --- | --- | --- | --- |
| `panic` | `watchdog-range-overflows` | `ChipsetWatchdog.make` accepts a table whose timer period times its maximum count exceeds 64 bits of nanoseconds; `maximumTimeoutNanoseconds`, which `WatchdogServicer.init` reads, then overflows and traps | the seed built in `watchdogSeeds()` with period and maximum `0xffffffff` |

Design choices are FZ-001 to FZ-014 in `tarwin/docs/decisions.md`.

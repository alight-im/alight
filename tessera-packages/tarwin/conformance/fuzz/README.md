# Tarwin malformed-input harnesses

`tarwin-fuzz` feeds valid, tampered and arbitrary bytes to the kernel's input
surfaces and checks what comes back against the specification
(`tessera/roadmap/Tarwin.md` sections 25.2, 30 and 34.1). It uses only the
public products of the packages it tests.

| Target | Surface | Package under test | What must hold |
| --- | --- | --- | --- |
| `image` | ELF profile, loader records, certificate DER, chain JSON, canonical base64 | `tarwin-loader` | An accepted image satisfies every section 7.1 rule; every returned range lies inside the input; loader tables tile their section; DER lengths are minimal; base64 re-encodes to its input |
| `syscall-entry` | aarch64 `svc`, x64 `syscall`, rv64 `ecall` entry | `tarwin-syscall` | No handler runs for a trap outside LibTessera, a non-syscall trap, an unassigned call or a bad argument block; a valid call delivers exactly the section 10.2 words and writes back only the result registers |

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

Design choices are FZ-001 to FZ-005 in `tarwin/docs/decisions.md`.

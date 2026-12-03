# Native hit probe

`run.sh` runs compiled probes natively on QEMU for aarch64, x64 and rv64
(Tarwin.md section 27; decisions PR-039, PR-041, PR-042, PR-044, PR-045).

For each ISA it builds the fixture probes `counter.swift` and `filter.swift`
with `tarwin-probe-build` (compile, verify, link), builds the probe package
as Embedded Swift with the kernel's flags, and boots a bare image in which
`Probe.swift` plays the kernel: it maps each image below its helper vector,
enters it through the entry trampoline (`TarwinProbeEntryAsm/Enter.S`) and
checks the maps and verdicts against the probes' sources. Hand-written
images from `Boot-<isa>.S` trap (an undefined instruction, a store to an
unmapped address, with every callee-saved register and the stack pointer
changed first); the machine's own trap vector calls `probeTrapResume` and
each such hit ends as failed while the hit it interrupted, or that
interrupted it, finishes. A trap outside every recorded image is left to
the kernel.

Not covered here: the trampoline's shadow-stack paths, which need a machine
running with GCS, CET or Zicfiss on.

    sh run.sh            # all three
    sh run.sh rv64       # one

import DocKit

/// Operator and validation contract converted from `tessera-packages/tarwin/tarwin-probe/tests/NativeHitProbe/README.md`.
///
/// The conversion preserves the source prose, tables, links and command blocks as DocKit markdown nodes and
/// represents lower-level headings as typed DocKit headings. The first markdown heading is represented by the
/// page title. No source statement is intentionally summarised or dropped. The markdown original is retained as
/// source evidence while the remaining package-owned markdown inventory is reconciled.
@DocPage(title: "Native hit probe", path: "tarwin/validation/native-hit-probe")
enum NativeHitProbeValidation {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        `run.sh` runs compiled probes natively on QEMU for aarch64, x64 and rv64
        (Tarwin.md section 27; decisions PR-039, PR-041, PR-042, PR-044, PR-045).

        For each ISA it builds the fixture probes `counter.swift` and `filter.swift`
        through the complete signed compile service: exact-module verification and
        LLVM lowering, canonical ELF emission, hybrid Ed25519+ML-DSA-65 device
        signing and public-key extraction. It builds the probe package as Embedded
        Swift with the kernel's flags and boots a bare image in which `Probe.swift`
        plays the kernel: it copies each complete `Probe.attach` wire once into
        pinned memory, authenticates and parses that copy with the production
        `ProbeSignatureVerifier` and `admitVerifiedProbeAttachWire`, installs the
        helper vector over the metadata page directly below text, installs a pinned
        `ProbeLoadedImage` and enters the canonical entry through one production
        `ProbeDispatcher` and `TarwinProbeEntryAsm/Enter.S`. Typed `ProbeContext`
        and `ProbePacket` values supply the hook lanes; the maps and verdicts are
        checked against the probes' sources. The compile service resolves
        `--hardening minimum` itself so fixture and harness compare the same target
        policy rather than a copied number. Hand-written unsigned images from
        `Boot-<isa>.S` then remain only trap fixtures: they trap (an undefined
        instruction, a store to an unmapped address, with every callee-saved
        register and the stack pointer changed first); the machine's own trap
        vector asks that same dispatcher for recovery and each dispatcher-entered
        hit ends as failed while the hit it interrupted, or that interrupted it,
        finishes. Bytes entered outside the dispatcher have no running-image slot,
        so their traps are left to the kernel even when the same bytes are a probe
        when entered through it.

        On rv64 the probe kernel runs in S-mode with the hart's shadow stack active
        where the machine implements Zicfiss (QEMU's `max` cpu does): every hit,
        trapped or returning, then enters and leaves through the trampoline's real
        `sspush`/`sspopchk` path, and the run proves the shadow pointer balanced
        across nine hundred trapped hits. A machine without the extension prints
        the bounded absence marker instead and that evidence is not claimed.

        Not covered here: the trampoline's shadow-stack paths on aarch64 and x64,
        which need a machine running with GCS or CET on.

            sh run.sh            # all three
            sh run.sh rv64       # one
        """#)

        // tarwin-operator-conversion-source-end
    }
}

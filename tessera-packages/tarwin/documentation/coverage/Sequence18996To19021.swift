import DocKit

/// Landed Tarwin evidence supplement for 18996–19021.
///
/// Converted from `tessera-packages/tarwin/docs/coverage.md` lines 444-540.
/// The markdown original remains the canonical ledger until the DocKit pipeline
/// renders this tree end-to-end; do not delete it yet.
@DocPage(title: "Tarwin coverage sequences 18996–19021", path: "tarwin/coverage/sequences-18996-19021")
enum CoverageSequence18996To19021 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Landed evidence supplement: sequences 18996–19021").docHeading(1).tocID("landed-evidence-supplement-sequences-18996-19021")

        DocText(#"""
        The table above remains the milestone summary; this supplement records the Tarwin implementation and harness evidence landed after sequence 18995 without changing the release-blocked status. Documentation-only folds, Tessera user-interface work, Apple-framework compatibility work under `kios/` and non-Tarwin framework or infrastructure work in the same sequence range are not listed as implementation evidence. Test-only corrections are folded only where they change what the evidence proves.
        """#)

        DocText(#"""
        Boot, architecture, image and loader evidence: the loader now gates user process entry on completed loading. `UserProcessEntry` admission hands the kernel the initial user thread's exact program counter, bootstrap-channel argument, the startup ABI's fixed `_tarwin_process_start` type tag of section 11.2 and LibTessera's registered system-call interval only after the whole closure checks pass: the entry names the process's loaded executable rather than a framework, every emitted process-main-thread initializer has been consumed through the caller's initializer contract, the section 10.1 system-call range is registered, and the executable entry is the valid aligned tagged local landing pad of the authenticated image bytes landing in a present readable executable page of the final protection plan. Each refusal is its own exact case, and the loader-core embedded gate and its process-image probe carry the composition. This is host-side admission evidence, not a booted user process.
        """#).docListItem()

        DocText(#"""
        Hypervisor and virtualization evidence: the x64 MMIO access decoder now covers the exact scalar and vector MOV family, decoding XMM/YMM vector moves from the stopped vCPU's instruction bytes with their real widths, the VEX encoding's lane-zeroing-to-vector-length semantics distinguished from XMM-lane-only zeroing, and vector registers reported in a dedicated register numbering so a vector access never carries general-purpose register state. Section 23.7 guest-side paravirtual directed hints are implemented for all three architectures: exactly one validated TS-196 detection result is turned into the architecture register operands of the host contract (x64 `rax`/`rcx`/`rbx`, aarch64 SMCCC `x0`/`x1`, rv64 SBI `a7`/`a6`/`a0`), no facility is probed speculatively, unavailable and invalid-CPU evidence stay deliberately distinct so scheduler ownership evidence naming a CPU outside the machine never silently becomes a spin hint, and a nonzero completion is preserved as refusal evidence with no retry by this layer. Performance tests measure the hint composition's bounded cost. These are host-composition facts with no physical-vCPU claim.
        """#).docListItem()

        DocText(#"""
        Memory and translation evidence: aarch64 stage-one translation now implements direct dirty-state tracking. The composition owns the TCR_EL2 hardware-dirty-update bit beside the access-flag bit, the DBM/AP[2] leaf encodings are exact (DBM is never a stand-alone dirty bit; clearing it is how software makes a read-only leaf the dirty writable encoding), the software half of a dirty-state write fault performs exactly the transition the walker performs when hardware update is active — every other access, cause or leaf state is zero evidence — and the first-publication encoding of a writable ordinary-memory leaf is fixed. Permission-indirection composition keeps dirty tracking exact under the guarded layout.
        """#).docListItem()

        DocText(#"""
        Device and driver evidence: DeviceKit matches hot-plugged hardware additions. After the DeviceRoot mirror commits the hardware records, the addition boundary turns exactly the live additions into lifecycle supervision and their first probe actions, emitting one exact disposition row per planned addition in the reconciliation plan's parent-first order: probe started with its post-override candidate count, correctly unmatched nodes staying Discovered under the supervisor's one section 6.3 Notice, idempotent re-discovery inert, uncommitted additions never matched, and registry insertion-state corruption or a refused insertion-to-Matching edge fail-closed rather than guessed or divergently supervised.
        """#).docListItem()

        DocText(#"""
        Packaging and release evidence: canonical train-package reconstruction from a served mirror (`mirrorfetch`) now cross-checks the exact edition inventory against the authenticated staging tree itself. Size and digest of every image edition — including the whole-image edition decoded from the authenticated slot-A manifests, with delta base roots in byte order — must be exactly what the authenticated objects carry, so metadata that misdescribes how a device selects or verifies an edition fails as metadata mismatch even when the whole-archive digest check would still bind; an unwritable output parent is its own refusal. The release CI validation filters resolve lexically, keeping the release workflow's gate selection exact. These are host-side packaging facts.
        """#).docListItem()

        DocText(#"""
        Harness evidence: the root integration gate (`platform-tests.sh`) writes a machine-readable verdict report when `TARWIN_VERDICT_REPORT` names a file: tab-separated text (never JSON) recording the run verdict, exact executed/skipped/deselected/failed counts and one row per verdict record, so CI no longer parses interleaved human diagnostics. A run whose verdict accounting cannot be written records only `run harness-error` and fails closed rather than letting automation read a missing or truncated report as green; gate deselection remains visible in the accounting so a scoped run never reads as a full one. The block QoS lifecycle consumer — the narrow leaf joining lifecycle policy publication to the block process-ceiling projection — is now compiled in the kernel embedded gate, so the lifecycle/QoS integration edge is held to the freestanding allocation-free compile evidence of its dependencies rather than only the host build. The hosted task host validates guest execution addresses before touching a Mach thread (TA-027): a created thread's entry PC, initial stack pointer and TLS/TCB must name bytes in the task window below the gate page, and `setThreadState` applies the same confinement to replacement state, so the host-specific executor can never point a real Mach thread outside the hosted task's address envelope even though authoritative mapping policy remains the kernel's. A measured-boot test correction makes missing handoff publication exact failure evidence: the exclusivity check now records the missing publication after the inout event access has ended rather than never reporting it from inside the closure, so a silent handoff can no longer pass as exclusive.
        """#).docListItem()
    }
}

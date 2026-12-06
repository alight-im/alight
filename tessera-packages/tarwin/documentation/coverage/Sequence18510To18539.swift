import DocKit

/// Landed Tarwin evidence supplement for 18510–18539.
///
/// Converted from `tessera-packages/tarwin/docs/coverage.md` lines 1490-1589.
/// The markdown original remains the canonical ledger until the DocKit pipeline
/// renders this tree end-to-end; do not delete it yet.
@DocPage(title: "Tarwin coverage sequences 18510–18539", path: "tarwin/coverage/sequences-18510-18539")
enum CoverageSequence18510To18539 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Landed evidence supplement: sequences 18510–18539").docHeading(1).tocID("landed-evidence-supplement-sequences-18510-18539")

        DocText(#"""
        The table above remains the milestone summary; this supplement records the Tarwin implementation and harness evidence landed after the previous supplement without changing the release-blocked status. Documentation-only folds, public-mirror audits and non-Tarwin framework work in the same sequence range are not listed as implementation evidence.
        """#)

        DocText(#"""
        Boot and processor-startup evidence: `BootResources.create` (BR-001, copied centrally) now creates the ten privileged Resource objects in one fixed-population atomic edge. The objects are constructed in kind-number order, registered by exact never-reused identity, sealed only after all ten exist and rolled back in reverse order on refusal without touching pre-existing registrations. In tarwin-boot (BO-142, copied centrally), the aarch64 PSCI and rv64 SBI transport-specific startup drives now bind the secondary kernel entry point against the admitted usable-memory inventory before any monitor call or ECALL. An entry inside any usable region is exact pre-machine evidence because allocator-owned memory cannot be kernel image memory; the exact half-open end of a region is not a manufactured refusal, while positive kernel-image containment remains caller evidence because the handoff does not carry the kernel extent. Raw-SoC handoff ownership also closes its outward-rounding overflow edge: rounding an unaligned handoff object outward to whole pages can no longer wrap and claim the physical address space, so an unrepresentable rounded end is invalid memory-layout evidence before authentication or measurement. The conformance build repair for the tarboot SoC placement `pageSize` parameter is harness integrity only, not new machine behavior.
        """#).docListItem()

        DocText(#"""
        Interrupt and USB storage evidence: the rv64 wired-interrupt probe now executes device MSIs on QEMU's real AIA machine model rather than only checking serialization on the host. A contiguous four-vector run writes the exact IMSIC address/data pairs into the supervisor interrupt file and proves architectural identity-order claiming beside genmsi synchronization, priority, threshold, enable masking and the real-time-clock wire. This is emulator machine-code evidence, not physical interrupt-controller acceptance. USB mass storage now scans and serves multi-LUN devices: Bulk-Only units are probed up to the exact GET MAX LUN answer, UAS units are discovered through REPORT LUNS and addressed over logical-unit channels sharing one open session, and each direct-access or optical unit becomes a `USBDisk` while the serialized SCSI contract keeps only one command on the wire across the interface. UAS status, command and data lanes use transport-owned tags so a late completion after cancellation cannot alias a later command; SuperSpeed uses streams and posted tagged data, USB 2 speeds honour READ_READY and WRITE_READY, and recovery cancels the pipes, waits for region-writing completions, clears halts and performs a logical-unit reset. This remains host, ring-host, xHCI-model and QEMU development evidence, not a native DeviceKit launch or physical USB test.
        """#).docListItem()

        DocText(#"""
        Removable-media evidence: GPT scanning now validates exact removable geometry before any partition range is published. The protective MBR entry must cover exactly the medium's protective extent, the backup header must be the final sector, entry count and power-of-two entry width must stay in the admitted bounds, the entry-array footprint must reserve at least the format's minimum 16 KiB, and the primary and backup arrays must be confined outside usable space. A malformed GPT never falls through to whole-media bytes. This strengthens host media validation; it is not physical removable media or power-loss evidence.
        """#).docListItem()

        DocText(#"""
        Probe conformance evidence: the hosted conformance registry now has development rows for production probe verifier and hook behavior. `probes.verifier-positive` covers conservative sequence, branch and bounded-loop cost composition exactly at the instruction bound, attachment of an at-bound probe, image and map pins before hook publication, exact map quota filling and release only after drain. `probes.verifier-negative` covers one-past-bound, overflowing or refused cost composition and the resource, hook, image, token, map, CPU, quota, verification, publication and live-attach refusals with every pin returned. `probes.hooks` covers observing and filter hook effects, verdict families, redirect resolution, exact-cost completion, over-cost and backwards-meter refusal, claim/arm/hit/drain ownership, rejected-hit counting, wrong-family context refusal and drain-held ownership. These rows execute production probe machinery on hosted virtual CPUs; the compiler's source verifier and signed native-image loading remain separate evidence and the rows are not acceptance-catalog completion.
        """#).docListItem()

        DocText(#"""
        Hypervisor migration evidence: TVMM now composes authenticated migration endpoints over the existing migration sessions, TVMA authentication and byte-stream framers. A source endpoint emits complete authenticated memory, stopped-state and control envelopes while pairing each ownership-moving commit or abort mutation with the exact control record that carries it; destination input is demultiplexed only after authentication. Control chunks are streaming rather than chunk-atomic: complete earlier envelopes are exact migration facts when a later envelope fails, incomplete bytes have no effect, reconnecting input preserves migration positions for retransmission evidence, and a clean end refuses a truncated envelope. Transport establishment, sockets, peer identity and key provisioning remain host-control-plane responsibilities outside the endpoint.
        """#).docListItem()

        DocText(#"""
        Hosted timing evidence: macOS hosted event timers can no longer fire before their absolute nanosecond deadline. Conversion chooses the first host tick that does not start before the deadline regardless of the timebase fraction; repeating timers stay anchored to the first deadline, are rearmed with absolute Mach deadlines on delivery and count missed intervals without drift. This corrects hosted user-mode timing evidence; it is not native timer hardware acceptance.
        """#).docListItem()

        DocText(#"""
        Validation infrastructure evidence: `platform-tests.sh` now supports `TARWIN_GATE_SELECT`, a comma-separated case-insensitive substring selector matched against recorded gate names. Deselected gates are recorded separately from executed, failed and equipment-skipped gates so a scoped green run cannot read as a full one. Repository CI also publishes full-validation checkpoint evidence from default-branch dispatches and carries vetted build-plugin input paths through the reproducible-release input closure. These changes improve evidence selection and reproducibility accounting; they are not machine behavior evidence.
        """#).docListItem()
    }
}

import Foundation

// The remaining §34.1 functional suites use the same completion vocabulary
// as Memory, Storage and Loader: one behavior row certifies that the case's
// finite observation sequence ran on the target and whether every observation
// held. The names are the sealed evidence contract; the conformance image and
// the physical laboratory adapter must not paraphrase them.

let objectIPCBehaviorNames = [
  "objects.handle-lifetime": "handle-lifetime",
  "ipc.channel": "channel-semantics",
  "ipc.port": "port-semantics",
  "ipc.ring": "ring-semantics",
  "ipc.call": "synchronous-call-semantics",
  "ipc.cancel": "cancellation",
  "ipc.peer-death": "peer-death",
]

let schedulingBehaviorNames = [
  "sched.fairness": "fairness-within-classes",
  "sched.precedence-starvation": "precedence-and-starvation-bounds",
  "sched.deadline-admission-budget": "deadline-admission-and-budgets",
  "sched.inheritance-donation": "priority-inheritance-and-donation",
  "sched.work-interval": "work-intervals",
  "sched.heterogeneous-placement": "heterogeneous-cpu-placement",
  "sched.kernel-floating-point": "kernel-floating-point-brackets",
  "sched.lazy-extended-vector": "lazy-extended-vector-state",
]

let deviceBehaviorNames = [
  "device.dma-isolation": "dma-isolation",
  "device.interrupts": "interrupt-delivery",
  "device.restart-under-load": "restart-under-load-with-fault-injection",
  "device.hotplug-removal": "hotplug-and-surprise-removal",
  "device.kmetal-paravirtual-gpu": "kmetal-presentation-on-paravirtual-gpu",
]

let gpuBehaviorNames = [
  "gpu.memory-charging": "memory-charging-and-aliasing",
  "gpu.device-local-aperture": "device-local-aperture-validation",
  "gpu.fences": "fence-export-wait-signal-cancellation-removal-and-qos-donation",
  "gpu.doorbell-revocation": "doorbell-attributes-and-revocation",
  "gpu.address-spaces": "gpu-address-space-validation",
  "gpu.user-mode-queues": "user-mode-queue-transport-with-fault-injection",
  "gpu.presentation-deadline": "presentation-deadline",
  "gpu.device-interface": "device-interface",
]

let networkBehaviorNames = [
  "net.packetdrill": "packetdrill-tcp-suites",
  "net.ipv6": "ipv6-conformance",
  "net.offloads": "offloads",
  "net.filters": "filters",
  "net.vpn": "vpn-tunnels",
]

// The hypervisor catalog is already one case per independently observable
// behavior. Its evidence names are therefore the key's stable suffix rather
// than a second hand-maintained vocabulary that could drift out of sync.
private let hypervisorBehaviorKeys = [
  "hv.guest-tessera", "hv.guest-linux", "hv.guest-android", "hv.guest-windows",
  "hv.architecture-suite", "hv.device-assignment", "hv.nested", "hv.reject-nested",
  "hv.confidential-attestation", "hv.reject-confidential", "hv.dirty-log", "hv.access",
  "hv.creator-thread", "hv.register-sets", "hv.cancel-running", "hv.map-protect-unmap",
  "hv.remote-shootdown", "hv.interrupt-routing", "hv.timer-offset", "hv.assignment-iommu",
  "hv.assignment-interrupt", "hv.assignment-mmio", "hv.exit.mmio", "hv.exit.hypercall",
  "hv.exit.system-register", "hv.exit.wait", "hv.exit.exception", "hv.exit.debug",
  "hv.exit.shutdown-reset", "hv.exit.port-io", "hv.guest.pv-clock", "hv.guest.steal-time",
  "hv.guest.spin-yield", "hv.guest.detect", "hv.vhe-stage2", "hv.vgic-its",
  "hv.vgic-ack-eoi", "hv.vgic-masked-pending", "hv.cntvoff", "hv.virtual-timer-ppi",
  "hv.arm-scalar-mmio", "hv.hs-gstage", "hv.imsic", "hv.imsic-guest-file",
  "hv.imsic-claim", "hv.htimedelta", "hv.vstimecmp", "hv.rv-scalar-mmio",
  "hv.rv-compressed-mmio", "hv.vmx-ept", "hv.apicv", "hv.svm-npt", "hv.avic",
  "hv.tsc-offset-scale",
]

func keySuffixBehavior(_ key: String, prefix: String) -> String {
  String(key.dropFirst(prefix.count)).replacingOccurrences(of: ".", with: "-")
}

let hypervisorBehaviorNames = Dictionary(
  uniqueKeysWithValues: hypervisorBehaviorKeys.map {
    ($0, keySuffixBehavior($0, prefix: "hv."))
  })

// The virtual-machine and Android-integration catalogs are likewise one case
// per independently observable behavior. Their evidence names are the stable
// catalog suffixes; adding or renaming a catalog case without its sealed
// behavior row is a wiring error the tests reject.
private let tvmmBehaviorKeys = [
  "tvmm.snapshot-restore", "tvmm.migration", "tvmm.hotplug", "tvmm.job-limits",
  "tvmm.venus", "tvmm.tvgpu-kmetal", "tvmm.console", "tvmm.pci-msi-msix",
  "tvmm.cpu-topology", "tvmm.direct-boot-tbib", "tvmm.secure-uefi-vtpm",
  "tvmm.block-multiqueue", "tvmm.net-nat-bridge", "tvmm.rng", "tvmm.vsock",
  "tvmm.input", "tvmm.audio", "tvmm.fs-grant-dax", "tvmm.iommu", "tvmm.balloon",
  "tvmm.pmem", "tvmm.ptp", "tvmm.scanout-surfaces", "tvmm.snapshot-incremental",
  "tvmm.cpu-hotplug", "tvmm.kmetal-context-grants", "tvmm.kmetal-clear-blit",
  "tvmm.kmetal-ordered-release", "tvmm.kmetal-quarantine", "tvmm.mosaic-present-deadline",
]

private let androidBehaviorKeys = [
  "android.per-window-surfaces", "android.grant-isolation", "android.input",
  "android.clipboard", "android.notifications", "android.audio", "android.camera-grant",
  "android.file-grant", "android.job-sandbox",
]

let tvmmBehaviorNames = Dictionary(
  uniqueKeysWithValues: tvmmBehaviorKeys.map {
    ($0, keySuffixBehavior($0, prefix: "tvmm."))
  })

let androidBehaviorNames = Dictionary(
  uniqueKeysWithValues: androidBehaviorKeys.map {
    ($0, keySuffixBehavior($0, prefix: "android."))
  })

let powerBehaviorNames = [
  "power.connected-standby": "connected-standby",
  "power.wake": "wake-sources",
  "power.thermal": "thermal-policy",
]

let probeBehaviorNames = [
  "probes.verifier-positive": "verifier-positive-cases",
  "probes.verifier-negative": "verifier-negative-cases",
  "probes.hooks": "hook-semantics",
  "probes.overhead": "overhead-measurement",
  "probes.signed-native": "signed-native-probe-loading",
  "probes.resource": "resource-limits",
  "probes.maps-and-rings": "maps-and-rings",
  "probes.helper-isolation": "helper-isolation",
  "probes.hook.tracepoint": "hook-tracepoint-semantics",
  "probes.hook.function": "hook-function-semantics",
  "probes.hook.scheduler": "hook-scheduler-semantics",
  "probes.hook.syscall": "hook-syscall-semantics",
  "probes.hook.block-file": "hook-block-file-semantics",
  "probes.hook.packet": "hook-packet-semantics",
  "probes.hook.endpoint": "hook-endpoint-semantics",
  "probes.hook.audit": "hook-audit-semantics",
]

private func singleBehaviorHealth(
  root: String, ref: Reference, key: String, collection: UUID,
  names: [String: String], rowKind: String, health: String
) -> CoverageHealth? {
  guard let behavior = names[key] else { return nil }
  return behaviorCoverageHealth(
    root: root, ref: ref, key: key, collection: collection,
    rowKind: rowKind,
    header: health + "\tv1\t26.11.1",
    terminator: "end\t" + health,
    behaviors: [behavior])
}

func objectIPCCoverageHealth(
  root: String, ref: Reference, key: String, collection: UUID
) -> CoverageHealth? {
  singleBehaviorHealth(
    root: root, ref: ref, key: key, collection: collection,
    names: objectIPCBehaviorNames, rowKind: "object-ipc-behavior",
    health: "tarwin-object-ipc-health")
}

func schedulingCoverageHealth(
  root: String, ref: Reference, key: String, collection: UUID
) -> CoverageHealth? {
  singleBehaviorHealth(
    root: root, ref: ref, key: key, collection: collection,
    names: schedulingBehaviorNames, rowKind: "scheduling-behavior",
    health: "tarwin-scheduling-health")
}

func deviceCoverageHealth(
  root: String, ref: Reference, key: String, collection: UUID
) -> CoverageHealth? {
  singleBehaviorHealth(
    root: root, ref: ref, key: key, collection: collection,
    names: deviceBehaviorNames, rowKind: "device-behavior",
    health: "tarwin-device-health")
}

func gpuCoverageHealth(
  root: String, ref: Reference, key: String, collection: UUID
) -> CoverageHealth? {
  singleBehaviorHealth(
    root: root, ref: ref, key: key, collection: collection,
    names: gpuBehaviorNames, rowKind: "gpu-behavior",
    health: "tarwin-gpu-health")
}

func networkCoverageHealth(
  root: String, ref: Reference, key: String, collection: UUID
) -> CoverageHealth? {
  singleBehaviorHealth(
    root: root, ref: ref, key: key, collection: collection,
    names: networkBehaviorNames, rowKind: "network-behavior",
    health: "tarwin-network-health")
}

func hypervisorCoverageHealth(
  root: String, ref: Reference, key: String, collection: UUID
) -> CoverageHealth? {
  singleBehaviorHealth(
    root: root, ref: ref, key: key, collection: collection,
    names: hypervisorBehaviorNames, rowKind: "hypervisor-behavior",
    health: "tarwin-hypervisor-health")
}

func powerCoverageHealth(
  root: String, ref: Reference, key: String, collection: UUID
) -> CoverageHealth? {
  singleBehaviorHealth(
    root: root, ref: ref, key: key, collection: collection,
    names: powerBehaviorNames, rowKind: "power-behavior",
    health: "tarwin-power-health")
}

func probeCoverageHealth(
  root: String, ref: Reference, key: String, collection: UUID
) -> CoverageHealth? {
  singleBehaviorHealth(
    root: root, ref: ref, key: key, collection: collection,
    names: probeBehaviorNames, rowKind: "probe-behavior",
    health: "tarwin-probe-health")
}

func tvmmCoverageHealth(
  root: String, ref: Reference, key: String, collection: UUID
) -> CoverageHealth? {
  singleBehaviorHealth(
    root: root, ref: ref, key: key, collection: collection,
    names: tvmmBehaviorNames, rowKind: "tvmm-behavior",
    health: "tarwin-tvmm-health")
}

func androidCoverageHealth(
  root: String, ref: Reference, key: String, collection: UUID
) -> CoverageHealth? {
  singleBehaviorHealth(
    root: root, ref: ref, key: key, collection: collection,
    names: androidBehaviorNames, rowKind: "android-behavior",
    health: "tarwin-android-health")
}


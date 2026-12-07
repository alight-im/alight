import NetworkInterface
import VirtioGuest

// The translation of the `NetworkInterface` family's exact receive-filter
// semantics onto virtio-net's best-effort hardware filtering. Hardware
// programming is an admission optimization only — the specification's own
// note has unwanted packets still arriving — so exactness never depends on
// the device: the software admission test of `NetworkReceiveFilter.accepts`
// decides every received frame, and the hardware program merely keeps
// unwanted traffic off the ring.

/// The virtio filtering state that implements one family receive filter.
///
/// The mapping is exact: promiscuous mode is the family bit; nil multicast
/// evidence (every group address passes) is all-multicast receive; any
/// other list is all-multicast off with the exact group table programmed.
/// The unicast table is always empty because the device already passes the
/// station's configured address by the drop rule of §5.1.6.5.2.1, and no
/// family state admits another individual destination. Broadcast needs no
/// programming at all: the suppression mode that could block it lives in
/// CTRL_RX_EXTRA, which this driver never negotiates.
public func virtioNetRxFilterTarget(_ filter: NetworkReceiveFilter) -> NetRxFilterState {
  NetRxFilterState(
    promiscuous: filter.promiscuous,
    allMulticast: filter.multicast == nil,
    multicastTable: (filter.multicast ?? []).map { $0.bytes })
}

/// Whether a target is wire-valid for the device: the family validation of
/// individual addresses in the group list is upstream, but the table shape
/// still has to satisfy the specification's driver requirements before the
/// steering lane may program it.
public func virtioNetRxFilterTargetValid(_ target: NetRxFilterState) -> Bool {
  NetRxFilterCommand.validatedMacTableSet(unicast: target.unicastTable, multicast: target.multicastTable)
    != nil
}

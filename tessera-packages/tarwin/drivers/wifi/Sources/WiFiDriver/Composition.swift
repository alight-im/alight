// Composition of the station MLME with its connected network interface.
//
// The two objects share one radio but not one decision: the MLME consumes
// management and EAPOL evidence, while the network data path consumes only
// connected ordinary data. This type is the ordering boundary between them.

/// One serialized station composition: the MLME binding first, then the
/// network interface on exactly the association edges the machine emits.
///
/// The composition is intentionally small. It does not reinterpret frames,
/// does not infer connection from traffic and does not treat hardware
/// silence as teardown. `.connected` is the only edge that raises link and
/// admits network data; `.clearKeys` or terminal failure is the edge that
/// lowers it. Radio indications are offered to both consumers because the
/// two frame classes are disjoint by construction: EAPOL stays with the
/// MLME and never reaches the network path, while ordinary data is noise to
/// the MLME. Before constructing the MLME and interface, a real composition
/// creates one `WiFiSequenceNumbers` and passes it to both; independent
/// non-QoS sequence counters are receiver-visible duplicate-detection bugs,
/// not implementation details.
public final class WiFiStationInterfaceComposition<H: WiFiHardware> {
  public private(set) var binding: WiFiStationBinding<H>
  public let network: WiFiNetworkInterface
  /// Called after link actually changes. The composition runtime uses this
  /// to make the network stack query the endpoint; it is never invoked for
  /// repeated edges or failure before connection. The QoS data-form bit is
/// copied from the MLME's association evidence on that edge, never inferred
/// by the network path.
  public var linkChanged: (@Sendable () -> Void)?
  /// Called when radio input wrote a completion while the network stack
  /// was idle. Ring-originated service still returns its own notification
  /// because the caller of `serviceNetwork` is the loop that can signal.
  public var signalStack: (@Sendable () -> Void)?

  public init(
    binding: WiFiStationBinding<H>, network: WiFiNetworkInterface,
    linkChanged: (@Sendable () -> Void)? = nil,
    signalStack: (@Sendable () -> Void)? = nil
  ) {
    self.binding = binding
    self.network = network
    self.linkChanged = linkChanged
    self.signalStack = signalStack
  }

  /// Apply one clock or control input and reflect the machine's exact
  /// association edges on the interface. Hardware refusal propagates
  /// unchanged: half-applied radio state remains the binding's failure
  /// evidence and is never hidden by interface manipulation here.
  @discardableResult
  public func apply(_ input: WiFiMLME.Input) throws -> [WiFiMLME.Action] {
    let actions = try binding.apply(input)
    reflect(actions)
    return actions
  }

  /// Feed one hardware indication at the composition's clock time. The
  /// network path is offered the same byte-exact frame after the MLME has
  /// consumed it; its own type/address/SNAP rules decide whether it is
  /// network payload. No frame is copied a second time for demultiplexing
  /// beyond the copies each consumer independently makes.
  @discardableResult
  public func receive(_ indication: WiFiIndication, atNs: UInt64) throws -> [WiFiMLME.Action] {
    let actions = try binding.receive(indication, atNs: atNs)
    if network.received(frame: indication.frame) { signalStack?() }
    reflect(actions)
    return actions
  }

  /// One serialized network-ring service turn. Returns whether the network
  /// stack needs its completion-ring signal.
  @discardableResult
  public func serviceNetwork() -> Bool { network.service() }

  func reflect(_ actions: [WiFiMLME.Action]) {
    for action in actions {
      switch action {
      case .connected:
        if network.connected(usesQoS: binding.mlme.associationUsesQoS) { linkChanged?() }
      case .powerSave(let active):
        network.setPowerSave(active)
      case .clearKeys, .failed:
        if network.disconnected() { linkChanged?() }
      case .transmit, .tune, .scanChannel, .installKeys, .installGroupKey:
        break
      }
    }
  }
}

import TarwinNet
import TarwinPower

/// The sleep-arming state of one network device whose wake patterns the
/// kernel matches. `WakeSourceRegistry.armForSleep` calls its platform once
/// for every registration, while the worker tap and `PacketWakeWatch` belong
/// to the device as a whole: this binding attaches them for the device's
/// first armed pattern of a sleep, shares them with its other patterns and
/// removes them when the last pattern is disarmed. Pin one beside the
/// device's worker and watch, and pass it exactly the network-pattern
/// registrations of that device which the registry is arming or disarming.
///
/// The registry calls `arm` and `disarm` under the serialization that owns
/// the sleep transition, so the binding needs no atomic state of its own.
/// A refusal leaves the binding unchanged, which is the registry's arming
/// contract; if resume cannot untap the worker the last registration stays
/// marked armed and the recovery path retries the same operation. The
/// binding is not copyable: a copied count would let two state machines
/// speak for the one device tap.
public struct PacketWakeDeviceBinding: ~Copyable, Sendable {
  /// Network-pattern registrations of this device still armed for the
  /// attached sleep.
  public private(set) var armedPatternCount = 0
  /// The sleep whose tap is attached, or zero while the device has none.
  public private(set) var attachedSleep: UInt64 = 0

  public init() {}

  /// Account for `source` being armed for `token`. The first network
  /// pattern attaches the device's receive-path tap; later patterns of the
  /// same device and sleep share it. False, changing nothing, when the
  /// source is not a network pattern of `device`, the token is not the one
  /// already attached, or the worker or watch refuses the tap.
  ///
  /// `kick`, `match` and `woke` have the same ownership and serialization
  /// meaning as in `NetWorker.beginPacketWake`; in particular `match` must
  /// answer `WakeSourceRegistry.matchPacket` for this device under the
  /// registry's lock when a packet arrives, after arming has finished. They
  /// are device-level operations, not properties of one registration, so a
  /// correct composition passes the same closures for every pattern; only
  /// the arm that attaches the tap hands them to the worker.
  @discardableResult
  public mutating func arm(
    _ source: WakeSource, device: UInt64, token: UInt64,
    worker: NetWorker, watch: UnsafePointer<PacketWakeWatch>,
    gate: UnsafePointer<WakeGate>, kick: @escaping () -> Void,
    match: @escaping PacketWakeMatch, woke: ((WakeEvent) -> Void)? = nil
  ) -> Bool {
    guard source.kind == .networkPattern, source.device == device, source.pattern != nil,
      token != 0
    else { return false }
    if armedPatternCount == 0 {
      guard
        worker.beginPacketWake(
          sleep: token, watch: watch, gate: gate, kick: kick, match: match, woke: woke)
      else { return false }
      attachedSleep = token
    } else {
      guard attachedSleep == token else { return false }
    }
    armedPatternCount += 1
    return true
  }

  /// Account for `source` being disarmed for `token`. The tap and watch are
  /// closed only when the device's last armed pattern of the sleep goes
  /// away, so several registrations never open or close them once per
  /// pattern. False, changing nothing, when the source is not a network
  /// pattern of `device`, this binding has nothing armed for `token`, or the
  /// worker does not untap it. The registry's armed tokens remain the exact
  /// per-registration truth; the binding deliberately does not duplicate
  /// that variable-sized identity set, so its caller must be the registry's
  /// serialized disarm path.
  @discardableResult
  public mutating func disarm(
    _ source: WakeSource, device: UInt64, token: UInt64,
    worker: NetWorker, watch: UnsafePointer<PacketWakeWatch>
  ) -> Bool {
    guard source.kind == .networkPattern, source.device == device, source.pattern != nil,
      armedPatternCount != 0, attachedSleep == token
    else { return false }
    if armedPatternCount > 1 {
      armedPatternCount -= 1
      return true
    }
    guard worker.endPacketWake(sleep: token, watch: watch) else { return false }
    armedPatternCount = 0
    attachedSleep = 0
    return true
  }
}

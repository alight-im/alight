import AlightKeys
import AlightKeysClient
import Crypto
import Foundation
import KwiftLog
import MeshScaleCore
import MeshScaleWireGuard

/// The pair-key broker: the agent's half of rotating transport keys.
///
/// WireGuard sessions mix a preshared key into every handshake (Noise
/// `psk2`), so the transport's confidentiality never rests on curve
/// cryptography alone: a harvester recording mesh traffic today needs the
/// pair keys — not a quantum computer — to open it, and pair keys live
/// nowhere but the two devices and the authority's derivations. Keys
/// rotate hourly; both ends pull the same hour's key from the authority
/// independently, so rotation costs the mesh nothing but a few signed
/// requests an hour.
///
/// The broker's whole job is keeping the engine's rotating table warm:
/// the current hour and the next, for every peer in the map that carries
/// an ACS device. The engine does the rest — initiation picks the current
/// hour's key, responding answers with the key of the hour the initiation
/// was stamped, so the boundary never interrupts traffic.
public actor PairKeyBroker {
  /// The purpose pair keys are brokered for — one purpose per consumer of
  /// the hierarchy, so a transport compromise never reaches anything else.
  public static let purpose = "meshscale-transport"

  let device: ACSKeyDevice
  let engine: UserspaceWireGuardEngine
  /// WireGuard public key → ACS device, from the latest network map.
  var deviceByKey: [WireGuardPublicKey: String] = [:]
  /// Pulled keys: ACS device → hour → key. `refresh` rewrites the hours it
  /// keeps, so this never grows beyond two entries per peer.
  var keys: [String: [UInt64: PresharedKey]] = [:]
  var refreshTask: Task<Void, Never>?

  public init(device: ACSKeyDevice, engine: UserspaceWireGuardEngine) {
    self.device = device
    self.engine = engine
  }

  /// A new network map: learn which peers carry ACS devices, drop the
  /// ones that left, pull for the ones that arrived.
  public func updatePeers(_ peers: [Peer]) async {
    var mapping: [WireGuardPublicKey: String] = [:]
    for peer in peers {
      if let acsDevice = peer.acsDevice {
        mapping[peer.publicKey] = acsDevice
      }
    }
    let previous = deviceByKey
    deviceByKey = mapping
    for key in Set(previous.keys).subtracting(mapping.keys) {
      if let deviceID = previous[key] { keys[deviceID] = nil }
      await engine.clearRotatingKeys(for: key)
    }
    await refresh()
  }

  /// Pull the current and next hour's key for every mapped peer and push
  /// them to the engine. Next-hour keys are pulled ahead on purpose:
  /// brokering is derivation server-side, so future hours cost the
  /// authority nothing, and the boundary never waits on a network round
  /// trip.
  public func refresh() async {
    let hour = KeyRotation.hour()
    for (publicKey, deviceID) in deviceByKey {
      var hours: [UInt64: PresharedKey] = [:]
      for target in [hour, hour + 1] {
        do {
          let pair = try await device.pairKey(with: deviceID, purpose: Self.purpose, hour: target)
          hours[pair.hour] = PresharedKey(raw: pair.key.withUnsafeBytes { Data($0) })
        } catch {
          #log(.notice, "pair-key pull failed; keeping what the hour already has", in: "meshscale.agent") {
            "error" => "\(error)"
            "peer" => publicKey.description
          }
          // A failed pull keeps the previous table entry: the overlap
          // window carries traffic while the authority is unreachable.
          if let existing = keys[deviceID]?[target] { hours[target] = existing }
        }
      }
      if !hours.isEmpty {
        keys[deviceID] = hours
        await engine.updateRotatingKeys(hours, for: publicKey)
      }
    }
  }

  /// The hourly refresh timer. Skewed devices pull when their own clock
  /// crosses — the acceptance window means that is fine.
  public func start() {
    refreshTask?.cancel()
    refreshTask = Task { [weak self] in
      while !Task.isCancelled {
        // Wake just after the next hour boundary, plus a small jitter so
        // a fleet's pulls never align into one thundering minute.
        let now = Date().timeIntervalSince1970
        let nextBoundary = (floor(now / 3600) + 1) * 3600
        let jitter = Double.random(in: 5 ... 60)
        do {
          try await Task.sleep(for: .seconds(nextBoundary - now + jitter))
        } catch {
          return
        }
        await self?.refresh()
      }
    }
  }

  public func stop() {
    refreshTask?.cancel()
    refreshTask = nil
  }
}

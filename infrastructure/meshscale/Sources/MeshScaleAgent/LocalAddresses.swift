import Foundation
import MeshScaleCore

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// The device's own IPv6 addresses, as WireGuard endpoint candidates. The
/// mesh is IPv6 only: a global address is reachable as it is, and peers on
/// the same network can use it too, so there is no separate private
/// candidate to find.
enum LocalAddresses {
  /// Every IPv6 address on an up, non-loopback interface, except
  /// link-local ones (useless beyond the link), the tunnel's own and
  /// anything inside the mesh pool.
  static func ipv6(pool: IPPrefix?) -> [String] {
    var head: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&head) == 0, let first = head else { return [] }
    defer { freeifaddrs(head) }
    var addresses: [String] = []
    var cursor: UnsafeMutablePointer<ifaddrs>? = first
    while let entry = cursor {
      defer { cursor = entry.pointee.ifa_next }
      let flags = Int32(entry.pointee.ifa_flags)
      guard let socketAddress = entry.pointee.ifa_addr,
        socketAddress.pointee.sa_family == sa_family_t(AF_INET6),
        flags & Int32(IFF_UP) != 0, flags & Int32(IFF_LOOPBACK) == 0
      else { continue }
      let bytes = socketAddress.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { pointer in
        withUnsafeBytes(of: pointer.pointee.sin6_addr) { Array($0) }
      }
      guard let address = MeshAddress(bytes: bytes),
        !IPPrefix.linkLocal.contains(address), !(pool?.contains(address) ?? false)
      else { continue }
      addresses.append(address.description)
    }
    return addresses
  }
}

extension IPPrefix {
  /// `fe80::/10`: valid only on one link.
  static let linkLocal = IPPrefix(cidr: "fe80::/10")!
}

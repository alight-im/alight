import Dispatch
import Foundation
import KwiftLog

#if canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#elseif canImport(Darwin)
  import Darwin
#endif

/// Asks the system resolver, the way every other program on the machine
/// does (`getaddrinfo` for any address family, as curl and URLSession ask),
/// for each mesh name, and logs what it answers. Magic DNS answering is not
/// enough: a name only works when the system resolver routes it there.
enum SystemResolverCheck {
  /// Logs where the system resolver is configured to send queries.
  static func logConfiguration() {
    let path = "/etc/resolv.conf"
    let target = try? FileManager.default.destinationOfSymbolicLink(atPath: path)
    let contents = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
    let directives = contents.split(separator: "\n").map(String.init)
      .filter { !$0.hasPrefix("#") && !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    #log(.info, "the system resolver configuration", in: "meshscale.dns") {
      "file" => path
      "link" => target
      "directives" => directives
    }
  }

  /// Resolves every name and logs each answer or failure; true when every
  /// name resolved.
  @discardableResult
  static func check(_ names: [String]) async -> Bool {
    var resolved = true
    for name in names {
      let started = ContinuousClock.now
      // getaddrinfo waits for network replies. Keep that wait off the
      // cooperative executor used by Magic DNS to answer the query.
      let result = await withCheckedContinuation { continuation in
        DispatchQueue.global(qos: .utility).async {
          continuation.resume(returning: resolve(name))
        }
      }
      let duration = ContinuousClock.now - started
      switch result {
      case .success(let addresses):
        #log(.info, "a mesh name resolves through the system resolver", in: "meshscale.dns") {
          "name" => name
          "addresses" => addresses
          "duration" => duration
        }
      case .failure(let failure):
        resolved = false
        #log(.error, "a mesh name does not resolve through the system resolver", in: "meshscale.dns") {
          "name" => name
          "error" => failure.description
          "code" => failure.code
          "duration" => duration
        }
      }
    }
    return resolved
  }

  struct Failure: Error {
    var code: Int32
    var description: String
  }

  /// `getaddrinfo(name, AF_UNSPEC)`: the addresses, or the resolver's error.
  static func resolve(_ name: String) -> Result<[String], Failure> {
    var hints = addrinfo()
    hints.ai_family = AF_UNSPEC
    #if canImport(Glibc)
      hints.ai_socktype = Int32(SOCK_STREAM.rawValue)
    #else
      hints.ai_socktype = SOCK_STREAM
    #endif
    var list: UnsafeMutablePointer<addrinfo>?
    let code = getaddrinfo(name, nil, &hints, &list)
    guard code == 0 else {
      return .failure(Failure(code: code, description: String(cString: gai_strerror(code))))
    }
    defer { freeaddrinfo(list) }
    var addresses: [String] = []
    var cursor = list
    while let entry = cursor?.pointee {
      var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
      if getnameinfo(entry.ai_addr, entry.ai_addrlen, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
        let address = String(cString: host)
        if !addresses.contains(address) { addresses.append(address) }
      }
      cursor = entry.ai_next
    }
    return .success(addresses)
  }
}

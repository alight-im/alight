import Foundation

// Portable namespace enumeration for release trees. Archive object paths are
// part of the wire contract and always use `/` between components, while a
// host filesystem enumerator may use a different separator for the same
// nested object. Enumerating component by component keeps those namespaces
// separate: a nested directory gains canonical slash-separated components on
// every host, and a literal backslash in one POSIX filename remains bytes in
// that component rather than becoming a false directory boundary.
struct PortableTreeObject {
  var path: String
  var isDirectory: Bool
}

enum PortableTreeEnumerationError: Error {
  case unreadableRoot
  case unreadableObject(String)
  case nonRegularObject(String)
}

/// Enumerate every regular file and real directory below `root`, rejecting
/// links and special objects. Order is deliberately unspecified: callers that
/// emit bytes or errors sort the canonical paths they need, so host directory
/// enumeration order never becomes part of the packaging contract.
func enumeratePortableTree(root: URL) throws -> [PortableTreeObject] {
  var objects: [PortableTreeObject] = []
  var pending: [(url: URL, components: [String])] = [(root, [])]
  let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey]

  while let state = pending.popLast() {
    let names: [String]
    do {
      names = try FileManager.default.contentsOfDirectory(atPath: state.url.path)
    } catch {
      if state.components.isEmpty { throw PortableTreeEnumerationError.unreadableRoot }
      throw PortableTreeEnumerationError.unreadableObject(state.components.joined(separator: "/"))
    }

    for name in names {
      let components = state.components + [name]
      let path = components.joined(separator: "/")
      let url = state.url.appendingPathComponent(name)
      guard let values = try? url.resourceValues(forKeys: keys) else {
        throw PortableTreeEnumerationError.unreadableObject(path)
      }
      guard values.isSymbolicLink != true else {
        throw PortableTreeEnumerationError.nonRegularObject(path)
      }
      if values.isDirectory == true {
        objects.append(PortableTreeObject(path: path, isDirectory: true))
        pending.append((url: url, components: components))
      } else if values.isRegularFile == true {
        objects.append(PortableTreeObject(path: path, isDirectory: false))
      } else {
        throw PortableTreeEnumerationError.nonRegularObject(path)
      }
    }
  }
  return objects
}

// Host helper for run.sh: copy the signed `tessera.init` member out of the
// interoperability boot-set archive, so the guest carries exactly the image
// bytes the hosted loader tests authenticate, and write the root certificate
// of its chain separately.  The guest pins that certificate as its trust
// store, the way an installation pins its roots outside the images it loads.
import Foundation

func little(_ bytes: [UInt8], _ at: Int, _ width: Int) -> Int {
  var value = 0
  for index in 0..<width { value |= Int(bytes[at + index]) << (index * 8) }
  return value
}

let arguments = CommandLine.arguments
guard arguments.count == 4,
  let archive = FileManager.default.contents(atPath: arguments[1]).map(Array.init),
  archive.count >= 24
else {
  FileHandle.standardError.write(Data("usage: extract ARCHIVE IMAGE ROOT\n".utf8))
  exit(2)
}
var position = little(archive, 16, 8)
for _ in 0..<little(archive, 8, 4) {
  guard position < archive.count else { break }
  let length = Int(archive[position])
  position += 1
  guard length < 128, position + length + 57 <= archive.count else { break }
  let path = Array(archive[position..<(position + length)])
  position += length
  let offset = little(archive, position, 8)
  let size = little(archive, position + 16, 8)
  if path == Array("tessera.init".utf8) {
    guard archive[position + 24] == 0, offset <= archive.count, size <= archive.count - offset
    else { break }
    let image = Data(archive[offset..<(offset + size)])
    // The chain is the TSG1 envelope's text: an object of two arrays of
    // base64 certificates, each ending in its root.
    guard let start = image.range(of: Data("{\"ed25519\":[".utf8))?.lowerBound,
      let end = image[start...].firstIndex(of: UInt8(ascii: "}")),
      let chain = try? JSONSerialization.jsonObject(with: image[start...end]) as? [String: [String]],
      let root = chain["ed25519"]?.last.flatMap({ Data(base64Encoded: $0) }),
      FileManager.default.createFile(atPath: arguments[2], contents: image),
      FileManager.default.createFile(atPath: arguments[3], contents: root)
    else { break }
    exit(0)
  }
  position += 57
}
FileHandle.standardError.write(Data("the archive has no stored tessera.init member\n".utf8))
exit(1)

import Darwin
import Foundation

// QEMU's QMP socket is an external wire protocol, so JSON is required here.
func qmpRead(_ output: FileHandle, _ key: String) throws {
  let end = ContinuousClock.now + .seconds(3)
  var bytes: [UInt8] = []
  while .now < end && bytes.count < 16384 {
    var descriptor = pollfd(fd: output.fileDescriptor, events: Int16(POLLIN), revents: 0)
    guard poll(&descriptor, 1, 500) >= 0 else { throw Failure("QMP read failed") }
    var byte: UInt8 = 0
    if Darwin.read(descriptor.fd, &byte, 1) != 1 { continue }
    if byte != 10 {
      bytes.append(byte)
      continue
    }
    guard let message = try JSONSerialization.jsonObject(with: Data(bytes)) as? [String: Any],
      message["error"] == nil
    else { throw Failure("QMP refused the command") }
    if message[key] != nil { return }
    bytes.removeAll()
  }
  throw Failure("Missing QMP " + key)
}

func qmpExecute(
  _ input: FileHandle, _ output: FileHandle, _ command: String, _ arguments: [String: Any]
) throws {
  var message = try JSONSerialization.data(withJSONObject: ["execute": command, "arguments": arguments])
  message.append(10)
  try input.write(contentsOf: message)
  try qmpRead(output, "return")
}

func qmpConnect(_ input: FileHandle, _ output: FileHandle) throws {
  try qmpRead(output, "QMP")
  try qmpExecute(input, output, "qmp_capabilities", [:])
}

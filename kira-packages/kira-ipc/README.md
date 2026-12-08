# KiraIpc

Typed IPC for Kira programs. A message type is an ordinary declaration with one
annotation on it; its encoder, its decoder and its empty value are generated.

The IPC guide is in `../../docs/kira-packages/Sources/KiraPackagesDocumentation/KiraIPCGuide.swift`.

## Examples

```bash
kira run Examples/typed-messages
```

Round-trips a message with a nested struct, an array and an enum payload; shows a
truncated frame decoding to a value with `ok()` false; and reads one declaration
of a message with a **newer** build's copy of it, in both directions.

```bash
kira run Examples/typed-channel
```

A service and its caller over a real channel: publish, connect, accept, a typed
request one way and a typed answer the other, correlated by call number.

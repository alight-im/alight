# swift-packages

Swift libraries the public mirror publishes.

| Folder | What it is |
| --- | --- |
| `ai-sdk/` | The AI SDK, as five SwiftPM packages: `ai-core`, `ai-gateway`, `anthropic`, `openai`, `openrouter` |
| `ai-subscriptions/` | Signing in to ChatGPT subscriptions (OpenAI sign-in, the Codex backend and its live voice calls) and calling models with them, plus the provider-neutral OAuth token endpoint and usage windows; kept apart from the AI SDK. Public |
| `model-board/` | ModelBoard: the model registry (models, providers, efforts) under the AI SDK |
| `kwift-db/` | KwiftDB: the database, sync server and replicas, and sync over QUIC (`KwiftDBQUIC`) |
| `kten/` | Kten: typed binary values and `Codable` persistence |
| `klist/` | Klist: reads `.klist` files, the typed XML settings format, as property-list-shaped values (`Klist.dictionary`) or `Decodable` types (`KlistDecoder`); Foundation only |
| `kwift-log/` | KwiftLog: the `#log` macro's structured logging, with compile-time level gates, lazy field capture, per-subsystem runtime filtering and text or JSON backends |
| `alight-keys/` | AlightKeys: the symmetric key hierarchy every Alight service shares — deterministic HKDF-SHA256 derivation along typed paths so rotation costs no distribution, AES-256-GCM sealing with bound contexts and pair-key brokering. Foundation and swift-crypto only, so every device target links it |
| `swallowed-error-check/` | Build plugin `SwallowedErrorCheck` that fails a build on `try?` and on an empty `catch`; applied to every target of the AI SDK and ModelBoard |

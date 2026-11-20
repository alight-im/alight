# AI subscriptions

Signing in to ChatGPT subscriptions and calling OpenAI's models with those
logins through the Swift AI SDK, plus the provider-neutral pieces every
subscription login shares. It is kept apart from the AI SDK on purpose: the
Codex backend is not a public API.

| Area | Types |
| --- | --- |
| OpenAI | `OpenAISignIn`, `CodexOAuthSession`, `CodexOAuthTokens`, `CodexOAuthTokenStore`, `CodexOAuthTransport`, `CodexBackend` |
| Codex voice | `CodexRealtimeCall`, `CodexRealtimeEvent`, `CodexRealtimeAudio`, `CodexRealtimeHandoff` |
| OAuth | `OAuthTokenEndpoint` (posts to a token endpoint and reads its grant), `OAuthTokenGrant` |
| Usage | `SubscriptionQuota` and `SubscriptionQuotaWindow`, read from the providers' rate-limit headers |

It depends on the AI SDK (`ai-core`, `openai`) and ModelBoard by path, so it
builds inside the monorepo layout: `swift-packages/ai-subscriptions` beside
`swift-packages/ai-sdk` and `swift-packages/model-board`.

## Develop

```sh
swift build
swift test --filter AISubscriptionsTests
```

CI checks out the AI SDK and ModelBoard beside this repository and runs every
test on macOS 27, the iOS 27 simulator and Linux. The package is developed in
the Tessera monorepo and mirrored here by Cairn; the version is the `version`
constant in `Package.swift`, and `RELEASE.md` holds the current week's notes.

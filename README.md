# Openfeature Swift Client Provider

This repository contains the OFREP *(openfeature remote evaluation protocol)* Swift OpenFeature provider for accessing your feature flags with the [OFREP protocol](https://github.com/open-feature/protocol/).

In conjuction with the [OpenFeature SDK](https://openfeature.dev/docs/reference/concepts/provider) you will be able to evaluate your feature flags in your **iOS**/**tvOS**/**macOS**/**watchOS** applications (iOS 15+, tvOS 15+, macOS 12+, watchOS 9+; requires OpenFeature Swift SDK 0.7.x).

## Dependency Setup

### Swift Package Manager

In the dependencies section of `Package.swift` add:
```swift
.package(url: "https://github.com/open-feature/ofrep-swift-client-provider", from: "0.1.0")
```

and in the target dependencies section add:
```swift
.product(name: "OFREPClientProvider", package: "ofrep-swift-client-provider"),  
```

### Xcode Dependencies

You have two options, both start from File > Add Packages... in the code menu.

First, ensure you have your GitHub account added as an option (+ > Add Source Control Account...). You will need to create a [Personal Access Token](https://github.com/settings/tokens) with the permissions defined in the Xcode interface.

1. Add as a remote repository
    * Search for `git@github.com:open-feature/ofrep-swift-client-provider.git` and click "Add Package"
2. Clone the repository locally
    * Clone locally using your preferred method
    * Use the "Add Local..." button to select the local folder

**Note:** Option 2 is only recommended if you are making changes to the SDK. You will also need to add the relevant OpenFeature SDK dependency manually.

## Getting started

### Initialize the provider

OFREP  provider needs to be created and then set in the global OpenFeatureAPI. 

The only required option to create an `OfrepClientProvider` is the URL to your OFREP API instance.

```swift
import OFREPClientProvider
import OpenFeature


let options = OfrepProviderOptions(endpoint: "https://your_domain.io")
let provider = OfrepClientProvider(options: options)

let evaluationContext = ImmutableContext(targetingKey: "myTargetingKey")
OpenFeatureAPI.shared.setProvider(provider: provider, initialContext: evaluationContext)
```

The evaluation context is the way for the client to specify contextual data that the flag management system uses to evaluate the feature flags, it allows to define rules on the flag.

The `setProvider()` function is synchronous and returns immediately, however this does not mean that the provider is ready to be used. An asynchronous network request to the flag management system to fetch all the flags configured for your application must be completed by the provider first. The provider will then emit a `READY` event indicating you can start resolving flags.

If you prefer to wait until the fetch is done you can use the `async/await` compatible API available for waiting the Provider to become ready:

```swift
await OpenFeatureAPI.shared.setProviderAndWait(provider: provider, initialContext: evaluationContext)
```

### Local cache

The provider keeps its last successful evaluation in a `CacheStorage`. When it starts with a matching stored evaluation, it emits `STALE` right away and serves those flags with reason `CACHED`, then emits `READY` once the network confirms them (`ERROR` if that fails, with the cached flags still readable). Wait for `READY` for confirmed values, or accept `STALE` for cached ones.

If the cache key changes on a context change, the previous flags are dropped right away. By default the key is a hash of the endpoint, the auth headers (`Authorization`, `api-key`, `x-api-key`, `x-auth-token`, `x-access-token`) and the `targetingKey`; `cacheKeyGenerator` (default `OfrepProviderOptions.defaultCacheKey`) can change it, for example by appending context attributes to `defaultCacheKey(input)`.

The default storage, `InMemoryCacheStorage`, does not survive an app restart. To keep flags across launches, implement `CacheStorage`. Each entry has its own `key` (a hex hash of the cache key), so several providers can share one storage. Calls never run while the provider holds its lock:

```swift
final class DefaultsCacheStorage: CacheStorage {
    private func name(_ key: String) -> String { "my.app.ofrep.flags.\(key)" }
    func load(key: String) -> Data? { UserDefaults.standard.data(forKey: name(key)) }
    func save(key: String, data: Data) { UserDefaults.standard.set(data, forKey: name(key)) }
    func remove(key: String) { UserDefaults.standard.removeObject(forKey: name(key)) }
}

let options = OfrepProviderOptions(
    endpoint: "https://your_domain.io",
    cacheStorage: DefaultsCacheStorage(),
    cacheTTL: 7 * 24 * 60 * 60)  // seconds; default 30 days
```

To turn the cache off, pass `cacheEnabled: false`; flags are then kept in memory only for the current context.

Flag values are stored as unencrypted JSON; use encrypted storage if they are sensitive.

### Update the Evaluation Context

During the usage of your application it may appears that the `EvaluationContext` should be updated. For example if a not logged in user, authentify himself you will probably have to update the evaluation context.

```swift
let ctx = ImmutableContext(targetingKey: "myNewTargetingKey")
OpenFeatureAPI.shared.setEvaluationContext(evaluationContext: ctx)
```

`setEvaluationContext()` is a synchronous function similar to `setProvider()` and will fetch the new version of the feature flags based on this new `EvaluationContext`.

### Evaluate a feature flag
The client is used to retrieve values for the current `EvaluationContext`. For example, retrieving a boolean value for the flag **"my-flag"**:

```swift
let client = OpenFeatureAPI.shared.getClient()
let result = client.getBooleanValue(key: "my-flag", defaultValue: false)
```

OFREP supports different all OpenFeature supported types of feature flags, it means that you can use all the accessor directly
```swift
// Bool
client.getBooleanValue(key: "my-flag", defaultValue: false)

// String
client.getStringValue(key: "my-flag", defaultValue: "default")

// Integer
client.getIntegerValue(key: "my-flag", defaultValue: 1)

// Double
client.getDoubleValue(key: "my-flag", defaultValue: 1.1)

// Object
client.getObjectValue(key: "my-flag", defaultValue: Value.structure(["key": Value.integer(1234)]))
```

> [!NOTE]  
> If you add a new flag in your flag management system, expect some delay before having it available for the provider.
> Refreshing the cache from remote happens when setting a new provider and/or evaluation context in the global OpenFeatureAPI, but also when a configuration change is detected during the polling or announced over SSE.

### Real-time updates (SSE)

When the bulk evaluation response contains `eventStreams` the provider connects to every entry of type `sse`.

- On a `refetchEvaluation` event the provider re-fetches the flags, sending the event's `etag` and `lastModified` as the `flagConfigEtag` and `flagConfigLastModified` query parameters. Events received in quick succession are merged into one request.
- Streams are handled by [LaunchDarkly's swift-eventsource](https://github.com/launchdarkly/swift-eventsource). A dropped stream reconnects with exponential backoff (1 to 60 seconds), sends `Last-Event-ID`, and re-fetches the flags once it is back. Polling, if enabled with `pollInterval`, runs only while a stream is down.
- After the app has been in the background for the server's `inactivityDelaySec` (120 seconds by default), the streams close. When the app returns, they reconnect and all flags are re-fetched without the ETag. Set `inactivityDelay` to override the delay.
- On a context change the streams close, and the ones advertised for the new context open.
- The SSE URLs are opaque and may carry credentials: they are never logged, and `headers` are only sent to the OFREP API.

#### Custom SSE payloads

By default the SSE `data` is parsed as the OFREP JSON payload, `{"type": "refetchEvaluation", "etag": "...", "lastModified": 1771622898}`. If your SSE service wraps that payload, for example Ably nests it under `data`, supply your own `SseEventParser`:

```swift
struct AblySseEventParser: SseEventParser {
    func parse(_ message: SseMessage) throws -> OfrepSseEvent? {
        guard let envelope = try JSONSerialization.jsonObject(with: Data(message.data.utf8)) as? [String: Any],
              let payload = envelope["data"] else {
            return nil // ignore the message
        }
        let json = try (payload as? String).map { Data($0.utf8) } ?? JSONSerialization.data(withJSONObject: payload)
        return try OfrepSseEvent.decode(json: json)
    }
}

let options = OfrepProviderOptions(endpoint: "https://your_domain.io", sseEventParser: AblySseEventParser())
```

Return `nil`, or throw, to ignore a message. Only events of type `refetchEvaluation` trigger a re-fetch.

### Handling Provider Events

When setting the provider or the context *(via `setEvaluationContext()` or `setProvider()`)* some events can be triggered to know the state of the provider.

To listen to them you can add an event handler via the `OpenFeatureAPI` shared instance:

```swift
OpenFeatureAPI.shared.observe().sink { event in
    if case .error(let details) = event {
        // An error has been emitted, see details?.errorCode / details?.message
    }
}
```

#### Existing type of events are:
- `.ready`: Provider is ready.
- `.error`: Provider in error.
- `.configurationChanged`: Configuration has changed in the flag management system.
- `.stale`: Provider has not the latest version of the feature flags.
- `.reconciling`: Provider is fetching flags for a new evaluation context.
- `.contextChanged`: Provider has finished fetching flags for the new evaluation context.

Each event carries optional `ProviderEventDetails`. New subscribers first receive an event reflecting the provider's current status.

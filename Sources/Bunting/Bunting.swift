import Foundation
import Observation

#if os(iOS) || os(tvOS) || os(visionOS)
    import UIKit
#elseif os(macOS)
    import AppKit
#endif

/// Typealias for JSON data returned by JSON-type flags
public typealias JSONData = Data

/// Main API for interacting with Bunting feature flags
///
/// `Bunting` is the primary interface for accessing feature flags in your application. It provides:
/// - **Synchronous flag evaluation** with automatic caching for high performance
/// - **Type-safe flag access** for bool, string, int, double, date, and JSON values
/// - **Override system** for testing and debugging
/// - **Observable state** for SwiftUI integration
/// - **Automatic updates** with periodic polling when app enters foreground
///
/// ## Usage
///
/// Configure the shared instance early in your app lifecycle:
///
/// ```swift
/// try Bunting.configure(environment: .production)
/// ```
///
/// Then access flags anywhere:
///
/// ```swift
/// let showNewFeature = Bunting.shared.bool("feature/new_design", default: false)
/// if let config = Bunting.shared.jsonData("settings/advanced") {
///     // Use JSON data
/// }
/// ```
///
/// ## Evaluation Algorithm
///
/// Flags are evaluated using an ordered variant system:
/// 1. **Overrides**: If a developer override exists, return immediately
/// 2. **Cache lookup**: Check memoization cache for recent evaluations
/// 3. **Variant evaluation**: Process variants in order (first match wins):
///    - **Conditional variants**: Check all conditions; if all pass, return value
///    - **Test variants**: Deterministically bucket users; return group value if matched
///    - **Rollout variants**: Deterministically bucket users; return value if percentage matched
/// 4. **Fallback**: Return environment default value
///
/// ## Performance
///
/// Repeated reads skip evaluation:
/// - **Memoization**: Results cached per flag key, environment, context hash, override
///   state, and config version (not per call-site default)
/// - **Cache invalidation**: Automatic on configuration, environment, or override changes
///
/// ## Thread Safety
///
/// All public APIs are `@MainActor` isolated. Access is thread-safe from the main thread.
@Observable
@MainActor
public final class Bunting {
    /// The currently active environment (development, beta, or production)
    ///
    /// Changes to this property trigger flag re-evaluation and cache invalidation.
    /// Use ``setEnvironment(_:)`` to change this value.
    public private(set) var environment: BuntingEnvironment

    /// The current configuration loaded from the CDN
    ///
    /// `nil` if configuration hasn't been loaded yet or signature verification failed.
    /// When `nil`, flags return their default values (or cached values if available).
    /// Subscribe to configuration changes via ``eventsDelegate``.
    public private(set) var configuration: BuntingConfiguration?

    /// The device's local identifier loaded from Keychain
    ///
    /// `nil` if the local ID hasn't been loaded yet (check the first time you access flags).
    /// Used for deterministic user bucketing in tests and rollouts.
    /// Reset with ``resetIdentity()``.
    public private(set) var cachedLocalID: UUID?

    // MARK: - Internal components
    // All three are `nil` on preview instances (no Keychain, UserDefaults, disk,
    // or network). An unconfigured fallback instance (see ``shared``) has a `nil`
    // `configStore` only: flags resolve to defaults and overrides, no fetching.
    @ObservationIgnored private let identity: BuntingIdentity?
    @ObservationIgnored private let configStore: ConfigStore?
    @ObservationIgnored private let overridesStore: OverridesStore?
    @ObservationIgnored private let memoizationCache: MemoizationCache
    @ObservationIgnored private var overridesSnapshot: [String: OverrideValue] = [:]
    @ObservationIgnored private var overridesVersion: Int = 0
    @ObservationIgnored private var context: EvaluationContext
    @ObservationIgnored private var customAttributeResolver:
        EvaluationContext.CustomAttributeResolver
    @ObservationIgnored private var transientLocalID: UUID?

    // MARK: - Events Delegate

    /// Delegate to receive notifications about Bunting events
    ///
    /// Set this property to observe configuration fetch, signature verification,
    /// and override change events. The delegate is held as a weak reference.
    ///
    /// All delegate methods are called on the main actor.
    public weak var eventsDelegate: BuntingEventsDelegate? {
        didSet {
            // Update ConfigStore's delegate reference
            let delegate = eventsDelegate
            Task {
                await configStore?.setEventsDelegate(delegate)
            }
        }
    }

    // MARK: - Derived Metadata
    public var configVersion: String? { configuration?.configVersion }
    public var publishedAt: Date? { configuration?.publishedAt }

    /// Whether the active configuration's detached JWS was cryptographically
    /// verified by this process — a fresh fetch or a re-verified disk cache.
    ///
    /// `false` for the bundled seed (whose integrity story is verification at
    /// fetch time by `bunting-cli` plus the app bundle's code signature) and
    /// while no configuration is loaded.
    public private(set) var signatureVerified: Bool = false

    /// Where the active configuration came from (fetched, cache, or seed).
    /// `nil` until a configuration has loaded.
    public private(set) var configSource: ConfigSource?

    /// Wall-clock time of the last successful config fetch — a fresh 200
    /// whose config verified and decoded, or a 304 confirming the cached
    /// config is still current. `nil` until the first successful fetch this
    /// launch; not persisted across relaunches.
    public private(set) var lastFetchTime: Date?

    /// The ETag of the active configuration, if the server supplied one.
    /// `nil` until a configuration has been fetched from the network.
    public private(set) var etag: String?

    public var localID: UUID {
        if let id = cachedLocalID { return id }
        if let t = transientLocalID { return t }
        let temp = UUID()
        transientLocalID = temp
        return temp
    }

    /// A compact fingerprint of the flag configuration this client currently resolves.
    ///
    /// The fingerprint is a `<config_version>.<HEX>` string that encodes which
    /// resolution path every flag took for the active environment and this device's
    /// identity — not the values themselves. Pasted into the Bunting admin, it decodes
    /// back to each flag's resolved value and the reason it resolved that way, which
    /// makes it useful to attach to support tickets, logs, analytics, or QA reports.
    ///
    /// The string is returned as-is for the application to use however it wants.
    ///
    /// Returns `nil` until both a configuration and the device identity have loaded
    /// (the same precondition as flag evaluation). Local developer overrides are not
    /// reflected — the fingerprint describes the resolution the published artifact
    /// produces for this client.
    ///
    /// ```swift
    /// if let fingerprint = Bunting.shared.userFingerprint {
    ///     logger.info("config fingerprint: \(fingerprint)")
    /// }
    /// ```
    public var userFingerprint: String? {
        guard let config = configuration, let localID = cachedLocalID else {
            return nil
        }
        return ConfigFingerprint.compute(
            configuration: config,
            environment: environment,
            context: context,
            localID: localID,
            customAttributeResolver: customAttributeResolver
        )
    }

    // MARK: - Initialisation

    /// Designated initialiser. Passing `nil` components degrades the instance:
    /// a `nil` `configStore` disables fetching and cache I/O (flags resolve from
    /// `initialConfiguration`, overrides, and call-site defaults); `nil`
    /// `identity`/`overridesStore` disable Keychain and UserDefaults access.
    /// Preview instances pass all three as `nil` with state injected up front.
    private init(
        environment: BuntingEnvironment,
        context: EvaluationContext,
        customAttributeResolver: @escaping EvaluationContext.CustomAttributeResolver,
        identity: BuntingIdentity?,
        configStore: ConfigStore?,
        overridesStore: OverridesStore?,
        initialConfiguration: BuntingConfiguration? = nil,
        initialConfigSource: ConfigSource? = nil,
        initialOverrides: [String: OverrideValue] = [:],
        initialLocalID: UUID? = nil
    ) {
        self.environment = environment
        self.context = context
        self.customAttributeResolver = customAttributeResolver
        self.identity = identity
        self.configStore = configStore
        self.overridesStore = overridesStore
        self.memoizationCache = MemoizationCache()
        self.configuration = initialConfiguration
        self.configSource = initialConfigSource
        self.overridesSnapshot = initialOverrides
        self.cachedLocalID = initialLocalID

        // Preview instances have no backing components: their state was injected
        // above, so there is nothing to prime and nothing to poll for.
        if identity != nil || configStore != nil || overridesStore != nil {
            primeSnapshots()
            setupForegroundObserver()
        }
    }

    /// Standard path: loads the bootstrap plist and stands up the real components.
    private convenience init(
        environment: BuntingEnvironment,
        context: EvaluationContext,
        keychainAccessGroup: String?,
        customAttributeResolver: @escaping EvaluationContext.CustomAttributeResolver
    ) throws {
        let bootstrapConfig = try BootstrapConfig.load()
        let configStore = try ConfigStore(bootstrapConfig: bootstrapConfig)
        self.init(
            environment: environment,
            context: context,
            customAttributeResolver: customAttributeResolver,
            identity: BuntingIdentity(keychainAccessGroup: keychainAccessGroup),
            configStore: configStore,
            overridesStore: OverridesStore()
        )
    }

    /// Primes the in-memory snapshots from whichever components exist.
    private func primeSnapshots() {
        Task { [weak self] in
            guard let self else { return }
            await self.configStore?.loadCachedConfigIfNeeded()
            await self.overridesStore?.loadOverridesIfNeeded()

            // Load initial snapshots
            let configState = await self.configStore?.getConfigState()
            let overrides = await self.overridesStore?.getAllOverrides()
            let id: UUID?
            if let identity = self.identity {
                id = try? await identity.getLocalID()
            } else {
                id = nil
            }

            await MainActor.run {
                if let configState {
                    self.configuration = configState.configuration
                    self.configSource = configState.source
                    self.signatureVerified = configState.signatureVerified
                    self.lastFetchTime = configState.lastFetchTime
                    self.etag = configState.etag
                }
                if let overrides {
                    self.overridesSnapshot = overrides
                }
                if self.identity != nil {
                    self.cachedLocalID = id
                    self.transientLocalID = nil
                }
            }

            if self.identity != nil, id == nil {
                if self.configStore != nil {
                    #if DEBUG
                        assertionFailure(
                            "Bunting: Failed to read/write Local ID from Keychain. Ensure the app can access Keychain (entitlements, sandbox)."
                        )
                    #endif
                } else {
                    // Unconfigured fallback instance — already degraded, so log
                    // instead of asserting (Xcode Previews can't access Keychain).
                    BuntingLog.core.error(
                        "Bunting: Failed to read/write Local ID from Keychain. Ensure the app can access Keychain (entitlements, sandbox)."
                    )
                }
            }

            // Trigger an initial refresh (rate-limited by store)
            guard let configStore = self.configStore else { return }
            try? await configStore.refresh()
            let refreshed = await configStore.getConfigState()
            await MainActor.run {
                self.configuration = refreshed.configuration
                self.configSource = refreshed.source
                self.signatureVerified = refreshed.signatureVerified
                self.lastFetchTime = refreshed.lastFetchTime
                self.etag = refreshed.etag
            }
        }
    }

    // MARK: - Foreground Polling

    private func setupForegroundObserver() {
        #if os(iOS) || os(tvOS) || os(visionOS)
            NotificationCenter.default.addObserver(
                forName: UIApplication.willEnterForegroundNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                guard let self else { return }
                Task { @MainActor in
                    await self.refresh()
                }
            }
        #elseif os(macOS)
            NotificationCenter.default.addObserver(
                forName: NSApplication.willBecomeActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                guard let self else { return }
                Task { @MainActor in
                    await self.refresh()
                }
            }
        #endif
    }

    // MARK: - Singleton

    private static var _shared: Bunting?

    /// Accesses the shared Bunting instance
    ///
    /// If no instance has been configured yet, creates one with default settings:
    /// - Environment: `.production`
    /// - Context: Current system information
    /// - No keychain access group
    /// - No custom attributes
    ///
    /// This accessor never traps. If `BuntingConfig.plist` cannot be loaded from
    /// the main bundle (missing target membership, or a host process like Xcode
    /// Previews whose main bundle isn't your app), it logs an error and returns
    /// an unconfigured instance: every flag read returns its call-site default,
    /// overrides still work and persist, ``refresh()`` is a no-op, and status
    /// properties (``configVersion``, ``configSource``, …) stay `nil`.
    ///
    /// It's recommended to call ``configure(environment:context:keychainAccessGroup:customAttributes:)``
    /// early in your app lifecycle to use custom settings — it throws, so a
    /// misconfigured bundle fails loudly instead of silently serving defaults.
    ///
    /// - Returns: The shared `Bunting` instance
    public static var shared: Bunting {
        if let existing = _shared { return existing }
        let bunting: Bunting
        do {
            // Create with default configuration
            bunting = try Bunting(
                environment: .production,
                context: .current(),
                keychainAccessGroup: nil,
                customAttributeResolver: { _ in false }
            )
        } catch {
            BuntingLog.core.error(
                "Bunting.shared could not load BuntingConfig.plist from the main bundle (\(String(describing: error), privacy: .public)). Serving flag defaults with no fetching. Call Bunting.configure(...) at launch, or check the plist's target membership."
            )
            bunting = Bunting(
                environment: .production,
                context: .current(),
                customAttributeResolver: { _ in false },
                identity: BuntingIdentity(keychainAccessGroup: nil),
                configStore: nil,
                overridesStore: OverridesStore()
            )
        }
        _shared = bunting
        return bunting
    }

    /// Configures the shared Bunting instance with custom settings
    ///
    /// Call this once at app startup to configure flag evaluation before accessing any flags.
    /// If not called, the shared instance will be auto-created with default settings.
    ///
    /// Calling this replaces any previously auto-created shared instance (including
    /// the unconfigured fallback ``shared`` creates when `BuntingConfig.plist` is
    /// missing). Anything that captured the old instance — such as SwiftUI's
    /// `\.bunting` environment default, which latches on first read — keeps the
    /// old reference, so configure before the first ``shared`` access.
    ///
    /// - Parameters:
    ///   - environment: The active environment (development, beta, or production)
    ///   - context: Runtime context including platform, OS version, app version, etc.
    ///     If `nil`, uses ``EvaluationContext/current()``
    ///   - keychainAccessGroup: Keychain access group for multi-app scenarios.
    ///     Leave `nil` for single-app usage
    ///   - customAttributes: Closure to evaluate custom flag conditions at runtime.
    ///     Return `true` if the named attribute is active for the current user
    ///
    /// - Throws: If bootstrap configuration cannot be loaded or Keychain access fails
    ///
    /// ## Example
    /// ```swift
    /// try Bunting.configure(
    ///     environment: .production,
    ///     context: .current(),
    ///     customAttributes: { attribute in
    ///         switch attribute {
    ///         case "pro_user": return currentUser.isPro
    ///         case "beta_tester": return currentUser.isBetaTester
    ///         default: return false
    ///         }
    ///     }
    /// )
    /// ```
    public static func configure(
        environment: BuntingEnvironment,
        context: EvaluationContext? = nil,
        keychainAccessGroup: String? = nil,
        customAttributes: @escaping EvaluationContext.CustomAttributeResolver = { _ in false }
    ) throws {
        if _shared != nil {
            BuntingLog.core.notice(
                "Bunting.configure(...) is replacing an existing shared instance; anything holding the old reference will not see the new configuration."
            )
        }
        let resolvedContext = context ?? .current()
        _shared = try Bunting(
            environment: environment,
            context: resolvedContext,
            keychainAccessGroup: keychainAccessGroup,
            customAttributeResolver: customAttributes
        )
    }

    // MARK: - Previews & Testing

    /// Creates a self-contained instance for SwiftUI previews and tests
    ///
    /// The returned instance never touches the network, Keychain, UserDefaults,
    /// or disk: flags evaluate against the supplied `configuration` (test and
    /// rollout variants bucket deterministically via `localID`), overrides live
    /// in memory only, ``refresh()`` is a no-op, and ``resetIdentity()`` rotates
    /// the identity in memory without throwing.
    ///
    /// When a `configuration` is supplied, ``configSource`` reports
    /// ``ConfigSource/seed`` (the closest match for "supplied locally, not
    /// runtime-verified") and ``signatureVerified`` is `false`.
    ///
    /// ## Example
    /// ```swift
    /// #Preview {
    ///     MyFeatureView()
    ///         .environment(\.bunting, .preview(
    ///             configuration: myConfig,
    ///             overrides: ["feature/new_design": .bool(true)]
    ///         ))
    /// }
    /// ```
    ///
    /// - Parameters:
    ///   - configuration: In-memory configuration to evaluate flags against.
    ///     `nil` renders the unconfigured state (all reads return defaults).
    ///   - environment: The active environment. Defaults to `.development`.
    ///   - context: Evaluation context. Defaults to ``EvaluationContext/current()``.
    ///   - overrides: Initial in-memory overrides.
    ///   - localID: Device identity used for bucketing. Defaults to a fixed
    ///     UUID so previews are stable; pass your own to explore other buckets.
    ///   - customAttributes: Closure resolving custom flag conditions.
    /// - Returns: A `Bunting` instance detached from the shared singleton
    public static func preview(
        configuration: BuntingConfiguration? = nil,
        environment: BuntingEnvironment = .development,
        context: EvaluationContext? = nil,
        overrides: [String: OverrideValue] = [:],
        // Fixed default identity so test/rollout bucketing is deterministic
        // across preview reloads and test runs.
        localID: UUID = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1)),
        customAttributes: @escaping EvaluationContext.CustomAttributeResolver = { _ in false }
    ) -> Bunting {
        Bunting(
            environment: environment,
            context: context ?? .current(),
            customAttributeResolver: customAttributes,
            identity: nil,
            configStore: nil,
            overridesStore: nil,
            initialConfiguration: configuration,
            initialConfigSource: configuration == nil ? nil : .seed,
            initialOverrides: overrides,
            initialLocalID: localID
        )
    }

    // MARK: - Flag Access (Synchronous)

    /// Evaluates a boolean flag
    ///
    /// Returns the flag value if configured, otherwise returns the default value.
    /// Results are cached for repeated accesses with the same conditions.
    ///
    /// - Parameters:
    ///   - key: The flag key to evaluate (e.g., "feature/new_design")
    ///   - defaultValue: Value to return if flag is not configured or evaluation fails
    /// - Returns: The flag value or default
    public func bool(_ key: String, default defaultValue: Bool) -> Bool {
        evaluateFlagSync(key, default: .boolean(defaultValue))?.boolValue ?? defaultValue
    }

    /// Evaluates an integer flag
    ///
    /// Returns the flag value if configured, otherwise returns the default value.
    /// Results are cached for repeated accesses with the same conditions.
    ///
    /// - Parameters:
    ///   - key: The flag key to evaluate
    ///   - defaultValue: Value to return if flag is not configured or evaluation fails
    /// - Returns: The flag value or default
    public func int(_ key: String, default defaultValue: Int) -> Int {
        evaluateFlagSync(key, default: .integer(defaultValue))?.intValue ?? defaultValue
    }

    /// Evaluates a double (floating-point) flag
    ///
    /// Returns the flag value if configured, otherwise returns the default value.
    /// Results are cached for repeated accesses with the same conditions.
    ///
    /// - Parameters:
    ///   - key: The flag key to evaluate
    ///   - defaultValue: Value to return if flag is not configured or evaluation fails
    /// - Returns: The flag value or default
    public func double(_ key: String, default defaultValue: Double) -> Double {
        evaluateFlagSync(key, default: .double(defaultValue))?.doubleValue ?? defaultValue
    }

    /// Evaluates a string flag
    ///
    /// Returns the flag value if configured, otherwise returns the default value.
    /// Results are cached for repeated accesses with the same conditions.
    ///
    /// - Parameters:
    ///   - key: The flag key to evaluate
    ///   - defaultValue: Value to return if flag is not configured or evaluation fails
    /// - Returns: The flag value or default
    public func string(_ key: String, default defaultValue: String) -> String {
        evaluateFlagSync(key, default: .string(defaultValue))?.stringValue ?? defaultValue
    }

    /// Evaluates a date flag (ISO8601 formatted)
    ///
    /// Returns the flag value if configured, otherwise returns the default value.
    /// Results are cached for repeated accesses with the same conditions.
    ///
    /// - Parameters:
    ///   - key: The flag key to evaluate
    ///   - defaultValue: Value to return if flag is not configured or evaluation fails
    /// - Returns: The flag value or default
    public func date(_ key: String, default defaultValue: Date) -> Date {
        evaluateFlagSync(key, default: .date(defaultValue))?.dateValue ?? defaultValue
    }

    /// Evaluates a JSON flag
    ///
    /// Returns the flag's UTF-8 encoded JSON. When the flag is missing from the
    /// configuration, or no configuration has loaded, it returns the bytes of `{}`
    /// rather than `nil`. It returns `nil` when the key names a flag of another type, or
    /// when another accessor already read the same missing key (its default is cached).
    /// Results are cached for repeated accesses with the same conditions.
    ///
    /// - Parameter key: The flag key to evaluate
    /// - Returns: UTF-8 encoded JSON data; `{}` if the flag is missing, `nil` if it has another type
    ///   or another accessor already read the missing key
    ///
    /// ## Example
    /// ```swift
    /// if let jsonData = Bunting.shared.jsonData("layout/sections") {
    ///     let sections = try JSONDecoder().decode([Section].self, from: jsonData)
    /// }
    /// ```
    public func jsonData(_ key: String) -> JSONData? {
        evaluateFlagSync(key, default: .json("{}"))?.jsonData
    }

    // MARK: - Core Evaluation (Sync from snapshots with memoization)
    /// Deprecated-flag reads already reported to the delegate, and the config
    /// version they were reported for (reset when a new config loads).
    private var reportedDeprecatedReads: Set<String> = []
    private var reportedDeprecatedConfigVersion: String?

    private func evaluateFlagSync(_ key: String, default defaultValue: FlagValue) -> FlagValue? {
        // Check override snapshot first
        if let overrideValue = overridesSnapshot[key],
            let coerced = convertOverrideToFlagValue(overrideValue, type: defaultValue.type)
        {
            return coerced
        }

        guard let config = configuration, let localID = cachedLocalID else {
            return defaultValue
        }

        // Check memoization cache
        let cacheKey = MemoizationCache.CacheKey(
            flagKey: key,
            environment: environment,
            contextHash: context.computeHash(),
            overridesVersion: overridesVersion,
            configVersion: config.configVersion
        )

        // Check cache for existing value
        if let cachedValue = memoizationCache.get(cacheKey) {
            return cachedValue
        }

        // Cache miss - evaluate the flag
        let evaluator = FlagEvaluator(
            configuration: config,
            environment: environment,
            context: context,
            localID: localID,
            customAttributeResolver: customAttributeResolver
        )

        let result = evaluator.evaluate(flagKey: key) ?? defaultValue

        // Store result in cache for future lookups
        memoizationCache.set(cacheKey, value: result)

        // Surface deprecated (archived) flag reads, once per key per loaded config.
        if config.flags[key]?.deprecated == true {
            if reportedDeprecatedConfigVersion != config.configVersion {
                reportedDeprecatedConfigVersion = config.configVersion
                reportedDeprecatedReads.removeAll()
            }
            if reportedDeprecatedReads.insert(key).inserted {
                eventsDelegate?.didReadDeprecatedFlag(flagKey: key)
            }
        }

        return result
    }

    private func convertOverrideToFlagValue(_ overrideValue: OverrideValue, type: FlagType)
        -> FlagValue?
    {
        switch (overrideValue, type) {
        case (.bool(let value), .boolean):
            return .boolean(value)
        case (.int(let value), .integer):
            return .integer(value)
        case (.double(let value), .double):
            return .double(value)
        case (.string(let value), .string):
            return .string(value)
        case (.string(let value), .json):
            return .json(value)
        case (.date(let value), .date):
            return .date(value)
        default:
            return nil
        }
    }

    // MARK: - Refresh (async, updates snapshots)

    /// Refreshes the feature flag configuration from the CDN
    ///
    /// Attempts to fetch the latest configuration from the CDN (subject to rate limiting).
    /// On success, updates ``configuration`` and invalidates the evaluation cache.
    /// On failure, silently retains the last known good configuration or falls back to bundled seed.
    ///
    /// This method is called automatically when the app enters the foreground.
    /// Call explicitly to force an immediate refresh.
    ///
    /// On unconfigured or preview instances (no backing store) this is a no-op.
    ///
    /// - Note: This is an async operation that does not block the main thread
    public func refresh() async {
        guard let configStore else { return }
        try? await configStore.refresh()
        let configState = await configStore.getConfigState()
        await MainActor.run {
            self.configuration = configState.configuration
            self.configSource = configState.source
            self.signatureVerified = configState.signatureVerified
            self.lastFetchTime = configState.lastFetchTime
            self.etag = configState.etag
            // Invalidate cache when configuration changes
            self.memoizationCache.invalidateAll()
        }
    }

    // MARK: - Environment Switching

    /// Changes the active environment and invalidates cached evaluations
    ///
    /// Switching environments causes all flag evaluations to be re-computed on next access
    /// since flags may have different values per environment.
    ///
    /// - Parameter newEnvironment: The new environment to switch to
    public func setEnvironment(_ newEnvironment: BuntingEnvironment) {
        guard newEnvironment != environment else { return }
        environment = newEnvironment
        memoizationCache.invalidateAll()
    }

    // MARK: - Overrides Access

    /// Retrieves all currently active flag overrides
    ///
    /// Overrides take precedence over evaluated flag values and are useful for:
    /// - Testing different flag values in development
    /// - A/B testing specific feature variants
    /// - Debugging flag-related issues
    ///
    /// Overrides are persisted to UserDefaults and survive app restarts.
    ///
    /// - Returns: Dictionary mapping flag keys to override values
    public func getAllOverrides() -> [String: OverrideValue] {
        return overridesSnapshot
    }

    // MARK: - Overrides (sync API; persists asynchronously)

    /// Sets an override value for a specific flag
    ///
    /// Overrides take precedence over configured flag values. This is useful for:
    /// - Testing specific flag values during development
    /// - A/B testing variants without modifying configuration
    /// - Debugging configuration issues in production
    ///
    /// The override is persisted to UserDefaults immediately and survives app restarts.
    /// The evaluation cache is invalidated for this flag, causing it to be re-evaluated
    /// on next access with the new override value.
    ///
    /// - Parameters:
    ///   - key: The flag key to override (e.g., "feature/new_design")
    ///   - value: The override value. Can be any type matching your flag's expected type.
    ///     Pass `nil` to clear the override.
    ///
    /// ## Example
    /// ```swift
    /// // Override a boolean flag
    /// Bunting.shared.setOverride("feature/dark_mode", value: true)
    ///
    /// // Override a string flag
    /// Bunting.shared.setOverride("pricing/tier", value: "premium")
    ///
    /// // Clear the override
    /// Bunting.shared.setOverride("feature/dark_mode", value: nil)
    /// ```
    public func setOverride(_ key: String, value: Any?) {
        let override = value.flatMap { OverrideValue($0) }
        if let override {
            overridesSnapshot[key] = override
        } else {
            overridesSnapshot.removeValue(forKey: key)
        }
        overridesVersion += 1

        // Notify delegate
        eventsDelegate?.didChangeOverride(flagKey: key, value: value)

        // Invalidate cache for this specific flag
        memoizationCache.invalidate(flagKey: key)

        Task {
            await overridesStore?.setOverride(key, value: override)
        }
    }

    /// Clears an override for a specific flag
    ///
    /// Removes a flag override, causing the flag to return to its normal evaluated value.
    /// The evaluation cache is invalidated for this flag.
    ///
    /// - Parameter key: The flag key whose override should be cleared
    public func clearOverride(_ key: String) {
        overridesSnapshot.removeValue(forKey: key)
        overridesVersion += 1

        // Notify delegate
        eventsDelegate?.didChangeOverride(flagKey: key, value: nil)

        // Invalidate cache for this specific flag
        memoizationCache.invalidate(flagKey: key)

        Task {
            await overridesStore?.clearOverride(key)
        }
    }

    /// Clears all active flag overrides at once
    ///
    /// Removes all overrides, causing all flags to return to their normal evaluated values.
    /// The entire evaluation cache is invalidated.
    ///
    /// - Note: Useful for resetting to a clean state after testing
    public func clearAllOverrides() {
        let clearedKeys = Array(overridesSnapshot.keys)
        overridesSnapshot.removeAll()
        overridesVersion += 1

        // Notify delegate for each cleared override
        for key in clearedKeys {
            eventsDelegate?.didChangeOverride(flagKey: key, value: nil)
        }

        // Invalidate entire cache since all overrides changed
        memoizationCache.invalidateAll()

        Task {
            await overridesStore?.clearAll()
        }
    }

    // MARK: - Identity

    /// Resets the device's local identifier and invalidates cached flag evaluations
    ///
    /// Generates a new device identifier and stores it in Keychain. This affects:
    /// - User bucketing for test variants (group assignment changes)
    /// - Rollout percentage calculations (user may qualify for different rollouts)
    /// - Any other flag conditions dependent on device identity
    ///
    /// All cached flag evaluations are invalidated since the new identity will produce
    /// different bucketing results. Flags are re-evaluated on next access.
    ///
    /// - Throws: If Keychain operations fail
    ///
    /// - Note: This is useful for testing to simulate a new device or user reset scenario.
    ///   Preview instances have no Keychain-backed identity; there the identity is
    ///   rotated in memory and this never throws.
    public func resetIdentity() async throws {
        guard let identity else {
            cachedLocalID = UUID()
            transientLocalID = nil
            memoizationCache.invalidateAll()
            return
        }
        try await identity.resetIdentity()
        let id = try? await identity.getLocalID()
        await MainActor.run {
            self.cachedLocalID = id
            self.transientLocalID = nil
            // Invalidate cache since localID affects bucketing for tests and rollouts
            self.memoizationCache.invalidateAll()
        }
    }
}

// MARK: - FlagValue Helpers
extension FlagValue {
    var type: FlagType {
        switch self {
        case .boolean: return .boolean
        case .string: return .string
        case .integer: return .integer
        case .double: return .double
        case .date: return .date
        case .json: return .json
        }
    }

    var boolValue: Bool? {
        if case .boolean(let value) = self { return value }
        return nil
    }

    var intValue: Int? {
        if case .integer(let value) = self { return value }
        return nil
    }

    var doubleValue: Double? {
        // Double flags always decode as `.double` (a whole number like `2` included),
        // so an `.integer` here is an int flag read through the wrong accessor.
        if case .double(let value) = self {
            return value
        }
        return nil
    }

    var stringValue: String? {
        if case .string(let value) = self {
            return value
        }
        return nil
    }

    var dateValue: Date? {
        if case .date(let value) = self {
            return value
        }
        return nil
    }

    var jsonData: Data? {
        if case .json(let value) = self {
            return value.data(using: .utf8)
        }
        return nil
    }
}

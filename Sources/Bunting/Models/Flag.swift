import Foundation

/// A feature flag with environment-specific configurations
///
/// Flags contain everything needed to evaluate their value, including:
/// - The flag's data type (boolean, string, integer, etc.)
/// - Environment-specific variants (conditional, test, rollout)
/// - Default values for each environment
///
/// Flags are keyed by their flag key (e.g., "feature/new_design") and accessed
/// via type-safe methods on ``Bunting`` like ``Bunting/bool(_:default:)`` or
/// ``Bunting/string(_:default:)``.
///
/// Access flags using the appropriate method for their type:
/// ```swift
/// let showFeature = Bunting.shared.bool("feature/new_design", default: false)
/// let tier = Bunting.shared.string("pricing/tier", default: "free")
/// ```
public struct Flag: Sendable {
    /// The flag's value type (boolean, string, integer, double, date, or json)
    public let type: FlagType

    /// Human-readable description of what this flag controls
    public let description: String?

    /// Configuration for the development environment
    public let development: EnvironmentConfig

    /// Configuration for the beta environment
    public let beta: EnvironmentConfig

    /// Configuration for the production environment
    public let production: EnvironmentConfig

    /// Whether this flag is archived (deprecated).
    ///
    /// Archived flags remain in the config so existing clients keep resolving them,
    /// but they are on their way out: codegen marks the generated accessor
    /// `@available(*, deprecated)` and the SDK fires
    /// ``BuntingEventsDelegate/didReadDeprecatedFlag(flagKey:)`` when one is read.
    public let deprecated: Bool

    public init(
        type: FlagType,
        description: String?,
        development: EnvironmentConfig,
        beta: EnvironmentConfig,
        production: EnvironmentConfig,
        deprecated: Bool = false
    ) {
        self.type = type
        self.description = description
        self.development = development
        self.beta = beta
        self.production = production
        self.deprecated = deprecated
    }

    /// Get the configuration for a specific environment
    ///
    /// - Parameter environment: The environment to get configuration for
    /// - Returns: The variant list and default value for that environment
    public func config(for environment: BuntingEnvironment) -> EnvironmentConfig {
        switch environment {
        case .development:
            return development
        case .beta:
            return beta
        case .production:
            return production
        }
    }
}

/// Environment-specific flag configuration
///
/// Contains the variants to evaluate and the default value for a flag in a specific environment.
/// Variants are evaluated in ascending `order` (first match wins):
/// - **Conditional variants**: Match when all conditions pass
/// - **Test variants**: Match when the test's preconditions pass, the user buckets into a
///   group, and that group has a value in ``Variant/values``
/// - **Rollout variants**: Match when preconditions pass and the user's bucket is within
///   the rollout percentage
/// - **Unrecognized variants**: Never match
/// - **Fallback**: Return the `default` value if no variant matches
///
/// Values always have the flag's declared type: a `default` that doesn't match it makes
/// the decoder skip the whole flag.
///
/// The `default` value is returned when:
/// - No variants are defined
/// - No variant conditions match
/// - Configuration is not loaded yet
/// - The flag key doesn't exist
public struct EnvironmentConfig: Sendable {
    /// The default value to return if no variants match
    ///
    /// Used as a fallback when:
    /// - The flag is not configured
    /// - Configuration has not been loaded
    /// - All variant conditions fail to match
    public let `default`: FlagValue

    /// List of variants to evaluate in order
    ///
    /// Variants are evaluated in ascending order by their `order` property.
    /// The first variant whose conditions match is returned.
    /// If empty, the default value is always returned.
    public let variants: [Variant]

    public init(default: FlagValue, variants: [Variant]) {
        self.default = `default`
        self.variants = variants
    }
}

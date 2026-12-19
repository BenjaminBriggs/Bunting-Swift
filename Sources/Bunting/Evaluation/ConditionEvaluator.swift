import Foundation

/// Evaluates conditions against runtime context
struct ConditionEvaluator {
    let context: EvaluationContext
    let customAttributeResolver: EvaluationContext.CustomAttributeResolver

    /// Evaluates a single condition
    func evaluate(_ condition: Condition) -> Bool {
        // An operator this SDK can't understand fails closed for every type,
        // including custom attributes, whose resolver ignores the operator.
        guard condition.operator != .unrecognized else { return false }

        // A condition on a missing context value never matches, whatever its
        // operator, and an empty string counts as missing (see `present`).
        switch condition.type {
        case .osVersion:
            guard let osVersion = Self.present(context.osVersion) else { return false }
            return evaluateVersion(condition, contextValue: osVersion)

        case .appVersion:
            guard let appVersion = Self.present(context.appVersion) else { return false }
            return evaluateVersion(condition, contextValue: appVersion)

        case .buildNumber:
            guard let buildNumber = Self.present(context.buildNumber) else { return false }
            return evaluateNumeric(condition, contextValue: Int(buildNumber) ?? 0)

        case .platform:
            guard let platform = Self.present(context.platform) else { return false }
            return evaluateList(condition, contextValue: platform)

        case .deviceModel:
            guard let deviceModel = Self.present(context.deviceModel) else { return false }
            return evaluateList(condition, contextValue: deviceModel)

        case .deviceClass:
            guard let deviceClass = Self.present(context.deviceClass) else { return false }
            return evaluateList(condition, contextValue: deviceClass)

        case .region:
            guard let region = Self.present(context.region) else { return false }
            return evaluateList(condition, contextValue: region)

        case .language:
            guard let language = Self.present(context.language) else { return false }
            return evaluateList(condition, contextValue: language)

        case .customAttribute:
            guard let attributeName = condition.values.first else { return false }
            if EvaluationContext.reservedAttributeNames.contains(attributeName) {
                // Reserved names resolve only from the SDK-populated dictionary, never
                // the app resolver — an absent or empty reserved value is a non-match,
                // not a fallthrough (the absent-field rule).
                guard let reservedValue = Self.present(context.reservedAttributes[attributeName]) else {
                    return false
                }
                let accepted = condition.values.dropFirst()
                return accepted.contains(reservedValue)
            }
            return customAttributeResolver(attributeName)

        case .unrecognized:
            // Fail closed: whatever this condition guards never matches.
            return false
        }
    }

    /// Evaluates all conditions (AND logic)
    func evaluateAll(_ conditions: [Condition]) -> Bool {
        return conditions.allSatisfy { evaluate($0) }
    }

    /// The context value, or `nil` when it is missing or empty. An empty string is
    /// treated as missing so that `not_in` and `does_not_equals` don't match it, and
    /// an empty version doesn't compare as 0.
    private static func present(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }

    // MARK: - Version Comparison

    private func evaluateVersion(_ condition: Condition, contextValue: String) -> Bool {
        let contextVersion = parseVersion(contextValue)

        switch condition.operator {
        case .equals:
            let targetVersion = parseVersion(condition.values.first ?? "")
            return compareVersions(contextVersion, targetVersion) == 0

        case .doesNotEquals:
            let targetVersion = parseVersion(condition.values.first ?? "")
            return compareVersions(contextVersion, targetVersion) != 0

        case .greaterThan:
            let targetVersion = parseVersion(condition.values.first ?? "")
            return compareVersions(contextVersion, targetVersion) > 0

        case .greaterThanOrEqual:
            let targetVersion = parseVersion(condition.values.first ?? "")
            return compareVersions(contextVersion, targetVersion) >= 0

        case .lessThan:
            let targetVersion = parseVersion(condition.values.first ?? "")
            return compareVersions(contextVersion, targetVersion) < 0

        case .lessThanOrEqual:
            let targetVersion = parseVersion(condition.values.first ?? "")
            return compareVersions(contextVersion, targetVersion) <= 0

        case .between:
            guard condition.values.count == 2 else { return false }
            let minVersion = parseVersion(condition.values[0])
            let maxVersion = parseVersion(condition.values[1])
            return compareVersions(contextVersion, minVersion) >= 0
                && compareVersions(contextVersion, maxVersion) <= 0

        default:
            return false
        }
    }

    private func parseVersion(_ versionString: String) -> [Int] {
        // Extract version numbers from strings like "Version 15.0 (Build 19A5261w)"
        let components = versionString.components(separatedBy: CharacterSet.decimalDigits.inverted)
        return
            components
            .filter { $0.isEmpty == false }
            .compactMap { Int($0) }
    }

    private func compareVersions(_ lhs: [Int], _ rhs: [Int]) -> Int {
        let maxLength = max(lhs.count, rhs.count)

        for i in 0..<maxLength {
            let left = i < lhs.count ? lhs[i] : 0
            let right = i < rhs.count ? rhs[i] : 0

            if left < right {
                return -1
            } else if left > right {
                return 1
            }
        }

        return 0  // Equal
    }

    // MARK: - Numeric Comparison

    private func evaluateNumeric(_ condition: Condition, contextValue: Int) -> Bool {
        switch condition.operator {
        case .equals:
            guard let target = Int(condition.values.first ?? "") else { return false }
            return contextValue == target

        case .doesNotEquals:
            guard let target = Int(condition.values.first ?? "") else { return false }
            return contextValue != target

        case .greaterThan:
            guard let target = Int(condition.values.first ?? "") else { return false }
            return contextValue > target

        case .greaterThanOrEqual:
            guard let target = Int(condition.values.first ?? "") else { return false }
            return contextValue >= target

        case .lessThan:
            guard let target = Int(condition.values.first ?? "") else { return false }
            return contextValue < target

        case .lessThanOrEqual:
            guard let target = Int(condition.values.first ?? "") else { return false }
            return contextValue <= target

        case .between:
            guard condition.values.count == 2,
                let min = Int(condition.values[0]),
                let max = Int(condition.values[1])
            else { return false }
            return contextValue >= min && contextValue <= max

        default:
            return false
        }
    }

    // MARK: - List Comparison

    private func evaluateList(_ condition: Condition, contextValue: String) -> Bool {
        switch condition.operator {
        case .in:
            return condition.values.contains(contextValue)

        case .notIn:
            return condition.values.contains(contextValue) == false

        default:
            return false
        }
    }
}

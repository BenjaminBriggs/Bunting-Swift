import Foundation

/// Evaluates flags according to variant ordering and precedence rules
struct FlagEvaluator {
    let configuration: BuntingConfiguration
    let environment: BuntingEnvironment
    let context: EvaluationContext
    let localID: UUID
    let customAttributeResolver: EvaluationContext.CustomAttributeResolver

    /// Evaluates a flag and returns its effective value
    /// Algorithm:
    /// 1. Load environment config for the flag
    /// 2. Iterate variants in ascending order
    /// 3. For each variant:
    ///    - conditional: evaluate conditions → if all pass, return value
    ///    - test: check preconditions → bucket → return the group's value, if the
    ///      user lands in a group that has one; otherwise skip the variant
    ///    - rollout: check preconditions → bucket → if ≤ percentage, return value
    ///    - unrecognized: never matches
    /// 4. If no variant matches, return default
    func evaluate(flagKey: String) -> FlagValue? {
        guard let flag = configuration.flags[flagKey] else {
            return nil
        }

        let envConfig = flag.config(for: environment)
        let conditionEvaluator = ConditionEvaluator(
            context: context,
            customAttributeResolver: customAttributeResolver
        )

        // Sort variants by order (ascending)
        let sortedVariants = envConfig.variants.sorted { $0.order < $1.order }

        // Evaluate each variant in order
        for variant in sortedVariants {
            switch variant.type {
            case .unrecognized:
                // A placeholder for a variant the decoder could not understand.
                continue

            case .conditional:
                // Nil conditions are treated as empty (vacuous match), per
                // `Variant.conditions`'s doc comment: "If empty or nil, variant
                // always matches."
                if conditionEvaluator.evaluateAll(variant.conditions ?? []) {
                    // Conditional variants use the single 'value' property
                    if let value = variant.value {
                        return value
                    }
                }

            case .test:
                if let testName = variant.test,
                    let test = configuration.tests[testName],
                    let testValue = evaluateTest(
                        test, variant: variant, conditionEvaluator: conditionEvaluator)
                {
                    return testValue
                }

            case .rollout:
                if let rolloutName = variant.rollout,
                    let rollout = configuration.rollouts[rolloutName],
                    evaluateRollout(rollout, conditionEvaluator: conditionEvaluator)
                {
                    // Rollout variants use the single 'value' property
                    if let value = variant.value {
                        return value
                    }
                }
            }
        }

        // No variant matched, return default
        return envConfig.default
    }

    // MARK: - Test Evaluation

    /// The variant's value for the group this client buckets into, or `nil` when the
    /// variant does not match: preconditions fail, the bucket lands past the groups'
    /// total, the assigned group has no value in `variant.values`, or the test has no
    /// groups. A `nil` result makes evaluation continue with the next variant.
    private func evaluateTest(
        _ test: Test,
        variant: Variant,
        conditionEvaluator: ConditionEvaluator
    ) -> FlagValue? {
        guard let groupIndex = matchedTestGroupIndex(test, conditionEvaluator: conditionEvaluator),
            let groups = test.groups
        else {
            return nil
        }
        return variant.values?[groups[groupIndex].name]
    }

    // MARK: - Rollout Evaluation

    private func evaluateRollout(
        _ rollout: Rollout,
        conditionEvaluator: ConditionEvaluator
    ) -> Bool {
        // Check rollout preconditions
        if rollout.conditions.isEmpty == false
            && conditionEvaluator.evaluateAll(rollout.conditions) == false
        {
            return false
        }

        // Compute bucket
        let bucket = Bucketing.bucket(salt: rollout.salt, localID: localID)

        // Check if bucket qualifies for rollout
        return bucket <= rollout.percentage
    }

    // MARK: - Fingerprint Path Resolution

    /// The number of terminal resolution paths a flag has in the active environment.
    ///
    /// Matches the admin fingerprint enumeration length: `1` (environment default)
    /// plus, per variant, `1` for conditional/rollout/unrecognized and one per group
    /// of the referenced test (none when the test is missing or groupless).
    func pathCount(flagKey: String) -> Int {
        guard let flag = configuration.flags[flagKey] else { return 1 }
        var count = 1  // environment default
        for variant in flag.config(for: environment).variants {
            count += variantPathCount(variant)
        }
        return count
    }

    private func variantPathCount(_ variant: Variant) -> Int {
        switch variant.type {
        case .conditional, .rollout, .unrecognized:
            return 1
        case .test:
            return variant.test.flatMap { configuration.tests[$0]?.groups?.count } ?? 0
        }
    }

    /// The index of the winning terminal path for a flag (0 == environment default).
    ///
    /// Mirrors ``evaluate(flagKey:)`` but records *which* enumerated path won rather
    /// than its value, so the result can be encoded into a config fingerprint the
    /// admin can decode. Local overrides are not considered here. An unrecognized
    /// placeholder occupies one path that is never selected, and a test group's path
    /// is selected only when that group has a value (otherwise evaluation falls through).
    func resolvePathIndex(flagKey: String) -> Int {
        guard let flag = configuration.flags[flagKey] else { return 0 }
        let envConfig = flag.config(for: environment)
        let conditionEvaluator = ConditionEvaluator(
            context: context,
            customAttributeResolver: customAttributeResolver
        )
        let sortedVariants = envConfig.variants.sorted { $0.order < $1.order }

        var base = 1  // paths[0] is the default; variants start at index 1
        for variant in sortedVariants {
            switch variant.type {
            case .unrecognized:
                base += 1

            case .conditional:
                // Mirrors the vacuous-match treatment of nil conditions in `evaluate(flagKey:)`.
                if conditionEvaluator.evaluateAll(variant.conditions ?? []),
                    variant.value != nil
                {
                    return base
                }
                base += 1

            case .rollout:
                if let rolloutName = variant.rollout,
                    let rollout = configuration.rollouts[rolloutName],
                    evaluateRollout(rollout, conditionEvaluator: conditionEvaluator),
                    variant.value != nil
                {
                    return base
                }
                base += 1

            case .test:
                let groupCount =
                    variant.test.flatMap { configuration.tests[$0]?.groups?.count } ?? 0
                if let testName = variant.test,
                    let test = configuration.tests[testName],
                    let groupIndex = matchedTestGroupIndex(
                        test, conditionEvaluator: conditionEvaluator),
                    let groups = test.groups,
                    variant.values?[groups[groupIndex].name] != nil
                {
                    return base + groupIndex
                }
                base += groupCount
            }
        }

        return 0  // no variant matched → environment default
    }

    /// The index within `test.groups` of the group this client buckets into, or `nil`
    /// if the test's preconditions fail or the bucket falls outside all groups.
    private func matchedTestGroupIndex(
        _ test: Test,
        conditionEvaluator: ConditionEvaluator
    ) -> Int? {
        if test.conditions.isEmpty == false
            && conditionEvaluator.evaluateAll(test.conditions) == false
        {
            return nil
        }
        guard let groups = test.groups, groups.isEmpty == false else { return nil }
        let bucket = Bucketing.bucket(salt: test.salt, localID: localID)
        return test.assignGroupIndex(bucket: bucket)
    }
}

//
//  PreviewFixtures.swift
//  Bunting
//
//  Sample configuration backing the SDK's own #Preview blocks.
//

import Foundation

extension BuntingConfiguration {
    /// An in-memory configuration covering every flag type plus a test and a
    /// rollout variant, used by ``BuntingDebugView``/``BuntingInfoView`` previews.
    static var previewSample: BuntingConfiguration {
        func allEnvironments(_ config: EnvironmentConfig) -> (
            development: EnvironmentConfig, beta: EnvironmentConfig, production: EnvironmentConfig
        ) {
            (config, config, config)
        }

        func flag(_ type: FlagType, _ description: String, _ config: EnvironmentConfig) -> Flag {
            let envs = allEnvironments(config)
            return Flag(
                type: type,
                description: description,
                development: envs.development,
                beta: envs.beta,
                production: envs.production
            )
        }

        let rolloutVariant = Variant(
            type: .rollout,
            order: 0,
            value: .boolean(true),
            values: nil,
            conditions: nil,
            test: nil,
            rollout: "new_design_rollout"
        )

        let testVariant = Variant(
            type: .test,
            order: 0,
            value: nil,
            values: [
                "control": .string("Buy now"),
                "treatment": .string("Start free trial"),
            ],
            conditions: nil,
            test: "checkout_cta_test",
            rollout: nil
        )

        return BuntingConfiguration(
            configVersion: "2026-07-02.1",
            flags: [
                "feature/new_design": flag(
                    .boolean, "Gradual rollout of the redesigned home screen",
                    EnvironmentConfig(default: .boolean(false), variants: [rolloutVariant])),
                "store/checkout_cta": flag(
                    .string, "A/B test of the checkout call-to-action label",
                    EnvironmentConfig(default: .string("Buy now"), variants: [testVariant])),
                "store/max_cart_items": flag(
                    .integer, "Maximum items allowed in the cart",
                    EnvironmentConfig(default: .integer(20), variants: [])),
                "pricing/intro_discount": flag(
                    .double, "Introductory discount rate",
                    EnvironmentConfig(default: .double(0.15), variants: [])),
                "promo/summer_sale_start": flag(
                    .date, "When the summer sale banner goes live",
                    EnvironmentConfig(
                        default: .date(Date(timeIntervalSince1970: 1_782_000_000)), variants: [])),
                "layout/home_sections": flag(
                    .json, "Ordered sections of the home screen",
                    EnvironmentConfig(
                        default: .json(#"{"sections":["hero","featured","recents"]}"#),
                        variants: [])),
            ],
            tests: [
                "checkout_cta_test": Test(
                    name: "checkout_cta_test",
                    description: "Checkout CTA copy test",
                    type: "test",
                    salt: "preview-salt-cta",
                    conditions: [],
                    groups: [
                        TestGroup(name: "control", percentage: 50),
                        TestGroup(name: "treatment", percentage: 50),
                    ])
            ],
            rollouts: [
                "new_design_rollout": Rollout(
                    name: "new_design_rollout",
                    description: "Redesigned home screen rollout",
                    type: "rollout",
                    salt: "preview-salt-design",
                    conditions: [],
                    percentage: 50)
            ]
        )
    }
}

import Foundation
import Testing

#if os(macOS)

    /// Compiles `bunting-codegen` output, plus code that uses it the way an app
    /// does, against the `Bunting` module built for this test run. App targets
    /// differ in default actor isolation (Xcode's app templates default to
    /// MainActor, SwiftPM targets to nonisolated), so every case runs in Swift 6
    /// language mode under both.
    ///
    /// This compiles to an object file rather than just type-checking: some
    /// Swift 6 concurrency diagnostics are only emitted after SIL generation.
    /// Each case is one `swiftc` invocation against the existing build products,
    /// so it needs no package resolution or network access.
    struct CodegenCompileTests {

        enum DefaultIsolation: String, CustomTestStringConvertible {
            case nonisolated
            case mainActor

            var testDescription: String { rawValue }

            var compilerArguments: [String] {
                switch self {
                case .nonisolated: return []
                case .mainActor: return ["-default-isolation", "MainActor"]
                }
            }

            /// `-default-isolation` arrived in Swift 6.2; older toolchains can only
            /// check the nonisolated default.
            static var supported: [DefaultIsolation] {
                #if compiler(>=6.2)
                    return [.nonisolated, .mainActor]
                #else
                    return [.nonisolated]
                #endif
            }
        }

        // MARK: - Tests

        @Test(arguments: DefaultIsolation.supported)
        func generatedCodeCompiles(isolation: DefaultIsolation) throws {
            let output = try CodegenTests.generate(seedJSON: Self.seed)
            #expect(output.result.exitCode == 0, "codegen failed: \(output.diagnostics)")
            // The seed's deliberately invalid flags are skipped, not fatal.
            #expect(output.result.stderr.contains("skipped flag \"skipped/unknown_type\""))

            try expectCompiles(
                generated: output.swiftSource,
                consumer: Self.consumer(for: isolation),
                isolation: isolation)
        }

        @Test(arguments: DefaultIsolation.supported)
        func fallbackCodeCompiles(isolation: DefaultIsolation) throws {
            try SubprocessTestSupport.withTemporaryDirectory { directory in
                let output = try CodegenTests.generate(configPath: "", in: directory)
                #expect(output.result.exitCode == 0)
                try expectCompiles(
                    generated: output.swiftSource,
                    consumer: Self.fallbackConsumer,
                    isolation: isolation)
            }
        }

        // MARK: - Compiler

        private func expectCompiles(
            generated: String, consumer: String, isolation: DefaultIsolation
        ) throws {
            let products = try SubprocessTestSupport.productsDirectory()
            // SwiftPM's native build system puts modules in Modules/; the
            // swift-build backend puts them next to the products.
            let moduleDirectories = [products, products.appendingPathComponent("Modules")]
                .filter {
                    FileManager.default.fileExists(
                        atPath: $0.appendingPathComponent("Bunting.swiftmodule").path)
                }
            try #require(
                moduleDirectories.isEmpty == false,
                "Bunting.swiftmodule not found under \(products.path)")

            try SubprocessTestSupport.withTemporaryDirectory { directory in
                let generatedURL = directory.appendingPathComponent("BuntingGenerated.swift")
                let consumerURL = directory.appendingPathComponent("Consumer.swift")
                try generated.write(to: generatedURL, atomically: true, encoding: .utf8)
                try consumer.write(to: consumerURL, atomically: true, encoding: .utf8)

                var arguments = [
                    "swiftc", "-swift-version", "6", "-parse-as-library", "-wmo", "-c",
                    "-module-name", "CodegenCompileCheck",
                    "-o", directory.appendingPathComponent("check.o").path,
                ]
                arguments += moduleDirectories.flatMap { ["-I", $0.path] }
                arguments += isolation.compilerArguments
                arguments += [generatedURL.path, consumerURL.path]

                let result = try SubprocessTestSupport.run(
                    URL(fileURLWithPath: "/usr/bin/xcrun"), arguments: arguments)
                #expect(
                    result.exitCode == 0,
                    "generated code failed to compile (\(isolation.rawValue) default isolation):\n\(result.stderr)\n--- BuntingGenerated.swift ---\n\(generated)"
                )
            }
        }

        // MARK: - Fixtures

        /// Every type at root and namespace level, plus the identifier and
        /// escaping edge cases, and flags that must be skipped.
        static let seed = #"""
            {
              "flags": {
                "is_enabled": {"type": "bool", "development": {"default": true}, "beta": {"default": true}, "production": {"default": false}},
                "welcome_message": {"type": "string", "description": "Shown on launch.\nSecond line */ \"\"\"", "development": {"default": "He said \"hi\" \\ \\(name)\n\t\u202E"}, "beta": {"default": ""}, "production": {"default": ""}},
                "default": {"type": "bool", "development": {"default": false}, "beta": {"default": false}, "production": {"default": false}},
                "init": {"type": "bool", "development": {"default": false}, "beta": {"default": false}, "production": {"default": false}},
                "2fa_enabled": {"type": "bool", "development": {"default": false}, "beta": {"default": false}, "production": {"default": false}},
                "archived_flag": {"type": "bool", "deprecated": true, "development": {"default": false}, "beta": {"default": false}, "production": {"default": false}},
                "store/use_new_paywall_design": {"type": "bool", "development": {"default": false}, "beta": {"default": true}, "production": {"default": false}},
                "store/subscription_discount": {"type": "int", "development": {"default": 20}, "beta": {"default": 15}, "production": {"default": 10}},
                "store/price_multiplier": {"type": "double", "development": {"default": 2}, "beta": {"default": 1.5}, "production": {"default": 1}},
                "store/promo_banner_text": {"type": "string", "development": {"default": "50% Off"}, "beta": {"default": ""}, "production": {"default": ""}},
                "store/promo_end_date": {"type": "date", "development": {"default": "2026-12-31T23:59:59.500Z"}, "beta": {"default": "2026-12-31T23:59:59Z"}, "production": {"default": "2026-12-31T23:59:59Z"}},
                "store/quote\"key": {"type": "bool", "development": {"default": true}, "beta": {"default": true}, "production": {"default": true}},
                "layout/home_sections": {"type": "json", "development": {"default": "{\"sections\":[\"featured\"]}"}, "beta": {"default": "{}"}, "production": {"default": "{}"}},
                "class/default": {"type": "bool", "development": {"default": true}, "beta": {"default": true}, "production": {"default": true}},
                "class/init": {"type": "int", "development": {"default": 1}, "beta": {"default": 1}, "production": {"default": 1}},
                "class/self": {"type": "string", "development": {"default": "self"}, "beta": {"default": "self"}, "production": {"default": "self"}},
                "class/bunting": {"type": "bool", "development": {"default": true}, "beta": {"default": true}, "production": {"default": true}},
                "3d/touch_enabled": {"type": "bool", "development": {"default": true}, "beta": {"default": true}, "production": {"default": true}},
                "deep/nested/key": {"type": "double", "development": {"default": 0.25}, "beta": {"default": 0.25}, "production": {"default": 0.25}},
                "skipped/unknown_type": {"type": "boolean", "development": {"default": true}, "beta": {"default": true}, "production": {"default": true}},
                "skipped/mismatch": {"type": "int", "development": {"default": "3"}, "beta": {"default": 3}, "production": {"default": 3}}
              }
            }
            """#

        /// App-side code touching every generated surface: accessors at both
        /// levels, keyword and digit-prefixed names, descriptors via
        /// `@BuntingFlag`, `allFlags`, and Sendable descriptors.
        static func consumer(for isolation: DefaultIsolation) -> String {
            var source = #"""
                import Bunting
                import Foundation
                import SwiftUI

                @MainActor
                func readGeneratedAccessors(_ bunting: Bunting) -> [String] {
                    let paths = BuntingPaths(bunting: bunting)
                    var values: [String] = [
                        String(bunting.isEnabled),
                        bunting.welcomeMessage,
                        String(bunting.default),
                        String(bunting.`init`),
                        String(bunting._2faEnabled),
                        String(bunting.store.useNewPaywallDesign),
                        String(bunting.store.subscriptionDiscount),
                        String(bunting.store.priceMultiplier),
                        bunting.store.promoBannerText,
                        bunting.store.promoEndDate.description,
                        String(bunting.store.quoteKey),
                        String(describing: bunting.layout.homeSections),
                        String(bunting.class.default),
                        String(bunting.class.`init`),
                        bunting.class.`self`,
                        String(bunting.class.bunting),
                        String(bunting._3d.touchEnabled),
                        String(bunting.deep.nestedKey),
                        String(paths.store.useNewPaywallDesign.resolve(bunting)),
                        String(paths.isEnabled.defaultValue),
                        paths.store.promoEndDate.key,
                        String(describing: paths.layout.homeSections.resolve(bunting)),
                    ]
                    values += paths.allFlags.map { "\($0.key)=\($0.makeString(bunting))" }
                    // Bunting's own API still resolves next to the generated members.
                    values.append(Bunting.shared.configVersion ?? "")
                    return values
                }

                struct GeneratedFlagsView: View {
                    @BuntingFlag(\.store.useNewPaywallDesign) private var useNewDesign: Bool
                    @BuntingFlag(\.isEnabled) private var isEnabled: Bool
                    @BuntingFlag(\.class.default) private var classDefault: Bool
                    @BuntingFlag(\.layout.homeSections) private var homeSections: JSONData?

                    var body: some View {
                        Text(useNewDesign && isEnabled && classDefault ? "on" : "off")
                    }
                }

                func requireSendable<T: Sendable>(_ value: T) {}

                @MainActor
                func descriptorsCrossIsolation(_ bunting: Bunting) async -> String {
                    let paths = BuntingPaths(bunting: bunting)
                    let descriptor = paths.store.useNewPaywallDesign
                    requireSendable(paths)
                    requireSendable(descriptor)
                    requireSendable(paths.allFlags)
                    return await Task.detached { descriptor.key }.value
                }

                """#
            if isolation == .nonisolated {
                // Without MainActor default isolation, descriptors can be looked
                // up off the main actor; only resolving them needs it.
                source += #"""

                    func descriptorKeyOffMainActor(_ paths: BuntingPaths) -> String {
                        paths.store.useNewPaywallDesign.key + paths.isEnabled.key
                    }

                    func flagListOffMainActor(_ paths: BuntingPaths) -> [String] {
                        paths.allFlags.map(\.key)
                    }

                    """#
            }
            return source
        }

        /// Code that must keep compiling when there is no seed at all.
        static let fallbackConsumer = #"""
            import Bunting
            import Foundation

            @MainActor
            func readWithoutGeneratedAccessors(_ bunting: Bunting) -> [String] {
                let paths = BuntingPaths(bunting: bunting)
                let descriptor = FlagDescriptor(key: "my/flag", defaultValue: false) { bunting in
                    bunting.bool("my/flag", default: false)
                }
                return [String(bunting.bool("my/flag", default: false)), String(descriptor.resolve(bunting))]
                    + paths.allFlags.map { $0.makeString(bunting) }
            }

            """#
    }

#endif

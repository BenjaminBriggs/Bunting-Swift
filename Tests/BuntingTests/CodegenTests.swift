import Foundation
import Testing

/// Runs the built `bunting-codegen` executable as a subprocess against fixture
/// seed JSONs and asserts on the generated Swift source. Golden assertions are
/// targeted `#expect(...contains...)` checks on meaningful generated lines
/// rather than byte-exact output, so cosmetic formatting changes don't break
/// these tests. `CodegenCompileTests` checks that the output actually compiles.
struct CodegenTests {

    struct GeneratedOutput {
        let result: SubprocessTestSupport.ProcessResult
        let swiftSource: String

        /// Everything the tool printed. Warnings and errors go to stderr.
        var diagnostics: String { result.stdout + result.stderr }

        /// The `extension Bunting` half of the output (accessors, no descriptors).
        var accessorSection: String {
            swiftSource.components(separatedBy: "// MARK: - Generated Flag Descriptors").first ?? ""
        }

        /// The `extension BuntingPaths` half of the output.
        var descriptorSection: String {
            swiftSource.components(separatedBy: "// MARK: - Generated Flag Descriptors").last ?? ""
        }
    }

    /// Writes `seedJSON` to a temp file, runs `bunting-codegen <seed> <output>`,
    /// and returns the process result plus the generated Swift source (empty
    /// string if the output file wasn't produced).
    static func generate(seedJSON: String) throws -> GeneratedOutput {
        try SubprocessTestSupport.withTemporaryDirectory { directory in
            let configURL = directory.appendingPathComponent("BuntingConfig.json")
            try seedJSON.write(to: configURL, atomically: true, encoding: .utf8)
            return try generate(configPath: configURL.path, in: directory)
        }
    }

    /// Runs `bunting-codegen` with `configPath` verbatim (empty means "no seed",
    /// the plugin's signal) and an output file inside `directory`.
    static func generate(configPath: String, in directory: URL) throws -> GeneratedOutput {
        let outputURL = directory.appendingPathComponent("BuntingGenerated.swift")
        let executable = try SubprocessTestSupport.executableURL(named: "bunting-codegen")
        let result = try SubprocessTestSupport.run(
            executable, arguments: [configPath, outputURL.path])
        let swiftSource = (try? String(contentsOf: outputURL, encoding: .utf8)) ?? ""
        return GeneratedOutput(result: result, swiftSource: swiftSource)
    }

    private func generate(seedJSON: String) throws -> GeneratedOutput {
        try Self.generate(seedJSON: seedJSON)
    }

    /// Builds a seed with one flag per entry. Each value is the flag's JSON
    /// object body; the same `default` is used for all three environments.
    static func seed(_ flags: KeyValuePairs<String, String>) -> String {
        seed(flags.map { ($0.key, $0.value) })
    }

    static func seed(_ flags: [(key: String, body: String)]) -> String {
        let entries = flags.map { "    \(jsonString($0.key)): \($0.body)" }
        return "{\n  \"flags\": {\n\(entries.joined(separator: ",\n"))\n  }\n}\n"
    }

    /// A flag body whose three environments all default to `defaultJSON`.
    static func flag(_ type: String, _ defaultJSON: String, extra: String = "") -> String {
        let environment = "{\"default\": \(defaultJSON), \"variants\": []}"
        return
            "{\"type\": \(jsonString(type)),\(extra) \"development\": \(environment), \"beta\": \(environment), \"production\": \(environment)}"
    }

    static func jsonString(_ value: String) -> String {
        let data = (try? JSONEncoder().encode(value)) ?? Data()
        return String(data: data, encoding: .utf8) ?? "\"\""
    }

    // MARK: - Whole-number double default (bug fix)

    /// A `double` flag whose seed default is a JSON integer (`2`, not `2.0`)
    /// must still generate a `Double` accessor with a Double-literal default.
    /// Before the fix, the int-before-double decode ordering in `FlagValue`
    /// caused codegen's `case .double` pattern match to miss entirely, so the
    /// emitted default silently fell back to the hardcoded `0.0` — losing the
    /// seed's actual default value, not just its formatting.
    @Test
    func doubleFlagWithWholeNumberSeedGetsDoubleLiteralDefault() throws {
        // The seed value must be nonzero: a seed of `0` can't distinguish the
        // fixed behavior (`0.0`, the correct coercion of the seed) from the
        // pre-fix bug (`0.0`, the hardcoded fallback masking a lost default) —
        // both would print identically. `2` makes the two cases observably
        // different (`2.0` vs. the buggy `0.0`).
        let seed = """
            {
              "flags": {
                "price_multiplier": {
                  "type": "double",
                  "development": {"default": 2},
                  "beta": {"default": 2},
                  "production": {"default": 2}
                }
              }
            }
            """
        let output = try generate(seedJSON: seed)
        #expect(output.result.exitCode == 0)
        #expect(output.swiftSource.contains("var priceMultiplier: Double {"))
        #expect(
            output.swiftSource.contains(
                "self.double(\"price_multiplier\", default: 2.0)"))
        #expect(
            output.swiftSource.contains(
                "bunting.double(\"price_multiplier\", default: 2.0)"))
        // Must not regress to the pre-fix fallback of silently zeroing the default.
        #expect(output.swiftSource.contains("default: 0.0") == false)
    }

    // MARK: - One flag of every type

    /// A seed with one root-level flag per supported type asserts each generates
    /// the right Swift type and default-value call.
    private static let allTypesSeed = """
        {
          "flags": {
            "is_enabled": {
              "type": "bool",
              "development": {"default": true},
              "beta": {"default": true},
              "production": {"default": false}
            },
            "welcome_message": {
              "type": "string",
              "development": {"default": "hello"},
              "beta": {"default": "hello"},
              "production": {"default": "hello"}
            },
            "max_retries": {
              "type": "int",
              "development": {"default": 3},
              "beta": {"default": 3},
              "production": {"default": 3}
            },
            "price_multiplier": {
              "type": "double",
              "development": {"default": 1.5},
              "beta": {"default": 1.5},
              "production": {"default": 1.5}
            },
            "release_date": {
              "type": "date",
              "development": {"default": "2026-01-01T00:00:00Z"},
              "beta": {"default": "2026-01-01T00:00:00Z"},
              "production": {"default": "2026-01-01T00:00:00Z"}
            },
            "layout_config": {
              "type": "json",
              "development": {"default": "{}"},
              "beta": {"default": "{}"},
              "production": {"default": "{}"}
            }
          }
        }
        """

    @Test
    func generatesEveryFlagType() throws {
        let output = try generate(seedJSON: Self.allTypesSeed)
        #expect(output.result.exitCode == 0)

        #expect(output.swiftSource.contains("var isEnabled: Bool {"))
        #expect(output.swiftSource.contains("bunting.bool(\"is_enabled\", default: true)"))

        #expect(output.swiftSource.contains("var welcomeMessage: String {"))
        #expect(
            output.swiftSource.contains(
                "bunting.string(\"welcome_message\", default: \"hello\")"))

        #expect(output.swiftSource.contains("var maxRetries: Int {"))
        #expect(output.swiftSource.contains("bunting.int(\"max_retries\", default: 3)"))

        #expect(output.swiftSource.contains("var priceMultiplier: Double {"))
        #expect(
            output.swiftSource.contains(
                "bunting.double(\"price_multiplier\", default: 1.5)"))

        // 2026-01-01T00:00:00Z, baked as a literal instead of `Date()`.
        #expect(output.swiftSource.contains("var releaseDate: Date {"))
        #expect(
            output.swiftSource.contains(
                "bunting.date(\"release_date\", default: Date(timeIntervalSince1970: 1767225600.0))"))
        #expect(output.swiftSource.contains("Date()") == false)

        #expect(output.swiftSource.contains("var layoutConfig: JSONData? {"))
        #expect(output.swiftSource.contains("bunting.jsonData(\"layout_config\")"))

        #expect(
            output.swiftSource.contains(
                "FlagListItem(key: \"release_date\", type: \"date\") { bunting in"))
    }

    // MARK: - Root-level keys

    /// Keys without a `/` are emitted directly on `Bunting` and must read through
    /// `self`; `Bunting` has no `bunting` member. They also get a descriptor on
    /// `BuntingPaths` so `@BuntingFlag(\.isEnabled)` works.
    @Test
    func rootLevelFlagReadsThroughSelfAndGetsDescriptor() throws {
        let output = try generate(seedJSON: Self.seed(["is_enabled": Self.flag("bool", "true")]))
        #expect(output.result.exitCode == 0)

        #expect(output.accessorSection.contains("    var isEnabled: Bool {"))
        #expect(output.accessorSection.contains("self.bool(\"is_enabled\", default: true)"))
        #expect(output.accessorSection.contains("bunting.bool(") == false)

        #expect(output.descriptorSection.contains("    var isEnabled: FlagDescriptor<Bool> {"))
        #expect(
            output.descriptorSection.contains(
                "FlagDescriptor(key: \"is_enabled\", defaultValue: true) { bunting in"))
        #expect(output.descriptorSection.contains("bunting.bool(\"is_enabled\", default: true)"))
    }

    // MARK: - Namespacing + snake_case -> camelCase

    /// `store/use_new_paywall_design` must generate a nested `store` namespace
    /// with a camelCased `useNewPaywallDesign` accessor (the exact example used
    /// in the project's own docs).
    @Test
    func namespacedKeyGeneratesNestedCamelCaseAccessor() throws {
        let seed = """
            {
              "flags": {
                "store/use_new_paywall_design": {
                  "type": "bool",
                  "development": {"default": false},
                  "beta": {"default": false},
                  "production": {"default": false}
                }
              }
            }
            """
        let output = try generate(seedJSON: seed)
        #expect(output.result.exitCode == 0)

        #expect(output.accessorSection.contains("var store: StoreNamespace {"))
        // Nested types don't inherit Bunting's main-actor isolation; without the
        // explicit attribute the getters below don't compile in Swift 6.
        #expect(output.accessorSection.contains("    @MainActor\n    struct StoreNamespace {"))
        #expect(output.accessorSection.contains("var useNewPaywallDesign: Bool {"))
        #expect(
            output.accessorSection.contains(
                "_bunting.bool(\"store/use_new_paywall_design\", default: false)"))

        #expect(output.descriptorSection.contains("var store: StoreNamespace {"))
        #expect(output.descriptorSection.contains("struct StoreNamespace {"))
        #expect(
            output.descriptorSection.contains(
                "var useNewPaywallDesign: FlagDescriptor<Bool> {"))
    }

    // MARK: - deprecated flag handling

    /// `deprecated: true` flags currently generate an `@available(*, deprecated, ...)`
    /// annotation directly above the accessor, pinning today's behavior.
    @Test
    func deprecatedFlagGetsAvailabilityAnnotation() throws {
        let seed = """
            {
              "flags": {
                "archived_flag": {
                  "type": "bool",
                  "deprecated": true,
                  "development": {"default": false},
                  "beta": {"default": false},
                  "production": {"default": false}
                }
              }
            }
            """
        let output = try generate(seedJSON: seed)
        #expect(output.result.exitCode == 0)
        #expect(
            output.swiftSource.contains(
                "@available(*, deprecated, message: \"Flag archived\")\n    var archivedFlag: Bool {"
            ))
    }

    /// A flag without `deprecated` (or with it explicitly `false`) must not get
    /// the availability annotation.
    @Test
    func nonDeprecatedFlagHasNoAvailabilityAnnotation() throws {
        let seed = """
            {
              "flags": {
                "active_flag": {
                  "type": "bool",
                  "development": {"default": false},
                  "beta": {"default": false},
                  "production": {"default": false}
                }
              }
            }
            """
        let output = try generate(seedJSON: seed)
        #expect(output.result.exitCode == 0)
        #expect(output.swiftSource.contains("@available") == false)
    }

    // MARK: - Escaping

    /// String defaults and keys are emitted as Swift string literals whose value
    /// is exactly the seed's: quotes, backslashes, control characters and `\(`
    /// interpolation are escaped, and bidi controls can't hide in the source.
    @Test
    func stringLiteralsAreEscaped() throws {
        let seed = #"""
            {
              "flags": {
                "copy/tricky": {
                  "type": "string",
                  "development": {"default": "He said \"hi\" \\ \\(name)\n\t\u202Eend"},
                  "beta": {"default": ""},
                  "production": {"default": ""}
                },
                "copy/quote\"key": {
                  "type": "bool",
                  "development": {"default": true},
                  "beta": {"default": true},
                  "production": {"default": true}
                }
              }
            }
            """#
        let output = try generate(seedJSON: seed)
        #expect(output.result.exitCode == 0)
        #expect(
            output.swiftSource.contains(
                #"_bunting.string("copy/tricky", default: "He said \"hi\" \\ \\(name)\n\t\u{202E}end")"#
            ))
        #expect(output.swiftSource.contains("\u{202E}") == false)

        #expect(output.swiftSource.contains("var quoteKey: Bool {"))
        #expect(output.swiftSource.contains(#"_bunting.bool("copy/quote\"key", default: true)"#))
        #expect(output.swiftSource.contains(#"FlagListItem(key: "copy/quote\"key", type: "bool")"#))
    }

    /// Descriptions become doc comments: every line break starts a new `///`
    /// line, so text can't escape the comment, and control characters are blanked.
    @Test
    func descriptionsStayInsideDocComments() throws {
        let seed = #"""
            {
              "flags": {
                "documented": {
                  "type": "bool",
                  "description": "First line\nsecond line */ \"\"\" let x = 1\r\nthird\u2028fourth\u202E",
                  "development": {"default": true},
                  "beta": {"default": true},
                  "production": {"default": true}
                }
              }
            }
            """#
        let output = try generate(seedJSON: seed)
        #expect(output.result.exitCode == 0)
        #expect(
            output.accessorSection.contains(
                """
                    /// First line
                    /// second line */ \"\"\" let x = 1
                    /// third
                    /// fourth
                    /// Flag key: `documented`
                """))
        #expect(output.swiftSource.contains("\u{2028}") == false)
        #expect(output.swiftSource.contains("\u{202E}") == false)
    }

    // MARK: - Identifiers

    /// Swift keywords are backticked; names starting with a digit get a `_`
    /// prefix; namespace types are UpperCamelCase.
    @Test
    func keywordsAreBacktickedAndLeadingDigitsPrefixed() throws {
        let seed = Self.seed([
            "default": Self.flag("bool", "true"),
            "class/default": Self.flag("bool", "true"),
            "keywords/init": Self.flag("bool", "true"),
            "keywords/self": Self.flag("bool", "true"),
            "3d/touch_enabled": Self.flag("bool", "true"),
            "2fa_enabled": Self.flag("bool", "true"),
        ])
        let output = try generate(seedJSON: seed)
        #expect(output.result.exitCode == 0)

        #expect(output.accessorSection.contains("    var `default`: Bool {"))
        #expect(output.accessorSection.contains("    var `class`: ClassNamespace {"))
        #expect(output.accessorSection.contains("    struct ClassNamespace {"))
        #expect(output.accessorSection.contains("        var `default`: Bool {"))
        #expect(output.accessorSection.contains("        var `init`: Bool {"))
        #expect(output.accessorSection.contains("        var `self`: Bool {"))
        #expect(output.accessorSection.contains("    var _3d: _3dNamespace {"))
        #expect(output.accessorSection.contains("        var touchEnabled: Bool {"))
        #expect(output.accessorSection.contains("    var _2faEnabled: Bool {"))
        #expect(output.descriptorSection.contains("    var `default`: FlagDescriptor<Bool> {"))
    }

    // MARK: - Collisions (the one hard failure)

    /// `a/b_c` and `a/b/c` both map to `bC` in namespace `a`. Codegen must fail
    /// the build naming both keys rather than silently dropping one.
    @Test
    func identifierCollisionFailsNamingBothKeys() throws {
        let seed = Self.seed([
            "a/b_c": Self.flag("bool", "true"),
            "a/b/c": Self.flag("bool", "false"),
        ])
        let output = try generate(seedJSON: seed)
        #expect(output.result.exitCode != 0)
        #expect(output.result.stderr.contains("error:"))
        #expect(output.result.stderr.contains("\"a/b_c\""))
        #expect(output.result.stderr.contains("\"a/b/c\""))
        #expect(output.result.stderr.contains("'bC'"))
        #expect(output.swiftSource.isEmpty)
    }

    /// A root-level flag and a namespace with the same name would both declare
    /// `var store` on `Bunting`.
    @Test
    func rootFlagCollidingWithNamespaceFails() throws {
        let seed = Self.seed([
            "store": Self.flag("bool", "true"),
            "store/enabled": Self.flag("bool", "true"),
        ])
        let output = try generate(seedJSON: seed)
        #expect(output.result.exitCode != 0)
        #expect(output.result.stderr.contains("\"store\""))
        #expect(output.result.stderr.contains("\"store/enabled\""))
        #expect(output.result.stderr.contains("'store'"))
    }

    /// A generated property with the name of one of `Bunting`'s public
    /// properties would shadow it in the app's module (for example
    /// `Bunting.shared` would stop resolving), so codegen rejects them. The list
    /// is read from Bunting.swift so new public properties can't be missed.
    @Test
    func buntingPropertyNamesAreRejected() throws {
        let source = try String(contentsOf: Self.repositoryRoot
            .appendingPathComponent("Sources/Bunting/Bunting.swift"), encoding: .utf8)
        let pattern = try Regex(
            #"^    (?:@\w+\s+)*public (?:private\(set\) |weak |static |nonisolated )*var (\w+)"#
        ).anchorsMatchLineEndings()
        let names = source.matches(of: pattern).compactMap { $0.output[1].substring.map(String.init) }
        #expect(names.count >= 10)
        #expect(names.contains("shared"))

        let keys = names + ["bunting", "all_flags"]
        let seed = Self.seed(keys.map { (key: $0, body: Self.flag("bool", "true")) })

        let output = try generate(seedJSON: seed)
        #expect(output.result.exitCode != 0)
        for name in names + ["bunting", "allFlags"] {
            #expect(output.result.stderr.contains("'\(name)'"), "no collision reported for \(name)")
        }
    }

    // MARK: - C1: skip with a warning, never fail

    /// Unknown types and development defaults that don't match the declared type
    /// skip the flag with a warning; the rest of the seed still generates.
    @Test
    func invalidFlagsAreSkippedWithWarnings() throws {
        let seed = Self.seed([
            "ok_flag": Self.flag("bool", "true"),
            "legacy_bool": Self.flag("boolean", "true"),
            "int_from_string": Self.flag("int", "\"3\""),
            "int_from_fraction": Self.flag("int", "1.5"),
            "bool_from_number": Self.flag("bool", "1"),
            "double_from_bool": Self.flag("double", "true"),
            "string_from_number": Self.flag("string", "5"),
            "json_from_object": Self.flag("json", "{\"a\": 1}"),
            "int_above_safe_range": Self.flag("int", "9007199254740992"),
            "int_min": Self.flag("int", "-9223372036854775808"),
            "json_from_array": Self.flag("json", "[1, 2]"),
            "date_not_iso": Self.flag("date", "\"next tuesday\""),
            "date_without_time": Self.flag("date", "\"2026-01-01\""),
            "date_with_offset": Self.flag("date", "\"2026-01-01T02:00:00+02:00\""),
            "date_without_zone": Self.flag("date", "\"2026-01-01T00:00:00\""),
            "date_out_of_range": Self.flag("date", "\"2026-13-01T00:00:00Z\""),
            "date_feb_30": Self.flag("date", "\"2026-02-30T00:00:00Z\""),
            "date_feb_29_non_leap": Self.flag("date", "\"2026-02-29T00:00:00Z\""),
            "date_feb_29_century": Self.flag("date", "\"1900-02-29T00:00:00Z\""),
            "date_hour_24": Self.flag("date", "\"2026-01-01T24:00:00Z\""),
            "date_minute_60": Self.flag("date", "\"2026-01-01T23:60:00Z\""),
            "date_leap_second": Self.flag("date", "\"2026-12-31T23:59:60Z\""),
            "date_four_digit_fraction": Self.flag("date", "\"2026-01-01T00:00:00.1234Z\""),
            "date_empty_fraction": Self.flag("date", "\"2026-01-01T00:00:00.Z\""),
            "date_year_zero": Self.flag("date", "\"0000-01-01T00:00:00Z\""),
            "null_default": Self.flag("bool", "null"),
            "not_an_object": "5",
            "no_development": "{\"type\": \"bool\"}",
        ])
        let output = try generate(seedJSON: seed)
        #expect(output.result.exitCode == 0)
        #expect(output.swiftSource.contains("var okFlag: Bool {"))

        let skipped = [
            "legacy_bool", "int_from_string", "int_from_fraction", "bool_from_number",
            "double_from_bool", "string_from_number", "json_from_object", "int_above_safe_range",
            "int_min", "json_from_array", "date_not_iso", "date_without_time", "date_with_offset",
            "date_without_zone", "date_out_of_range", "date_feb_30", "date_feb_29_non_leap",
            "date_feb_29_century", "date_hour_24", "date_minute_60", "date_leap_second", "date_four_digit_fraction",
            "date_empty_fraction", "date_year_zero", "null_default", "not_an_object",
            "no_development",
        ]
        for key in skipped {
            #expect(
                output.result.stderr.contains("warning: Bunting codegen skipped flag \"\(key)\""),
                "no warning for \(key)")
            #expect(output.swiftSource.contains("(\"\(key)\"") == false, "accessor generated for \(key)")
            #expect(output.swiftSource.contains("// - \"\(key)\""), "\(key) not listed in header")
        }
        #expect(output.result.stderr.contains("unknown type \"boolean\""))
    }

    /// The legacy `defaultValue` key is no longer part of the contract: the
    /// flag is skipped with a warning that says how to fix it.
    @Test
    func legacyDefaultValueKeyIsSkippedWithWarning() throws {
        let seed = """
            {
              "flags": {
                "legacy_default_flag": {
                  "type": "bool",
                  "development": {"defaultValue": true},
                  "beta": {"defaultValue": true},
                  "production": {"defaultValue": true}
                }
              }
            }
            """
        let output = try generate(seedJSON: seed)
        #expect(output.result.exitCode == 0)
        #expect(output.swiftSource.contains("legacyDefaultFlag") == false)
        #expect(output.result.stderr.contains("skipped flag \"legacy_default_flag\""))
        #expect(output.result.stderr.contains("rename the key to \"default\""))
    }

    // MARK: - C2: typed coercion

    /// Defaults are interpreted by the declared type, never by shape, following
    /// the admin's reference decoder (`isValidWireValue`).
    @Test
    func defaultsAreCoercedByDeclaredType() throws {
        let seed = Self.seed([
            "t/int_value": Self.flag("int", "-42"),
            "t/int_whole_double": Self.flag("int", "2.0"),
            "t/int_exponent": Self.flag("int", "1e3"),
            "t/int_max_safe": Self.flag("int", "9007199254740991"),
            "t/double_whole": Self.flag("double", "3"),
            "t/double_fraction": Self.flag("double", "0.1"),
            "t/double_tiny": Self.flag("double", "1e-7"),
            "t/string_looks_bool": Self.flag("string", "\"true\""),
            "t/string_looks_number": Self.flag("string", "\"42\""),
            "t/json_verbatim": Self.flag("json", "\"[1, 2]\""),
            "t/date_plain": Self.flag("date", "\"2026-01-01T00:00:00Z\""),
            "t/date_fractional": Self.flag("date", "\"2026-01-01T00:00:00.250Z\""),
            "t/date_one_digit_fraction": Self.flag("date", "\"2026-01-01T00:00:00.5Z\""),
            "t/date_three_digit_fraction": Self.flag("date", "\"2026-01-01T00:00:00.123Z\""),
            "t/date_leap_day": Self.flag("date", "\"2024-02-29T23:59:59Z\""),
            "t/date_year_one": Self.flag("date", "\"0001-01-01T00:00:00Z\""),
            "t/date_century_leap_day": Self.flag("date", "\"2000-02-29T00:00:00Z\""),
        ])
        let output = try generate(seedJSON: seed)
        #expect(output.result.exitCode == 0)
        let source = output.accessorSection

        #expect(source.contains("_bunting.int(\"t/int_value\", default: -42)"))
        #expect(source.contains("_bunting.int(\"t/int_whole_double\", default: 2)"))
        #expect(source.contains("_bunting.int(\"t/int_exponent\", default: 1000)"))
        #expect(source.contains("_bunting.int(\"t/int_max_safe\", default: 9007199254740991)"))
        #expect(source.contains("_bunting.double(\"t/double_whole\", default: 3.0)"))
        #expect(source.contains("_bunting.double(\"t/double_fraction\", default: 0.1)"))
        #expect(source.contains("_bunting.double(\"t/double_tiny\", default: 1e-07)"))
        #expect(source.contains("var stringLooksBool: String {"))
        #expect(source.contains("_bunting.string(\"t/string_looks_bool\", default: \"true\")"))
        #expect(source.contains("_bunting.string(\"t/string_looks_number\", default: \"42\")"))
        #expect(source.contains("var jsonVerbatim: JSONData? {"))
        #expect(
            source.contains(
                "_bunting.date(\"t/date_plain\", default: Date(timeIntervalSince1970: 1767225600.0))"))
        #expect(
            source.contains(
                "_bunting.date(\"t/date_fractional\", default: Date(timeIntervalSince1970: 1767225600.25))"
            ))
        #expect(
            source.contains(
                "_bunting.date(\"t/date_one_digit_fraction\", default: Date(timeIntervalSince1970: 1767225600.5))"
            ))
        #expect(
            source.contains(
                "_bunting.date(\"t/date_three_digit_fraction\", default: Date(timeIntervalSince1970: 1767225600.123))"
            ))
        #expect(
            source.contains(
                "_bunting.date(\"t/date_leap_day\", default: Date(timeIntervalSince1970: 1709251199.0))"))
        // Proleptic Gregorian, matching JavaScript's Date.parse.
        #expect(
            source.contains(
                "_bunting.date(\"t/date_year_one\", default: Date(timeIntervalSince1970: -62135596800.0))"))
        #expect(
            source.contains(
                "_bunting.date(\"t/date_century_leap_day\", default: Date(timeIntervalSince1970: 951782400.0))"))
    }

    // MARK: - Fallback mode

    /// With no seed (the plugin passes an empty path), codegen writes a fallback
    /// that compiles alongside the library. It must not redeclare library types.
    @Test
    func fallbackDoesNotRedeclareLibraryTypes() throws {
        try SubprocessTestSupport.withTemporaryDirectory { directory in
            let output = try Self.generate(configPath: "", in: directory)
            #expect(output.result.exitCode == 0)
            Self.expectFallback(output)
        }
    }

    /// A missing file, malformed JSON, or JSON without `flags` all fall back
    /// instead of failing the build.
    @Test(arguments: ["missing", "{ not json", "{\"schema_version\": 1}", "{\"flags\": []}"])
    func unusableSeedFallsBack(seedJSON: String) throws {
        try SubprocessTestSupport.withTemporaryDirectory { directory in
            let configURL = directory.appendingPathComponent("BuntingConfig.json")
            if seedJSON != "missing" {
                try seedJSON.write(to: configURL, atomically: true, encoding: .utf8)
            }
            let output = try Self.generate(configPath: configURL.path, in: directory)
            #expect(output.result.exitCode == 0)
            Self.expectFallback(output)
        }
    }

    private static func expectFallback(_ output: GeneratedOutput) {
        #expect(output.swiftSource.contains("Fallback Mode"))
        #expect(output.swiftSource.contains("extension BuntingPaths {"))
        for libraryType in ["BuntingPaths", "FlagDescriptor", "FlagListItem"] {
            #expect(output.swiftSource.contains("struct \(libraryType)") == false)
        }
    }

    // MARK: - Helpers

    /// The package root, found relative to this file.
    static let repositoryRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()  // BuntingTests
        .deletingLastPathComponent()  // Tests
        .deletingLastPathComponent()
}

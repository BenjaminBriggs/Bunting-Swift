import SwiftUI

#if canImport(UIKit)
    import UIKit
#elseif canImport(AppKit)
    import AppKit
#endif

@available(iOS 16.0, macOS 13.0, tvOS 16.0, watchOS 9.0, *)
public struct BuntingDetailsSheet: View {
    let environment: BuntingEnvironment
    let configVersion: String?
    let publishedAt: Date?
    let signatureVerified: Bool
    let configSource: ConfigSource?
    let localID: String
    let userFingerprint: String?
    let lastFetchTime: Date?
    let etag: String?
    let showResetIdentity: Bool
    let onResetIdentity: (() -> Void)?
    let onRefresh: (() async -> Void)?
    @State private var isRefreshing = false
    let onChangeEnvironment: ((BuntingEnvironment) -> Void)?
    @State private var selectedEnvironment: BuntingEnvironment
    
    @State private var showResetConfirmation = false
    @State private var fingerprintCopied = false

    public init(
        environment: BuntingEnvironment,
        configVersion: String?,
        publishedAt: Date?,
        signatureVerified: Bool,
        configSource: ConfigSource? = nil,
        localID: String,
        userFingerprint: String? = nil,
        lastFetchTime: Date?,
        etag: String?,
        showResetIdentity: Bool = false,
        onResetIdentity: (() -> Void)? = nil,
        onRefresh: (() async -> Void)? = nil,
        onChangeEnvironment: ((BuntingEnvironment) -> Void)? = nil
    ) {
        self.environment = environment
        self.configVersion = configVersion
        self.publishedAt = publishedAt
        self.signatureVerified = signatureVerified
        self.configSource = configSource
        self.localID = localID
        self.userFingerprint = userFingerprint
        self.lastFetchTime = lastFetchTime
        self.etag = etag
        self.showResetIdentity = showResetIdentity
        self.onResetIdentity = onResetIdentity
        self.onRefresh = onRefresh
        self.onChangeEnvironment = onChangeEnvironment
        _selectedEnvironment = State(initialValue: environment)
    }
    
    public var body: some View {
        NavigationStack {
            List {
                Section("Configuration") {
                    if let onChangeEnvironment {
                        Picker("Environment", selection: $selectedEnvironment) {
                            Text("Development").tag(BuntingEnvironment.development)
                            Text("Beta").tag(BuntingEnvironment.beta)
                            Text("Production").tag(BuntingEnvironment.production)
                        }
                        #if os(iOS)
                        .pickerStyle(.segmented)
                        #endif
                        .onChange(of: selectedEnvironment) { _, newValue in
                            onChangeEnvironment(newValue)
                        }
                    } else {
                        LabeledContent("Environment", value: selectedEnvironment.rawValue.capitalized)
                    }
                }
                
                Section("Status") {
                    if let version = configVersion {
                        LabeledContent("Version", value: version)
                    }
                    if let published = publishedAt {
                        LabeledContent("Published") {
                            VStack(alignment: .trailing, spacing: 2) {
                                Text(published, style: .relative)
                                Text(published, style: .date)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    LabeledContent("Signature") {
                        HStack {
                            if signatureVerified {
                                Image(systemName: "checkmark.seal.fill").foregroundStyle(.green)
                                Text("Verified")
                            } else {
                                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                                Text("Not Verified")
                            }
                        }
                        .font(.subheadline)
                    }
                    if let configSource {
                        LabeledContent("Source", value: configSource.rawValue.capitalized)
                    }
                }

                if let userFingerprint {
                    Section {
                        HStack {
                            Text(userFingerprint)
                                .font(.system(.caption, design: .monospaced))
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .selectableText()
                            #if os(iOS) || os(visionOS) || os(macOS)
                                Spacer()
                                Button {
                                    copyToPasteboard(userFingerprint)
                                    fingerprintCopied = true
                                    Task {
                                        try? await Task.sleep(nanoseconds: 1_500_000_000)
                                        fingerprintCopied = false
                                    }
                                } label: {
                                    Label(
                                        fingerprintCopied ? "Copied" : "Copy",
                                        systemImage: fingerprintCopied ? "checkmark" : "doc.on.doc"
                                    )
                                    .labelStyle(.iconOnly)
                                }
                                .buttonStyle(.borderless)
                            #endif
                        }
                    } header: {
                        Text("Fingerprint")
                    } footer: {
                        Text("Paste into the Bunting admin to see how every flag resolved for this device.")
                    }
                }

                if etag != nil || lastFetchTime != nil {
                    Section {
                        if let last = lastFetchTime {
                            LabeledContent("Last Fetch") {
                                Text(last, style: .relative)
                            }
                        }
                        if let etag = etag {
                            LabeledContent("ETag") {
                                Text(etag)
                                    .font(.system(.caption, design: .monospaced))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }
                    } header: {
                        Text("Network")
                    } footer: {
                        if etag != nil {
                            Text("ETag is used for efficient caching with conditional GET.")
                        }
                    }
                }
                
                Section {
                    LabeledContent("Local ID") {
                        Text(localID)
                            .font(.system(.caption, design: .monospaced))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .selectableText()
                    }
                    
                    if showResetIdentity, let onResetIdentity {
                        Button(role: .destructive) {
                            showResetConfirmation.toggle()
                        } label: {
                            Label("Reset Identity", systemImage: "arrow.clockwise")
                        }
                        .confirmationDialog(
                            "Reset Identity?",
                            isPresented: $showResetConfirmation,
                            titleVisibility: .visible
                        ) {
                            Button("Reset", role: .destructive) {
                                onResetIdentity()
                            }
                            Button("Cancel", role: .cancel) {}
                        } message: {
                            Text("This will generate a new UUID and may change rollout buckets.")
                        }
                    }
                } header: {
                    Text("Device Identity")
                } footer: {
                    Text("The local ID is stored in the keychain and used for deterministic bucketing.")
                }
            }
            .navigationTitle("Details")
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                if let onRefresh {
                    ToolbarItem(placement: trailingToolbarPlacement) {
                        Button {
                            Task {
                                isRefreshing = true
                                await onRefresh()
                                isRefreshing = false
                            }
                        } label: {
                            if isRefreshing {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "arrow.clockwise")
                            }
                        }
                        .disabled(isRefreshing)
                    }
                }
            }
        }
    }

    private var trailingToolbarPlacement: ToolbarItemPlacement {
        #if os(iOS)
            return .navigationBarTrailing
        #else
            return .automatic
        #endif
    }

    #if os(iOS) || os(visionOS) || os(macOS)
        private func copyToPasteboard(_ value: String) {
            #if os(macOS)
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(value, forType: .string)
            #else
                UIPasteboard.general.string = value
            #endif
        }
    #endif
}

#Preview("Details Sheet Example") {
    BuntingDetailsSheet(
        environment: .production,
        configVersion: "2025-01-15.1",
        publishedAt: ISO8601DateFormatter().date(from: "2025-01-15T10:00:00Z"),
        signatureVerified: true,
        localID: "8F6B4D3C-2A1B-4E0F-98C1-1234567890AB",
        userFingerprint: "2025-01-15.1.14D9A2C47B",
        lastFetchTime: Date(timeIntervalSinceNow: -3600),
        etag: "W/\"abcd1234\"",
        showResetIdentity: true,
        onResetIdentity: {}
    )
}

#Preview("Unverified — Minimal Data") {
    BuntingDetailsSheet(
        environment: .beta,
        configVersion: nil,
        publishedAt: nil,
        signatureVerified: false,
        localID: "D1C2B3A4-0000-1111-2222-333344445555",
        lastFetchTime: nil,
        etag: nil,
        showResetIdentity: false
    )
}

#Preview("With ETag, No Last Fetch") {
    BuntingDetailsSheet(
        environment: .development,
        configVersion: "2025-02-10.3",
        publishedAt: ISO8601DateFormatter().date(from: "2025-02-10T08:30:00Z"),
        signatureVerified: true,
        localID: "11111111-2222-3333-4444-555555555555",
        lastFetchTime: nil,
        etag: "\"etag-987654\"",
        showResetIdentity: true,
        onResetIdentity: {}
    )
}

#Preview("Long Values") {
    BuntingDetailsSheet(
        environment: .production,
        configVersion: "2025-03-01.12-extra-long-version-identifier",
        publishedAt: ISO8601DateFormatter().date(from: "2025-03-01T12:00:00Z"),
        signatureVerified: true,
        localID: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEFFFFFFFF",
        lastFetchTime: Date(timeIntervalSinceNow: -86400),
        etag: "W/\"very-long-etag-value-1234567890abcdefghijklmnopqrstuvwxyz\"",
        showResetIdentity: false
    )
}

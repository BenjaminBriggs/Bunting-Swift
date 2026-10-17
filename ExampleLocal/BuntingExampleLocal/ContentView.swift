import Bunting
import SwiftUI

struct ContentView: View {
    private var bunting: Bunting { Bunting.shared }

    var body: some View {
        NavigationStack {
            List {
                Section("Configuration") {
                    LabeledContent("Version", value: bunting.configVersion ?? "not loaded")
                    LabeledContent("Source", value: sourceDescription)
                    LabeledContent("Signature verified", value: "\(bunting.signatureVerified)")
                    LabeledContent("Environment", value: bunting.environment.rawValue)
                    LabeledContent(
                        "Last fetch",
                        value: bunting.lastFetchTime.map { $0.formatted(date: .omitted, time: .standard) } ?? "—"
                    )
                }

                if bunting.configVersion == nil {
                    Section {
                        Text(
                            """
                            No config loaded. Is the admin stack running, and did you \
                            generate BuntingConfig.plist with scripts/local-bootstrap.sh?
                            """
                        )
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    }
                }

                Section {
                    Button("Refresh from local admin") {
                        Task { await bunting.refresh() }
                    }
                    NavigationLink("Info View") {
                        BuntingInfoView()
                    }
                    NavigationLink("Debug View") {
                        BuntingDebugView()
                    }
                }
            }
            .navigationTitle("Bunting Local")
        }
    }

    private var sourceDescription: String {
        switch bunting.configSource {
        case .fetched: "network"
        case .cache: "cache"
        case .seed: "bundled seed"
        case nil: "none"
        }
    }
}

#Preview {
    ContentView()
}

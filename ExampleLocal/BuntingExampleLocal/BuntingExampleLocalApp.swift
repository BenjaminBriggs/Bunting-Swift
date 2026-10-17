import Bunting
import SwiftUI

/// Dev harness against a locally running bunting-admin — see ExampleLocal/README.md.
/// Unlike BuntingExample there is no bundled seed and no codegen; the app fetches,
/// verifies, and evaluates live config from the local MinIO endpoint.
@main
struct BuntingExampleLocalApp: App {

    init() {
        // The plist is generated (and gitignored) by scripts/local-bootstrap.sh.
        // Until it runs, configure throws and Bunting.shared serves defaults.
        try? Bunting.configure(environment: .development)
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}

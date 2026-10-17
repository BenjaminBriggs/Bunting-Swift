import SwiftUI

extension View {
    /// Enables text selection where the platform supports it (not tvOS or watchOS).
    @ViewBuilder
    func selectableText() -> some View {
        #if os(tvOS) || os(watchOS)
        self
        #else
        self.textSelection(.enabled)
        #endif
    }

    /// Runs the list row separator edge to edge where the platform draws one
    /// (not tvOS or watchOS).
    @ViewBuilder
    func fullWidthListRowSeparator() -> some View {
        #if os(tvOS) || os(watchOS)
        self
        #else
        self
            .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
            .alignmentGuide(.listRowSeparatorTrailing) { dimension in
                dimension.width
            }
        #endif
    }
}

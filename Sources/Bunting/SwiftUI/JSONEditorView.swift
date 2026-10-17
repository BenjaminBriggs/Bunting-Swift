import SwiftUI

// This could be much improved to make a better
// json input experience but for now this is fine
struct JSONEditorView: View {
    @Binding var text: String
    var body: some View {
        editor
            .font(.system(.body, design: .monospaced))
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button("Format") {
                        if let pretty = prettyPrintedJSON(text) {
                            text = pretty
                        }
                    }
                }
            }
    }
    
    /// tvOS and watchOS have no TextEditor; a vertically growing TextField stands in.
    @ViewBuilder
    private var editor: some View {
        #if os(tvOS) || os(watchOS)
        TextField("JSON", text: $text, axis: .vertical)
        #else
        TextEditor(text: $text)
        #endif
    }

    private func prettyPrintedJSON(_ text: String) -> String? {
        guard let data = text.data(using: .utf8) else { return nil }
        guard let obj = try? JSONSerialization.jsonObject(with: data) else { return nil }
        guard JSONSerialization.isValidJSONObject(obj) else { return nil }
        guard let pretty = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted]) else { return nil }
        return String(data: pretty, encoding: .utf8)
    }
    
    private var isJSONValid: Bool {
        prettyPrintedJSON(text) != nil
    }
}

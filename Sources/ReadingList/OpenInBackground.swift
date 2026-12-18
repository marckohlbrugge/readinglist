import AppKit
import SwiftUI

/// Opens a link in the default browser without bringing the browser to the front,
/// so the user stays in Reading List.
@MainActor
func openURLInBackground(_ url: URL) {
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.activates = false
    NSWorkspace.shared.open(url, configuration: configuration)
}

extension FocusedValues {
    @Entry var selectedItemURL: URL?
}

struct OpenInBackgroundCommands: Commands {
    @FocusedValue(\.selectedItemURL) private var selectedItemURL

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("Open in Safari in Background") {
                if let selectedItemURL {
                    openURLInBackground(selectedItemURL)
                }
            }
            .keyboardShortcut(.return, modifiers: [.command, .shift])
            .disabled(selectedItemURL == nil)
        }
    }
}

import AppKit
import WebKit
import OmuxSessions

extension BrowserSession {
    // Isolated content world. Capture one real click, never page-generated events.
    func beginDesignPick() {
        guard !isPickingDesign, !isPrivate, Self.isLocalDevelopmentURL(view.url) else { return }
        isPickingDesign = true
        Task {
            defer { isPickingDesign = false }
            do {
                let payload = try await view.callAsyncJavaScript(try DesignPickerResource.script(), arguments: [:], in: nil, contentWorld: .defaultClient)
                if let text = payload as? String {
                    pageSource = text
                    showsPageSource = true
                }
            } catch {
                if !view.isLoading { self.designError = "Design selection ended. Select an element on the current local page." }
            }
        }
    }
}

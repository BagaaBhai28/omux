import AppKit
import SwiftUI
import Testing
@testable import Omux

@MainActor
@Test func mobileAccessGuideWrapsAtLargeTextSize() {
    _ = NSApplication.shared

    func fittingSize(width: CGFloat) -> NSSize {
        let view = NSHostingView(rootView: MobileAccessModeGuide()
            .font(.system(size: 26))
            .frame(width: width, alignment: .leading))
        view.layoutSubtreeIfNeeded()
        return view.fittingSize
    }

    // The 440-point panel has 22 points of padding and 2 points of scroll content inset on each side.
    let panelWidth: CGFloat = 392
    let inPanel = fittingSize(width: panelWidth)
    let wide = fittingSize(width: 780)
    #expect(abs(inPanel.width - panelWidth) < 1)
    #expect(inPanel.height > wide.height)
}

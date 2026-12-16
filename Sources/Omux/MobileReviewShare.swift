import SwiftUI

struct MobileReviewShare: View {
    let model: AppModel
    let workspace: UUID
    let kind: String
    let content: [[String]]
    var showsCaptureTime = false
    @ViewState private var confirming = false
    @ViewState private var failure = false

    var body: some View {
        let host = model.mobileAccess
        HStack {
            Button("Share with phone…") { confirming = true }.disabled(content.isEmpty)
            if host.hasReview(workspace, kind: kind) {
                Button("Stop sharing") { host.clearReview(workspace, kind: kind) }
            }
            if showsCaptureTime {
                if let capturedAt = host.reviewCapturedAt(workspace, kind: kind) {
                    Text("Snapshot captured \(capturedAt, format: .dateTime.month().day().hour().minute().second())")
                        .foregroundStyle(.secondary)
                } else {
                    Text("No snapshot shared").foregroundStyle(.secondary)
                }
            }
        }
        .alert("Could not share snapshot", isPresented: $failure) {
            Button("OK") {}
        } message: {
            Text("Pair a phone with access to this workspace or select fewer results.")
        }
        .confirmationDialog("Share \(kind) snapshot?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Share for 10 minutes") {
                failure = !host.shareReview(workspace, kind: kind, rows: content)
            }
        } message: {
            Text("All currently paired devices with access to this workspace can read and copy this snapshot. Check for private data first.")
        }
    }
}

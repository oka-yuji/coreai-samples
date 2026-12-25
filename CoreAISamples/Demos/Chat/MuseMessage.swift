import SwiftUI

struct MuseMessage: View {
    let text: String
    let fromUser: Bool

    var body: some View {
        VStack(alignment: fromUser ? .trailing : .leading, spacing: 6) {
            Text(fromUser ? "You" : "Muse Glimmer")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            if fromUser {
                Text(verbatim: text)
                    .padding(12)
                    .background(.tint.opacity(0.1), in: RoundedRectangle(cornerRadius: 14))
            } else {
                Text(verbatim: text)
                    .lineSpacing(3)
            }
        }
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: fromUser ? .trailing : .leading)
    }
}

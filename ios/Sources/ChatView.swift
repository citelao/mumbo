import SwiftUI

struct ChatView: View {
    var messages: [Message]

    var body: some View {
        messageList
            .navigationTitle("Chat")
            .navigationBarTitleDisplayMode(.inline)
    }

    private var messageList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 4) {
                // Messages are only ever added, so their positions identify them.
                ForEach(Array(messages.enumerated()), id: \.offset) { index, message in
                    MessageRow(message: message, showsHeader: startsGroup(at: index))
                        .padding(.horizontal)
                }
            }
        }
        .defaultScrollAnchor(.bottom)
        .overlay {
            if messages.isEmpty {
                ContentUnavailableView("No Messages", systemImage: "bubble.left.and.bubble.right")
            }
        }
    }

    /// Messages sent close together by one person share a single header.
    private func startsGroup(at index: Int) -> Bool {
        guard index > 0 else { return true }
        let previous = messages[index - 1]
        let message = messages[index]
        return !previous.sender.isSame(as: message.sender)
            || !previous.audience.isSame(as: message.audience)
            || message.time.timeIntervalSince(previous.time) > 5 * 60
    }
}

struct MessageRow: View {
    var message: Message
    var showsHeader: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if showsHeader {
                HStack(alignment: .firstTextBaseline) {
                    Text(message.sender.displayName)
                        .fontWeight(message.sender.user?.isMe == true ? .bold : .semibold)
                        .foregroundStyle(message.sender == .server ? .secondary : .primary)
                    if case .direct(let recipients) = message.audience {
                        PrivacyLabel(recipients: recipients)
                    }
                    Text(message.time, style: .time)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 12)
            }

            ForEach(Array(message.pieces.enumerated()), id: \.offset) { _, piece in
                switch piece {
                case .text(let text):
                    Text(text)
                        .foregroundStyle(message.sender == .server ? .secondary : .primary)
                        .textSelection(.enabled)
                case .image:
                    ImagePlaceholder()
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Who can see a private message.
struct PrivacyLabel: View {
    /// `nil` for people we don't know.
    var recipients: [User?]

    var body: some View {
        Label(text, systemImage: "lock.fill")
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    var text: String {
        if recipients.allSatisfy({ $0?.isMe == true }) { return "Only you" }
        let names = recipients.map { user in
            guard let user else { return "Unknown" }
            return user.isMe ? "you" : user.name
        }
        return "To " + names.formatted(.list(type: .and))
    }
}

struct ImagePlaceholder: View {
    var body: some View {
        Label("This image can't be shown", systemImage: "photo.badge.exclamationmark")
            .font(.callout)
            .foregroundStyle(.secondary)
    }
}

#if DEBUG
#Preview("Chat") {
    NavigationStack {
        ChatView(messages: Message.mocks)
    }
}

#Preview("Empty chat") {
    NavigationStack {
        ChatView(messages: [])
    }
}
#endif

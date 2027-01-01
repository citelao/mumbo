import SwiftUI

struct ChatView: View {
    var channelName: String
    var messages: [Message]

    var body: some View {
        messageList
            .navigationTitle(channelName)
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
                ContentUnavailableView(
                    "No Messages", systemImage: "bubble.left.and.bubble.right",
                    description: Text("You'll see messages sent while you're connected."))
            }
        }
    }

    /// Messages sent close together by one person share a single header.
    private func startsGroup(at index: Int) -> Bool {
        guard index > 0 else { return true }
        let previous = messages[index - 1]
        let message = messages[index]
        return previous.sender != message.sender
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
                    Text(message.senderName)
                        .fontWeight(message.sender?.isMe == true ? .bold : .semibold)
                        .foregroundStyle(message.sender == nil ? .secondary : .primary)
                    Text(message.time, style: .time)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 12)
            }

            Text(message.text)
                .foregroundStyle(message.sender == nil ? .secondary : .primary)
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

#if DEBUG
#Preview("Chat") {
    NavigationStack {
        ChatView(channelName: "Games", messages: Message.mocks)
    }
}

#Preview("Empty chat") {
    NavigationStack {
        ChatView(channelName: "Games", messages: [])
    }
}
#endif

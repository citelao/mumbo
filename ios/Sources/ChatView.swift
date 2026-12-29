import SwiftUI

struct ChatMessage: Identifiable {
    enum Content {
        case text(AttributedString)
        case image
    }

    var id = UUID()
    /// `nil` for messages from the server itself.
    var sender: String?
    var isSelf = false
    /// Sent only to us, rather than to the channel.
    var isPrivate = false
    var time: Date
    var content: Content
}

struct ChatView: View {
    var channelName: String
    @State var messages = ChatMessage.samples
    @State private var draft = ""

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 4) {
                ForEach(Array(messages.enumerated()), id: \.element.id) { index, message in
                    MessageRow(message: message, showsHeader: startsGroup(at: index))
                }
            }
            .padding()
        }
        .defaultScrollAnchor(.bottom)
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom, spacing: 12) {
            MessageComposer(placeholder: "Message \(channelName)", draft: $draft, onSend: send)
        }
        .navigationTitle(channelName)
        .navigationBarTitleDisplayMode(.inline)
    }

    /// Messages sent close together by one person share a single header.
    private func startsGroup(at index: Int) -> Bool {
        guard index > 0 else { return true }
        let previous = messages[index - 1]
        let message = messages[index]
        return previous.sender != message.sender
            || previous.isPrivate != message.isPrivate
            || message.time.timeIntervalSince(previous.time) > 5 * 60
    }

    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        messages.append(ChatMessage(sender: "Ben", isSelf: true, time: .now, content: .text(AttributedString(text))))
        draft = ""
    }
}

struct MessageRow: View {
    var message: ChatMessage
    var showsHeader: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if showsHeader {
                HStack(alignment: .firstTextBaseline) {
                    Text(message.sender ?? "Server")
                        .fontWeight(message.isSelf ? .bold : .semibold)
                        .foregroundStyle(message.sender == nil ? .secondary : .primary)
                    if message.isPrivate {
                        Label("Only you", systemImage: "lock.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Text(message.time, style: .time)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 12)
            }

            switch message.content {
            case .text(let text):
                Text(text)
                    .foregroundStyle(message.sender == nil ? .secondary : .primary)
                    .textSelection(.enabled)
            case .image:
                // Stands in for a picture someone sent.
                RoundedRectangle(cornerRadius: 12)
                    .fill(.quaternary)
                    .overlay { Image(systemName: "photo").font(.largeTitle).foregroundStyle(.secondary) }
                    .aspectRatio(4 / 3, contentMode: .fit)
                    .frame(maxWidth: 240)
                    .accessibilityLabel("Image")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct MessageComposer: View {
    var placeholder: String
    @Binding var draft: String
    var onSend: () -> Void

    var body: some View {
        HStack(alignment: .bottom) {
            Button("Add image", systemImage: "photo") {
                // Pick an image
            }
            .labelStyle(.iconOnly)
            .frame(width: 44, height: 44)

            TextField(placeholder, text: $draft, axis: .vertical)
                .lineLimit(1...5)
                .padding(.vertical, 11)

            Button("Send", systemImage: "arrow.up.circle.fill", action: onSend)
                .labelStyle(.iconOnly)
                .font(.title)
                .frame(width: 44, height: 44)
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22))
        .padding(.horizontal)
        .padding(.bottom, 8)
    }
}

extension ChatMessage {
    static var samples: [ChatMessage] {
        func ago(_ minutes: Double) -> Date { .now.addingTimeInterval(-minutes * 60) }
        var link = AttributedString("mumble.info")
        link.link = URL(string: "https://www.mumble.info")

        return [
            ChatMessage(time: ago(42), content: .text("Welcome to WarmItUp! Be nice.")),
            ChatMessage(sender: "Frend", time: ago(30), content: .text("anyone on tonight?")),
            ChatMessage(sender: "Frend", time: ago(29), content: .text("I have an hour, maybe two if I skip dinner, which I am strongly considering")),
            ChatMessage(sender: "Ben", isSelf: true, time: ago(27), content: .text("yes! give me ten minutes")),
            ChatMessage(sender: "Quiet Frend", time: ago(12), content: .text("my mic is broken so I'm just typing")),
            ChatMessage(sender: "Quiet Frend", time: ago(12), content: .image),
            ChatMessage(sender: "Chatty Frend", isPrivate: true, time: ago(5), content: .text("psst, come to Team A")),
            ChatMessage(sender: "Frend", time: ago(1), content: .text("new version is out: " + link))
        ]
    }
}

#Preview("Chat") {
    NavigationStack {
        ChatView(channelName: "Games")
    }
}

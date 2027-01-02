import SwiftUI

struct ChatView: View {
    /// The channel we're in, if we know yet. Only for labels: `onSend` always sends to the one we're in.
    var channelName: String?
    var messages: [Message]
    var onSend: (String) throws -> Void
    /// Called whenever the newest messages are on screen.
    var onRead: () -> Void

    @Environment(\.scenePhase) private var scenePhase
    /// Which message is at the bottom of the screen, as an index into `messages`. SwiftUI updates this as
    /// we scroll. If we change it ourselves, SwiftUI scrolls to that message.
    @State private var lowestMessage: Int?
    @State private var draft = ""
    @State private var sendError: String?

    var body: some View {
        VStack(spacing: 0) {
            messageList
            composer
        }
        .onChange(of: draft) { sendError = nil }
        // During a call, iOS keeps the app running while the phone is locked or we're in another app. This
        // view still gets new messages then, but nobody has seen them until we're `.active` again.
        .onChange(of: scenePhase == .active ? messages.count : nil, initial: true) { _, seen in
            if seen != nil { onRead() }
        }
        .navigationTitle(channelName ?? "Chat")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var messageList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 4) {
                // Messages are only ever added, so their positions identify them.
                ForEach(Array(messages.enumerated()), id: \.offset) { index, message in
                    MessageRow(message: message, showsHeader: startsGroup(at: index))
                        .padding(.horizontal) // not outside the stack, or scrolling to a message hides it
                }
            }
            .scrollTargetLayout()
        }
        .defaultScrollAnchor(.bottom)
        .scrollPosition(id: $lowestMessage, anchor: .bottom)
        // defaultScrollAnchor goes by a guess at how tall the messages are, so it can stop short of the
        // last one. That can still set `lowestMessage` to the last one, and then setting it again would
        // do nothing, so clear it first.
        .task {
            lowestMessage = nil
            await Task.yield()
            lowestMessage = messages.indices.last
        }
        .onChange(of: messages.count) { oldCount, _ in
            // Follow new messages, unless we've scrolled up to read old ones.
            let wasAtBottom = lowestMessage == nil || lowestMessage == oldCount - 1
            if wasAtBottom || messages.last?.sender.user?.isMe == true { lowestMessage = messages.indices.last }
        }
        .scrollDismissesKeyboard(.interactively)
        .overlay {
            if messages.isEmpty {
                ContentUnavailableView("No Messages", systemImage: "bubble.left.and.bubble.right")
            }
        }
    }

    private var composer: some View {
        VStack(alignment: .leading) {
            if let sendError {
                Label("Not sent. \(sendError)", systemImage: "exclamationmark.circle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .padding(.horizontal, 12)
            }
            MessageComposer(placeholder: channelName.map { "Message \($0)" } ?? "Message", draft: $draft, onSend: send)
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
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

    /// Keeps the draft if it fails, to fix or try again.
    private func send() {
        do {
            try onSend(draft.trimmingCharacters(in: .whitespacesAndNewlines))
            draft = ""
        } catch {
            sendError = error.displayMessage
        }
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

            ForEach(Array(message.blocks.enumerated()), id: \.offset) { _, block in
                switch block {
                case .text(let spans):
                    Text(AttributedString(spans))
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
    var recipients: [User]

    var body: some View {
        Label(text, systemImage: "lock.fill")
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    var text: String {
        if recipients.allSatisfy(\.isMe) { return "Only you" }
        let names = recipients.map { $0.isMe ? "you" : $0.name }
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

struct MessageComposer: View {
    var placeholder: String
    @Binding var draft: String
    var onSend: () -> Void

    var body: some View {
        HStack(alignment: .bottom) {
            TextField(placeholder, text: $draft, axis: .vertical)
                .lineLimit(1...5)
                .padding(.vertical, 11)
                .padding(.leading)

            Button("Send", systemImage: "arrow.up.circle.fill", action: onSend)
                .labelStyle(.iconOnly)
                .font(.title)
                .frame(width: 44, height: 44)
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22))
    }
}

#if DEBUG
#Preview("Chat") {
    NavigationStack {
        ChatView(channelName: "Games", messages: Message.mocks, onSend: { _ in }, onRead: {})
    }
}

#Preview("Empty chat") {
    NavigationStack {
        ChatView(channelName: "Games", messages: [], onSend: { _ in
            throw SessionError.Failed(reason: "This message is too long to send")
        }, onRead: {})
    }
}
#endif

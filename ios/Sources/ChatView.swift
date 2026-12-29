import SwiftUI

struct ChatView: View {
    var channelName: String
    var messages: [Message]

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 4) {
                // Messages are only ever added, so their positions identify them.
                ForEach(Array(messages.enumerated()), id: \.offset) { index, message in
                    MessageRow(message: message, showsHeader: startsGroup(at: index))
                }
            }
            .padding()
        }
        .defaultScrollAnchor(.bottom)
        .overlay {
            if messages.isEmpty {
                ContentUnavailableView(
                    "No Messages", systemImage: "bubble.left.and.bubble.right",
                    description: Text("You'll see messages sent while you're connected."))
            }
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
            || previous.recipients != message.recipients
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
                    if let privacy = message.privacy {
                        Label(privacy, systemImage: "lock.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Text(message.time, style: .time)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 12)
            }

            ForEach(Array(message.parts.enumerated()), id: \.offset) { _, part in
                switch part {
                case .text(let text):
                    Text(text)
                        .foregroundStyle(message.sender == nil ? .secondary : .primary)
                        .textSelection(.enabled)
                case .image(let data, let size):
                    MessageImage(data: data, size: size)
                case .hiddenImage:
                    HiddenImage()
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct MessageImage: View {
    private enum Loading { case loading, loaded(UIImage), failed }

    var data: Data
    var size: CGSize
    @State private var loading = Loading.loading

    var body: some View {
        switch loading {
        case .loading:
            sized(Rectangle().fill(.quaternary), to: size)
                .accessibilityLabel("Loading image")
                .task {
                    loading = await ImageDecoder.shared.decode(data).map(Loading.loaded) ?? .failed
                }
        case .loaded(let image):
            // Photos can be stored sideways, so go by the decoded size.
            sized(Image(uiImage: image).resizable(), to: image.size)
                .accessibilityLabel("Image")
        case .failed:
            HiddenImage()
        }
    }

    private func sized(_ content: some View, to size: CGSize) -> some View {
        content
            .aspectRatio(size, contentMode: .fit)
            .frame(maxWidth: size.width, maxHeight: min(size.height, 360), alignment: .leading)
            .clipShape(RoundedRectangle(cornerRadius: 12))
    }
}

struct HiddenImage: View {
    var body: some View {
        Label("This image can't be shown", systemImage: "photo.badge.exclamationmark")
            .font(.callout)
            .foregroundStyle(.secondary)
    }
}

/// Decodes one image at a time, or several large ones at once could use up our memory.
actor ImageDecoder {
    static let shared = ImageDecoder()

    /// `nil` if the image is broken, as anyone can send us one.
    func decode(_ data: Data) -> UIImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true, // turns photos the right way up
            kCGImageSourceThumbnailMaxPixelSize: 1600, // the largest that mumbo sends
            kCGImageSourceShouldCacheImmediately: true // or it would decode on the main thread
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { return nil }
        return UIImage(cgImage: image)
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

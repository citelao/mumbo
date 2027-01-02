import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct ChatView: View {
    /// The channel we're in, if we know yet. Only for labels: `onSend` decides where to send to.
    var channelName: String?
    var messages: [Message]
    var onSend: (String) throws -> Void
    var onSendImage: (Data) async throws -> Void
    /// Called whenever the newest messages are on screen.
    var onRead: () -> Void

    @Environment(\.scenePhase) private var scenePhase
    /// Which message is at the bottom of the screen, as an index into `messages`. SwiftUI updates this as
    /// we scroll. If we change it ourselves, SwiftUI scrolls to that message.
    @State private var lowestMessage: Int?
    @State private var draft = ""
    @State private var isSendingImage = false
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
            MessageComposer(
                placeholder: channelName.map { "Message \($0)" } ?? "Message", draft: $draft, isSendingImage: isSendingImage,
                onSend: send, onPickPhoto: { photo in Task { await send(photo) } })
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

    private func send(_ photo: PhotosPickerItem) async {
        isSendingImage = true
        defer { isSendingImage = false }
        sendError = nil
        do {
            guard let data = try await photo.loadTransferable(type: Data.self) else {
                throw SessionError.Failed(reason: "This photo can't be read")
            }
            try await onSendImage(data)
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
                case .image(let file?):
                    MessageImage(data: file.data, size: file.size)
                case .image(nil):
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

struct MessageImage: View {
    private enum Loading { case loading, loaded(UIImage), failed }

    var data: Data
    var size: CGSize
    @State private var loading = Loading.loading
    @State private var isNearScreen = false

    var body: some View {
        if case .failed = loading {
            ImagePlaceholder()
        } else {
            Rectangle()
                .fill(.quaternary)
                .overlay {
                    if case .loaded(let image) = loading {
                        Image(uiImage: image).resizable().scaledToFit()
                    }
                }
                .aspectRatio(size, contentMode: .fit)
                .frame(maxWidth: size.width, maxHeight: min(size.height, 360), alignment: .leading)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .accessibilityElement()
                .accessibilityLabel("Image")
                .accessibilityAddTraits(.isImage)
                .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 12))
                .contextMenu {
                    if case .loaded(let image) = loading, let original = OriginalImage(data) {
                        ShareLink(item: original, preview: SharePreview("Image", image: Image(uiImage: image)))
                        Button("Copy", systemImage: "doc.on.doc") {
                            original.copy(to: .general)
                        }
                    }
                }
                .onGeometryChange(for: Bool.self) { geometry in
                    let screen = geometry.bounds(of: .scrollView) ?? .infinite
                    return screen.insetBy(dx: 0, dy: -screen.height).intersects(CGRect(origin: .zero, size: geometry.size))
                } action: {
                    isNearScreen = $0
                }
                // Decoded images are big, so only keep the ones we need.
                .task(id: isNearScreen) {
                    guard isNearScreen else {
                        loading = .loading
                        return
                    }
                    let image = await ImageDecoder.shared.decode(data)
                    guard !Task.isCancelled else { return } // scrolled away in the meantime
                    loading = image.map(Loading.loaded) ?? .failed
                }
        }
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
    var isSendingImage: Bool
    var onSend: () -> Void
    var onPickPhoto: (PhotosPickerItem) -> Void

    @State private var photo: PhotosPickerItem?

    var body: some View {
        HStack(alignment: .bottom) {
            // iPhone photos are often HEIC, which we can't read, so ask for a compatible type like JPEG.
            PhotosPicker(selection: $photo, matching: .images, preferredItemEncoding: .compatible) {
                if isSendingImage {
                    ProgressView()
                } else {
                    Label("Add image", systemImage: "photo").labelStyle(.iconOnly)
                }
            }
            .frame(width: 44, height: 44)
            .disabled(isSendingImage)
            .accessibilityLabel(isSendingImage ? "Sending image" : "Add image")
            .onChange(of: photo) {
                guard let picked = photo else { return }
                photo = nil // so the same one can be picked again
                onPickPhoto(picked)
            }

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
    }
}

/// An image exactly as it was sent, for using outside the app. What we draw can be
/// smaller, and doesn't move.
struct OriginalImage: Transferable {
    let data: Data
    let type: UTType

    /// `nil` if it isn't an image. Goes by the data itself, as Rust does.
    init?(_ data: Data) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            let type = CGImageSourceGetType(source).flatMap({ UTType($0 as String) })
        else { return nil }
        self.data = data
        self.type = type
    }

    /// The types that Rust gives us. Each needs its own line, as they can't be chosen while running.
    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .png, exporting: \.data).exportingCondition { $0.type == .png }
        DataRepresentation(exportedContentType: .jpeg, exporting: \.data).exportingCondition { $0.type == .jpeg }
        DataRepresentation(exportedContentType: .gif, exporting: \.data).exportingCondition { $0.type == .gif }
        DataRepresentation(exportedContentType: .webP, exporting: \.data).exportingCondition { $0.type == .webP }
    }

    func copy(to pasteboard: UIPasteboard) {
        pasteboard.setData(data, forPasteboardType: type.identifier)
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
        ChatView(channelName: "Games", messages: Message.mocks, onSend: { _ in }, onSendImage: { _ in }, onRead: {})
    }
}

#Preview("Empty chat") {
    NavigationStack {
        ChatView(channelName: "Games", messages: [], onSend: { _ in
            throw SessionError.Failed(reason: "This message is too long to send")
        }, onSendImage: { _ in }, onRead: {})
    }
}
#endif

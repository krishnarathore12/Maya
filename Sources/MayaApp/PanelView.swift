import SwiftUI
import UniformTypeIdentifiers

struct PanelView: View {
    @ObservedObject var model: AppModel
    @State private var draft = ""
    @State private var imageURL: URL?

    var body: some View {
        VStack(spacing: 0) {
            messages
            composer
        }
        .frame(width: 320, height: 520)
        .background(PanelBackground())
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .preferredColorScheme(.dark)
    }

    private var messages: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(Array(model.messages.enumerated()), id: \.element.id) { index, message in
                        if showsDayDivider(at: index) {
                            DayDivider(date: message.timestamp)
                        }
                        MessageBubble(message: message)
                            .id(message.id)
                    }
                }
                .padding(14)
                .padding(.bottom, 10)
            }
            .scrollIndicators(.hidden)
            .mask(
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0),
                        .init(color: .black, location: 0.03),
                        .init(color: .black, location: 0.95),
                        .init(color: .clear, location: 1),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .onChange(of: model.messages) {
                guard let lastID = model.messages.last?.id else { return }
                withAnimation {
                    proxy.scrollTo(lastID, anchor: .bottom)
                }
            }
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let imageURL {
                HStack(spacing: 8) {
                    AsyncImage(url: imageURL) { image in
                        image
                            .resizable()
                            .scaledToFill()
                    } placeholder: {
                        Color.white.opacity(0.08)
                    }
                    .frame(width: 48, height: 48)
                    .clipShape(RoundedRectangle(cornerRadius: 8))

                    Text(imageURL.lastPathComponent)
                        .font(.caption)
                        .lineLimit(1)

                    Spacer()

                    Button {
                        self.imageURL = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.plain)
                }
            }

            HStack(spacing: 8) {
                Button(action: chooseImage) {
                    Image(systemName: "photo")
                        .frame(width: 24, height: 28)
                }
                .buttonStyle(.plain)
                .disabled(!canCompose)

                TextField("Message Maya...", text: $draft)
                    .textFieldStyle(.plain)
                    .onSubmit(send)
                    .disabled(!canCompose)

                if case .failed = model.engineState {
                    Button("Retry") {
                        model.retryLoading()
                    }
                    .buttonStyle(.plain)
                    .font(.caption)
                } else {
                    Button(action: send) {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 13, weight: .bold))
                            .frame(width: 28, height: 28)
                            .background(Color(red: 0.42, green: 0.24, blue: 1))
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(
                        draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            && imageURL == nil
                    )
                }
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 14)
                .fill(Color(red: 0.11, green: 0.10, blue: 0.16))
                .overlay(
                    RoundedRectangle(cornerRadius: 14)
                        .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
                )
        )
        .padding(12)
    }

    private func send() {
        let text = draft
        draft = ""
        let selectedImage = imageURL
        imageURL = nil
        model.send(text, imageURL: selectedImage)
    }

    private var canCompose: Bool {
        if case .ready = model.engineState {
            return true
        }
        return false
    }

    private func showsDayDivider(at index: Int) -> Bool {
        guard index > 0 else { return true }
        return !Calendar.current.isDate(
            model.messages[index].timestamp,
            inSameDayAs: model.messages[index - 1].timestamp
        )
    }

    private func chooseImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.begin { response in
            guard response == .OK else { return }
            imageURL = panel.url
        }
    }
}

private struct MessageBubble: View {
    let message: ChatMessage

    private var isPending: Bool {
        message.author == .maya
            && message.text.isEmpty
            && message.imageURL == nil
    }

    /// A message can hold several texting-style bubbles separated by newlines,
    /// capped at 3 — any extra lines are merged into the last bubble.
    private var pills: [String] {
        let lines = message.text
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard lines.count > 3 else { return lines }
        return Array(lines.prefix(2)) + [lines.dropFirst(2).joined(separator: " ")]
    }

    var body: some View {
        VStack(alignment: message.author == .user ? .trailing : .leading, spacing: 4) {
            if isPending {
                pillRow {
                    IdleAnimationView()
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                }
            } else {
                ForEach(Array(pills.enumerated()), id: \.offset) { index, line in
                    pillRow {
                        Text(line)
                            .font(.system(size: 14))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .background(bubbleColor)
                            .clipShape(RoundedRectangle(cornerRadius: 13))
                            .overlay(alignment: .topLeading) {
                                if index == 0, let imageURL = message.imageURL {
                                    AsyncImage(url: imageURL) { image in
                                        image.resizable().scaledToFill()
                                    } placeholder: {
                                        Color.clear
                                    }
                                    .frame(width: 72, height: 52)
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                                    .offset(x: 10, y: -58)
                                }
                            }
                    }
                }

                if !pills.isEmpty {
                    Text(ChatFormat.time(message.timestamp))
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)
                }
            }
        }
    }

    @ViewBuilder
    private func pillRow<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack {
            if message.author == .user {
                Spacer(minLength: 48)
            }
            content()
            if message.author == .maya {
                Spacer(minLength: 48)
            }
        }
    }

    private var bubbleColor: Color {
        message.author == .user
            ? Color(red: 0.42, green: 0.24, blue: 1)
            : Color(red: 0.133, green: 0.114, blue: 0.2)
    }
}

struct PanelBackground: View {
    var showsDots = true

    var body: some View {
        LinearGradient(
            colors: [
                Color(red: 0.082, green: 0.074, blue: 0.122),
                Color(red: 0.051, green: 0.043, blue: 0.078),
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        .overlay { if showsDots { DotGrid() } }
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay {
            RoundedRectangle(cornerRadius: 16)
                .stroke(Color(red: 0.165, green: 0.145, blue: 0.25), lineWidth: 1)
        }
    }
}

private struct DotGrid: View {
    private let spacing: CGFloat = 22
    private let dotRadius: CGFloat = 1
    private let period: Double = 7          // seconds per breath
    private let waveLength: CGFloat = 160    // how far the ripple travels per phase

    var body: some View {
        TimelineView(.animation) { timeline in
            Canvas { context, size in
                let t = timeline.date.timeIntervalSinceReferenceDate
                let phase = t / period * 2 * .pi
                let center = CGPoint(x: size.width / 2, y: size.height / 2)

                var y = spacing / 2
                while y < size.height {
                    var x = spacing / 2
                    while x < size.width {
                        let dx = x - center.x
                        let dy = y - center.y
                        let dist = (dx * dx + dy * dy).squareRoot()
                        // radial ripple breathing outward from the center
                        let wave = sin(phase - dist / waveLength)
                        let opacity = 0.025 + 0.045 * (wave + 1) / 2
                        let scale = 0.85 + 0.35 * (wave + 1) / 2
                        let r = dotRadius * scale
                        let dot = Path(
                            ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)
                        )
                        context.fill(dot, with: .color(.white.opacity(opacity)))
                        x += spacing
                    }
                    y += spacing
                }
            }
        }
        .allowsHitTesting(false)
    }
}

private struct DayDivider: View {
    let date: Date

    var body: some View {
        Text(ChatFormat.day(date))
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .background(Color.white.opacity(0.06))
            .clipShape(Capsule())
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.vertical, 4)
    }
}

private enum ChatFormat {
    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "h:mm a"
        return formatter
    }()

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "EEEE, MMM d"
        return formatter
    }()

    static func time(_ date: Date) -> String {
        timeFormatter.string(from: date)
    }

    static func day(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "Today" }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        return dayFormatter.string(from: date)
    }
}

private struct IdleAnimationView: View {
    private static let frames = ["⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏"]
    private let timer = Timer.publish(every: 0.09, on: .main, in: .common).autoconnect()
    @State private var index = 0

    var body: some View {
        Text(Self.frames[index])
            .font(.system(size: 16, weight: .regular, design: .monospaced))
            .foregroundStyle(Color(red: 0.62, green: 0.5, blue: 1))
            .onReceive(timer) { _ in
                index = (index + 1) % Self.frames.count
            }
    }
}

struct SettingsView: View {
    var body: some View {
        Form {
            Text("Model and generation settings will appear here.")
        }
        .padding()
        .frame(width: 420, height: 180)
    }
}

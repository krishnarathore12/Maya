import AppKit
import SwiftUI

private let mayaAccent = Color(red: 0.42, green: 0.24, blue: 1)

// MARK: - Profile persistence

@MainActor
final class ProfileStore: ObservableObject {
    enum Gender: String, CaseIterable, Identifiable {
        case female = "Female"
        case male = "Male"
        case other = "Other"
        var id: String { rawValue }
    }

    @Published var name: String
    @Published var age: String
    @Published var gender: Gender?
    @Published private(set) var hasCompletedOnboarding: Bool

    private let defaults = UserDefaults.standard
    private enum Key {
        static let name = "profile.name"
        static let age = "profile.age"
        static let gender = "profile.gender"
        static let done = "profile.onboarded"
    }

    init() {
        name = defaults.string(forKey: Key.name) ?? ""
        age = defaults.string(forKey: Key.age) ?? ""
        gender = defaults.string(forKey: Key.gender).flatMap(Gender.init(rawValue:))
        hasCompletedOnboarding = defaults.bool(forKey: Key.done)
    }

    var isValid: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty
            && Int(age).map { $0 > 0 && $0 < 120 } == true
            && gender != nil
    }

    func complete() {
        defaults.set(name.trimmingCharacters(in: .whitespaces), forKey: Key.name)
        defaults.set(age, forKey: Key.age)
        defaults.set(gender?.rawValue, forKey: Key.gender)
        defaults.set(true, forKey: Key.done)
        hasCompletedOnboarding = true
    }
}

// MARK: - Root switch

struct RootView: View {
    @ObservedObject var model: AppModel
    @StateObject private var profile = ProfileStore()
    @State private var showChat = false

    var body: some View {
        ZStack {
            if profile.hasCompletedOnboarding || showChat {
                PanelView(model: model)
                    .transition(.opacity)
            } else {
                OnboardingFlow(model: model, profile: profile) {
                    profile.complete()
                    model.applyProfile(name: profile.name)
                    withAnimation(.easeInOut(duration: 0.4)) { showChat = true }
                }
                .frame(width: 320, height: 520)
                .background(PanelBackground(showsDots: false))
                .clipShape(RoundedRectangle(cornerRadius: 16))
                .preferredColorScheme(.dark)
                .transition(.opacity)
            }
        }
        .onAppear {
            if profile.hasCompletedOnboarding {
                model.applyProfile(name: profile.name)
            }
        }
    }
}

// MARK: - Flow coordinator (card -> download)

private struct OnboardingFlow: View {
    @ObservedObject var model: AppModel
    @ObservedObject var profile: ProfileStore
    var onFinished: () -> Void

    @State private var step: Step = .form
    private enum Step { case form, download }

    var body: some View {
        Group {
            switch step {
            case .form:
                OnboardingCard(profile: profile) {
                    withAnimation(.easeInOut(duration: 0.35)) { step = .download }
                }
                .transition(.move(edge: .leading).combined(with: .opacity))
            case .download:
                SetupDownloadView(model: model, onDone: onFinished)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
    }
}

// MARK: - Single-card form

private struct OnboardingCard: View {
    @ObservedObject var profile: ProfileStore
    var onContinue: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 24)

            Group {
                if let mark = NSImage(named: "MayaMark") {
                    Image(nsImage: mark)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                } else {
                    Text("✿").font(.system(size: 44))
                        .foregroundStyle(mayaAccent)
                }
            }
            .frame(width: 52, height: 52)

            Text("Welcome")
                .font(.system(size: 22, weight: .bold))
                .padding(.top, 12)
            Text("Let's set you up before we begin.")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 14) {
                field(title: "Name") {
                    TextField("Your name", text: $profile.name)
                        .textFieldStyle(.plain)
                }

                field(title: "Age") {
                    TextField("23", text: $profile.age)
                        .textFieldStyle(.plain)
                        .onChange(of: profile.age) {
                            profile.age = String(profile.age.filter(\.isNumber).prefix(3))
                        }
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Gender")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        ForEach(ProfileStore.Gender.allCases) { option in
                            genderChip(option)
                        }
                    }
                }
            }
            .padding(.top, 28)
            .padding(.horizontal, 28)

            Spacer()

            Button(action: onContinue) {
                Text("Get started")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(profile.isValid ? mayaAccent : Color.white.opacity(0.1))
                    .clipShape(RoundedRectangle(cornerRadius: 12))
            }
            .buttonStyle(.plain)
            .disabled(!profile.isValid)
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
        }
    }

    @ViewBuilder
    private func field<Content: View>(
        title: String, @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            content()
                .font(.system(size: 14))
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(Color.white.opacity(0.055))
                .clipShape(RoundedRectangle(cornerRadius: 10))
        }
    }

    private func genderChip(_ option: ProfileStore.Gender) -> some View {
        let selected = profile.gender == option
        return Button {
            profile.gender = option
        } label: {
            Text(option.rawValue)
                .font(.system(size: 13, weight: selected ? .semibold : .regular))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.vertical, 9)
                .frame(maxWidth: .infinity)
                .background(selected ? mayaAccent : Color.white.opacity(0.055))
                .clipShape(RoundedRectangle(cornerRadius: 9))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Download / setup screen (dots fill up)

private struct SetupDownloadView: View {
    @ObservedObject var model: AppModel
    var onDone: () -> Void

    @State private var progress: Double = 0
    private let timer = Timer.publish(every: 0.08, on: .main, in: .common).autoconnect()

    private let totalGB = 10.0

    var body: some View {
        VStack(spacing: 0) {
            Spacer()

            DownloadDots(progress: progress)
                .frame(height: 150)
                .padding(.horizontal, 28)

            VStack(spacing: 6) {
                if model.hasFailed {
                    Text("Download failed")
                        .font(.system(size: 15, weight: .semibold))
                    Text("Couldn't set up the model.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                } else {
                    Text("Downloading Maya…")
                        .font(.system(size: 15, weight: .semibold))
                    Text("\(String(format: "%.1f", progress * totalGB)) / \(Int(totalGB)) GB · \(Int(progress * 100))%")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.top, 28)

            Spacer()

            if model.hasFailed {
                Button {
                    progress = 0
                    model.retryLoading()
                } label: {
                    Text("Retry")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(mayaAccent)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 24)
                .padding(.bottom, 24)
            }
        }
        .onReceive(timer) { _ in advance() }
    }

    private func advance() {
        guard !model.hasFailed else { return }
        // Ease toward 90% while loading; complete to 100% once the engine is ready.
        let target = model.isReady ? 1.0 : 0.9
        progress += (target - progress) * 0.05
        if model.isReady && progress > 0.995 {
            progress = 1.0
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { onDone() }
        }
    }
}

/// A grid of dots that light up purple as `progress` advances, bottom-to-top,
/// echoing the breathing background dots.
private struct DownloadDots: View {
    var progress: Double

    private let columns = 9
    private let rows = 6

    var body: some View {
        TimelineView(.animation) { timeline in
            Canvas { context, size in
                let t = timeline.date.timeIntervalSinceReferenceDate
                let cellW = size.width / CGFloat(columns)
                let cellH = size.height / CGFloat(rows)
                let total = columns * rows
                let lit = Int((Double(total) * progress).rounded())

                for row in 0..<rows {
                    for col in 0..<columns {
                        // fill from the bottom up
                        let order = (rows - 1 - row) * columns + col
                        let isLit = order < lit
                        let x = (CGFloat(col) + 0.5) * cellW
                        let y = (CGFloat(row) + 0.5) * cellH

                        let pulse = sin(t * 2.2 + Double(order) * 0.35)
                        let r: CGFloat = isLit ? 2.6 + 0.8 * CGFloat((pulse + 1) / 2) : 1.6
                        let rect = CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)
                        let shading: GraphicsContext.Shading = isLit
                            ? .color(mayaAccent.opacity(0.55 + 0.45 * (pulse + 1) / 2))
                            : .color(.white.opacity(0.08))
                        context.fill(Path(ellipseIn: rect), with: shading)
                    }
                }
            }
        }
    }
}

import SwiftUI

enum SyncProgress: Equatable {
    case syncing
    case completed(sent: Int, received: Int, at: Date)

    var isActive: Bool {
        self == .syncing
    }
}

extension View {
    func syncProgressBanner(_ title: LocalizedStringKey, progress: SyncProgress?) -> some View {
        modifier(SyncProgressBanner(title: title, progress: progress))
    }
}

private struct SyncProgressBanner: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dismissedCompletion: Date?

    let title: LocalizedStringKey
    let progress: SyncProgress?

    private static let completionDuration: TimeInterval = 2.5

    private var completionDate: Date? {
        if case let .completed(_, _, date) = progress { return date }
        return nil
    }

    private var visibleProgress: SyncProgress? {
        if let date = completionDate,
           dismissedCompletion == date || Date.now.timeIntervalSince(date) >= Self.completionDuration {
            return nil
        }
        return progress
    }

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            ZStack {
                if let progress = visibleProgress {
                    banner(for: progress)
                        .transition(
                            reduceMotion ? .opacity : .scale(scale: 0.95, anchor: .bottom).combined(with: .opacity)
                        )
                }
            }
            .animation(.easeInOut(duration: 0.22), value: visibleProgress)
            .allowsHitTesting(false)
        }
        .task(id: completionDate) {
            guard let date = completionDate else { return }
            let remaining = Self.completionDuration - Date.now.timeIntervalSince(date)
            if remaining > 0 {
                try? await Task.sleep(for: .seconds(remaining))
            }
            if !Task.isCancelled {
                dismissedCompletion = date
            }
        }
    }

    private func banner(for progress: SyncProgress) -> some View {
        HStack(spacing: 10) {
            switch progress {
            case .syncing:
                ProgressView()
                    .tint(.accentColor)
                    .accessibilityHidden(true)

                Text(title)
                    .font(.subheadline.weight(.semibold))
            case .completed(let sent, let received, _):
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(Color.accentColor)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    Text("同步完成")
                        .font(.subheadline.weight(.semibold))
                    Text(sent == 0 && received == 0 ? "已是最新状态" : "提交 \(sent) 条，收到 \(received) 条")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
        .overlay {
            RoundedRectangle(cornerRadius: 18).strokeBorder(.primary.opacity(0.10))
        }
        .shadow(color: .black.opacity(0.16), radius: 14, y: 5)
        .accessibilityElement(children: .combine)
        .padding(.horizontal, 16)
        .padding(.bottom, 16)
    }
}

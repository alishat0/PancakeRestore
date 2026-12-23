import SwiftUI

struct ProgressCard: View {
    var progress: CoreProgress
    var bytesPerSecond: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(progress.label)
                Spacer()
                if transferring {
                    Text(progress.percentText ?? "")
                        .font(.title3.monospacedDigit().weight(.semibold))
                        .contentTransition(.numericText())
                } else {
                    ProgressView().controlSize(.small)
                }
            }

            if transferring {
                ProgressView(value: progress.fraction ?? 0)
                    .progressViewStyle(.linear)
                    .animation(.easeOut(duration: 0.25), value: progress.fraction)
            }

            if let details {
                HStack {
                    Text(details.size)
                    Spacer()
                    Text(details.speed)
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }

    private var transferring: Bool {
        progress.phase == "downloading" || progress.phase == "downloadingComponents"
    }

    private var details: (size: String, speed: String)? {
        guard transferring else { return nil }
        guard progress.total > 1 else { return ("Waiting for Apple…", "") }

        let done = ByteCountFormatter.string(fromByteCount: progress.done, countStyle: .file)
        let total = ByteCountFormatter.string(fromByteCount: progress.total, countStyle: .file)
        let size = progress.isApproximate ? "\(done) of about \(total)" : "\(done) of \(total)"

        guard bytesPerSecond >= 1000 else { return (size, "") }
        let speed = ByteCountFormatter.string(fromByteCount: Int64(bytesPerSecond), countStyle: .file) + "/s"
        let remaining = Double(max(0, progress.total - progress.done)) / bytesPerSecond
        guard remaining >= 1, remaining < 86_400 else { return (size, speed) }
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = remaining >= 3600 ? [.hour, .minute] : [.minute, .second]
        formatter.unitsStyle = .abbreviated
        let left = formatter.string(from: remaining) ?? ""
        return (size, progress.isApproximate ? "\(speed) · about \(left) left" : "\(speed) · \(left) left")
    }
}

@MainActor
final class ProgressPoller {
    private var task: Task<Void, Never>?

    func start(_ operation: StoreCore.Operation, update: @escaping @MainActor (CoreProgress, Double) -> Void) {
        stop()
        task = Task {
            var speed: Double = 0
            var lastBytes: Int64 = 0
            var lastTime = Date()
            var lastPhase = ""
            while !Task.isCancelled {
                let current = operation.progress
                let now = Date()
                if current.phase != lastPhase {
                    lastPhase = current.phase
                    lastBytes = current.done
                    lastTime = now
                    speed = 0
                }
                let elapsed = now.timeIntervalSince(lastTime)
                if elapsed >= 1 {
                    let sample = Double(max(0, current.done - lastBytes)) / elapsed
                    speed = speed == 0 ? sample : speed * 0.7 + sample * 0.3
                    lastBytes = current.done
                    lastTime = now
                }
                update(current, speed)
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }
}

@MainActor
final class LiveProgress: ObservableObject {
    @Published private(set) var progress = CoreProgress(phase: "idle", done: 0, total: 0)
    @Published private(set) var bytesPerSecond: Double = 0

    func update(_ progress: CoreProgress, _ speed: Double) {
        if progress != self.progress { self.progress = progress }
        if speed != bytesPerSecond { bytesPerSecond = speed }
    }

    func reset(_ phase: String) {
        update(CoreProgress(phase: phase, done: 0, total: 0), 0)
    }
}

struct LiveProgressCard: View {
    @ObservedObject var live: LiveProgress

    var body: some View {
        ProgressCard(progress: live.progress, bytesPerSecond: live.bytesPerSecond)
    }
}

struct LivePercent: View {
    @ObservedObject var live: LiveProgress

    var body: some View {
        Text(live.progress.percentText ?? "…")
    }
}

struct LivePhaseNote: View {
    @ObservedObject var live: LiveProgress
    var phase: String
    var text: String

    var body: some View {
        if live.progress.phase == phase {
            Text(text)
        }
    }
}

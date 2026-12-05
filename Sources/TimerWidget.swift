import SwiftUI
import AppKit
import UserNotifications

@MainActor
final class TimerStore: ObservableObject {
    @Published var totalSeconds: Double = 25 * 60
    @Published var remaining: Double = 25 * 60
    @Published var running = false
    @Published var finished = false
    /// Label dari luar (deskctl timer / audit start); nil = tidak ditampilkan.
    @Published var label: String?

    var endDate: Date?
    var ticker: Timer?
    var askedNotif = false

    var progress: Double { totalSeconds > 0 ? max(0, min(1, remaining / totalSeconds)) : 0 }
    var minutesSetting: Int { Int((totalSeconds / 60).rounded()) }

    func set(seconds: Double) {
        pause()
        totalSeconds = seconds
        remaining = seconds
        finished = false
        DebugLog.write("timer set \(seconds)s")
    }

    /// Dipakai tombol manual: label dari luar dihapus karena tidak relevan lagi.
    func setMinutes(_ m: Int) {
        label = nil
        set(seconds: Double(max(1, min(180, m))) * 60)
    }

    func start() {
        guard !running else { return }
        if remaining <= 0 { remaining = totalSeconds }
        requestNotificationPermissionOnce()
        finished = false
        running = true
        endDate = Date().addingTimeInterval(remaining)
        ticker?.invalidate()
        ticker = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        DebugLog.write("timer start remaining=\(remaining)")
    }

    func pause() {
        guard running else { return }
        tick()
        running = false
        ticker?.invalidate(); ticker = nil
        endDate = nil
        DebugLog.write("timer pause remaining=\(remaining)")
    }

    func reset() {
        running = false
        ticker?.invalidate(); ticker = nil
        endDate = nil
        remaining = totalSeconds
        finished = false
        label = nil
        DebugLog.write("timer reset")
    }

    func tick() {
        guard let endDate else { return }
        remaining = max(0, endDate.timeIntervalSinceNow)
        if remaining <= 0 { complete() }
    }

    func complete() {
        running = false
        finished = true
        ticker?.invalidate(); ticker = nil
        endDate = nil
        NSSound(named: NSSound.Name("Glass"))?.play()
        let content = UNMutableNotificationContent()
        content.title = "Waktu habis! ⏰"
        let m = totalSeconds >= 60 ? "\(minutesSetting) menit" : "\(Int(totalSeconds)) detik"
        content.body = "Timer \(m) sudah selesai ✦ Saatnya istirahat sebentar 💗"
        content.sound = nil
        let req = UNNotificationRequest(identifier: "desk-widgets-timer-\(Date().timeIntervalSince1970)",
                                        content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req) { err in
            DebugLog.write("notification add error=\(String(describing: err))")
        }
        DebugLog.write("timer finished (sound Glass played)")
    }

    func requestNotificationPermissionOnce() {
        guard !askedNotif else { return }
        askedNotif = true
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { ok, err in
            DebugLog.write("notification auth granted=\(ok) err=\(String(describing: err))")
        }
    }
}

struct TimerWidget: View {
    @Environment(\.palette) private var p
    @ObservedObject var store: TimerStore
    @Environment(\.profile) var profile

    var timeText: String {
        let s = Int(store.remaining.rounded(.up))
        return String(format: "%02d:%02d", s / 60, s % 60)
    }

    var body: some View {
        if p.isComic { comicBody } else { classicBody }
    }

    var classicBody: some View {
        WidgetCard(emoji: p.timerEmoji, title: "Timer", accent: p.mint) {
            VStack(spacing: store.label == nil ? 10 : 7) {
                ZStack {
                    Circle().stroke(p.soft, lineWidth: 12)
                    Circle()
                        .trim(from: 0, to: store.progress)
                        .stroke(
                            AngularGradient(colors: p.ringColors,
                                            center: .center),
                            style: StrokeStyle(lineWidth: 12, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(Motion.anim(.linear(duration: 0.25)), value: store.progress)
                    VStack(spacing: 0) {
                        Text(timeText)
                            .font(Theme.font(26, .bold))
                            .monospacedDigit()
                            .foregroundStyle(p.ink)
                            .contentTransition(.numericText(countsDown: true))
                            .animation(Motion.anim(Motion.value), value: timeText)
                        Text(store.finished ? "selesai! 🎉" : (store.running ? profile.timerFocusWord : "siap?"))
                            .font(Theme.font(11, .semibold))
                            .foregroundStyle(p.accent)
                            .contentTransition(.opacity)
                            .animation(Motion.anim(Motion.value), value: store.running)
                            .animation(Motion.anim(Motion.value), value: store.finished)
                    }
                }
                .frame(width: 118, height: 118)

                if let label = store.label {
                    Text(label)
                        .font(Theme.font(11, .semibold))
                        .foregroundStyle(p.inkSoft)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .padding(.horizontal, 4)
                        .help(label)
                }

                HStack(spacing: 6) {
                    ForEach(profile.timerPresets, id: \.self) { m in
                        Button("\(m) mnt") { store.setMinutes(m) }
                            .buttonStyle(PillButtonStyle(fill: p.chipFill,
                                                         selected: store.minutesSetting == m && store.totalSeconds >= 60))
                    }
                }

                HStack(spacing: 8) {
                    roundButton("minus") { store.setMinutes(store.minutesSetting - 1) }
                    Text("\(store.minutesSetting) menit")
                        .font(Theme.font(12, .semibold))
                        .foregroundStyle(p.ink)
                        .frame(minWidth: 62)
                    roundButton("plus") { store.setMinutes(store.minutesSetting + 1) }
                }

                HStack(spacing: 8) {
                    Button(store.running ? "Jeda" : "Mulai") {
                        store.running ? store.pause() : store.start()
                    }
                    .buttonStyle(PillButtonStyle(fill: p.soft, selected: true))
                    Button("Reset") { store.reset() }
                        .buttonStyle(PillButtonStyle(fill: p.mint))
                }
            }
            .frame(maxWidth: .infinity)
        }
    }

    func roundButton(_ sym: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: sym)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(p.ink)
                .frame(width: 22, height: 22)
                .background(Circle().fill(p.soft))
        }
        .buttonStyle(.plain)
        .hoverRow(p.accentSoft.opacity(0.45), radius: 11)
    }
}

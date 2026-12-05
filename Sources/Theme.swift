import SwiftUI
import AppKit

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: alpha)
    }
}

enum Theme {
    static let pink = Color(hex: 0xFF8FB8)
    static let pinkSoft = Color(hex: 0xFFB3C7)
    static let lavender = Color(hex: 0xD4C4FF)
    static let lavenderSoft = Color(hex: 0xEADCFF)
    static let cream = Color(hex: 0xFFF1E0)
    static let yellow = Color(hex: 0xFFE38A)
    static let mint = Color(hex: 0xC4F0C2)
    static let sky = Color(hex: 0xB8DEFF)
    static let ink = Color(hex: 0x5B4A6B)
    static let inkSoft = Color(hex: 0x5B4A6B, alpha: 0.6)

    static let cardRadius: CGFloat = 24
    /// Padding transparan di sekeliling kartu supaya bayangan tidak terpotong.
    static let shadowPad: CGFloat = 14

    static func font(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .rounded)
    }

    static let idLocale = Locale(identifier: "id_ID")
}

// MARK: - Tema

enum ThemeKind: String, CaseIterable {
    case pastel, anime, comic
    var menuTitle: String {
        switch self {
        case .pastel: return "Pastel ☁️"
        case .anime: return "Anime 🌸"
        case .comic: return "Komik 💥"
        }
    }
    /// Wallpaper per tema dari config.json `theme.wallpaperDir` (opsional); nil = wallpaper tidak diganti.
    var wallpaper: URL? {
        guard let dir = AppConfig.shared.value.wallpaperDir else { return nil }
        let base = URL(fileURLWithPath: dir, isDirectory: true)
        switch self {
        case .pastel: return base.appendingPathComponent("pastel-cute.png")
        case .anime: return base.appendingPathComponent("anime-dusk-wallpaper.png")
        case .comic: return base.appendingPathComponent("comic-wallpaper.png")
        }
    }
    var palette: Palette {
        switch self {
        case .pastel: return .pastel
        case .anime: return .anime
        case .comic: return .comic
        }
    }
}

/// Semua warna & hiasan yang dibaca widget. Pastel = gaya awal (tidak berubah).
struct Palette {
    var isAnime = false
    var isComic = false
    var accent, accentSoft, soft, line, chipFill, notesFill, rowFill, yellow, mint: Color
    var ink, inkSoft, now, dotRing: Color
    var cardFill, cardFillHover, cardStroke, shadow: Color
    var ringColors: [Color]
    var herdrIconGradient: [Color]
    var sparkle: Color?            // nil = pakai aksen per widget
    var calendarEmoji, timerEmoji, timelineEmoji, notesEmoji, decoEmoji, emptyEmoji: String

    static let pastel = Palette(
        accent: Theme.pink, accentSoft: Theme.pinkSoft, soft: Theme.lavenderSoft, line: Theme.lavender,
        chipFill: Theme.cream, notesFill: Theme.cream.opacity(0.85), rowFill: Theme.lavenderSoft.opacity(0.45),
        yellow: Theme.yellow, mint: Theme.mint,
        ink: Theme.ink, inkSoft: Theme.inkSoft, now: Theme.pink, dotRing: .white,
        cardFill: Color.white.opacity(0.8), cardFillHover: Color.white.opacity(0.92),
        cardStroke: Color.white.opacity(0.9), shadow: Theme.ink.opacity(0.14),
        ringColors: [Theme.pinkSoft, Theme.pink, Theme.lavender, Theme.pinkSoft],
        herdrIconGradient: [Theme.lavender, Theme.pinkSoft],
        sparkle: nil,
        calendarEmoji: "📅", timerEmoji: "⏱️", timelineEmoji: "🕐", notesEmoji: "📝",
        decoEmoji: "☁️", emptyEmoji: "☁️")

    static let anime = Palette(
        isAnime: true,
        accent: Color(hex: 0xFF8FB8), accentSoft: Color(hex: 0xFFB7D0),
        soft: Color.white.opacity(0.13), line: Color(hex: 0xCDB8E6, alpha: 0.4),
        chipFill: Color.white.opacity(0.12), notesFill: Color(hex: 0x4A3B7A, alpha: 0.55),
        rowFill: Color.white.opacity(0.08),
        yellow: Color(hex: 0xFFD27A), mint: Color(hex: 0x6FD3B8, alpha: 0.35),
        ink: Color(hex: 0xFDEBF3), inkSoft: Color(hex: 0xCDB8E6), now: Color(hex: 0xFFD27A),
        dotRing: Color(hex: 0x241B45),
        cardFill: Color(hex: 0x241B45, alpha: 0.72), cardFillHover: Color(hex: 0x2E2357, alpha: 0.82),
        cardStroke: Color(hex: 0xFFB7D0, alpha: 0.35), shadow: Color.black.opacity(0.35),
        ringColors: [Color(hex: 0xFFB7D0), Color(hex: 0xFF8FB8), Color(hex: 0xFF9C8A), Color(hex: 0xFFB7D0)],
        herdrIconGradient: [Color(hex: 0x4A2C86), Color(hex: 0xB9508F)],
        sparkle: Color(hex: 0xFFD27A),
        calendarEmoji: "🌸", timerEmoji: "🌙", timelineEmoji: "⛩️", notesEmoji: "📝",
        decoEmoji: "🌸", emptyEmoji: "🌙")

    /// Tema Komik memakai tampilan sendiri (ComicWidgets.swift); palet ini hanya cadangan.
    static let comic: Palette = {
        var c = Palette.pastel
        c.isComic = true
        c.accent = Comic.red; c.accentSoft = Comic.yellow; c.ink = Comic.ink; c.inkSoft = Comic.ink.opacity(0.7)
        c.now = Comic.red; c.cardFill = Comic.paper; c.cardStroke = Comic.ink; c.shadow = Comic.ink
        return c
    }()
}

private struct PaletteKey: EnvironmentKey { static let defaultValue = Palette.pastel }
extension EnvironmentValues {
    var palette: Palette {
        get { self[PaletteKey.self] }
        set { self[PaletteKey.self] = newValue }
    }
}

@MainActor
final class ThemeManager: ObservableObject {
    static let shared = ThemeManager()
    @Published private(set) var kind: ThemeKind
    var palette: Palette { kind.palette }

    private init() {
        // config.json theme.name (dibagi dengan web UI / deskctl) menang; lalu pilihan terakhir di UserDefaults.
        kind = ThemeKind(rawValue: AppConfig.shared.value.themeName ?? "")
            ?? ThemeKind(rawValue: UserDefaults.standard.string(forKey: "theme") ?? "") ?? .pastel
    }

    /// Ganti tema widget; `setWallpaper` = ganti juga wallpaper di semua layar.
    func apply(_ k: ThemeKind, setWallpaper: Bool) {
        kind = k
        UserDefaults.standard.set(k.rawValue, forKey: "theme")
        if AppConfig.shared.value.themeName != k.rawValue, !AppConfig.shared.readOnly {
            AppConfig.shared.update { obj in
                var t = obj["theme"] as? [String: Any] ?? [:]
                t["name"] = k.rawValue
                obj["theme"] = t
            }
        }
        if setWallpaper, let wp = k.wallpaper, !FileManager.default.fileExists(atPath: wp.path) {
            DebugLog.write("wallpaper file missing, not changed: \(wp.path)")
        } else if setWallpaper, let wp = k.wallpaper {
            for screen in NSScreen.screens {
                do {
                    try NSWorkspace.shared.setDesktopImageURL(wp, for: screen, options: [:])
                } catch {
                    DebugLog.write("wallpaper error \(error)")
                }
            }
        }
        DebugLog.write("theme=\(k.rawValue) wallpaper=\(setWallpaper)")
    }
}

/// Menyuntikkan palet aktif ke widget; berubah langsung saat tema diganti. Di jendela widget juga memberi
/// animasi muncul (fade + scale), efek terangkat saat digeser, dan muncul-ulang halus saat tema berganti.
struct ThemedRoot<Content: View>: View {
    @ObservedObject var tm = ThemeManager.shared
    @StateObject private var motion = WidgetMotion()
    let content: Content
    var body: some View {
        content.environment(\.palette, tm.palette)
            .modifier(WidgetMotionEffect(motion: motion))
            .onChange(of: tm.kind) { if motion.attached { motion.replayAppear() } }
    }
}

/// Blur di belakang jendela (wallpaper), dipakai di tema Anime.
struct BehindBlur: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.blendingMode = .behindWindow
        v.material = .hudWindow
        v.state = .active
        v.appearance = NSAppearance(named: .darkAqua)
        return v
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

struct CardBackground: View {
    @Environment(\.palette) private var p
    var hover = false
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
        ZStack {
            if p.isAnime { BehindBlur().clipShape(shape) }
            shape.fill(hover ? p.cardFillHover : p.cardFill)
        }
    }
}

/// Kartu dengan header (judul + emoji) yang menjadi pegangan drag; area kosong kartu juga bisa digeser.
struct WidgetCard<Content: View>: View {
    @Environment(\.palette) private var p
    @Environment(\.widgetLifted) private var lifted
    @State private var hover = false
    let emoji: String
    let title: String
    var accent: Color = Theme.pink
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text(emoji).font(.system(size: 15))
                Text(title)
                    .font(Theme.font(15, .bold))
                    .foregroundStyle(p.ink)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                Text("✦")
                    .font(Theme.font(12, .bold))
                    .foregroundStyle((p.sparkle ?? accent).opacity(0.8))
            }
            .padding(.horizontal, 2)
            .frame(height: 22)
            // Harus overlay: sebagai background, klik ditangkap teks/contentShape SwiftUI dan tidak pernah sampai
            // ke view AppKit, sehingga widget tidak bisa digeser.
            .overlay(DragHandle())

            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(16)
        .background(CardBackground().overlay(DragHandle()))   // area kosong kartu (di belakang isi)
        .overlay(
            RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
                .strokeBorder(hover || lifted ? p.accentSoft.opacity(p.isAnime ? 0.7 : 1) : p.cardStroke,
                              lineWidth: p.isAnime ? 1 : 1.5)
                .allowsHitTesting(false)
        )
        .shadow(color: p.shadow.opacity(lifted ? 1.5 : 1), radius: lifted ? 12 : 9, x: 0, y: lifted ? 6 : 4)
        .trackHover($hover)
        .padding(Theme.shadowPad)
    }
}

/// Tombol kapsul kecil.
struct PillButtonStyle: ButtonStyle {
    var fill: Color = Theme.lavenderSoft
    var selected: Bool = false
    func makeBody(configuration: Configuration) -> some View {
        PillLabel(label: configuration.label, fill: fill, selected: selected, pressed: configuration.isPressed)
    }
}

private struct PillLabel<L: View>: View {
    @Environment(\.palette) private var p
    let label: L
    let fill: Color
    let selected: Bool
    let pressed: Bool
    @State private var hover = false
    var body: some View {
        label
            .font(Theme.font(12, .semibold))
            .foregroundStyle(selected ? Color.white : p.ink)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Capsule().fill(selected ? p.accent : fill))
            .brightness(hover && !pressed ? (p.isAnime ? 0.08 : -0.04) : 0)
            .opacity(pressed ? 0.7 : 1)
            .scaleEffect(pressed ? 0.96 : (hover ? 1.04 : 1))
            .animation(Motion.anim(Motion.hover), value: pressed)
            .trackHover($hover)
    }
}

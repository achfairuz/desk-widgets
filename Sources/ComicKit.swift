import SwiftUI

/// Elemen visual tema Komik (pop-art): panel ber-outline tebal, bayangan keras, halftone, stiker.
enum Comic {
    static let yellow = Color(hex: 0xFFE14D)
    static let red = Color(hex: 0xE8282B)
    static let blue = Color(hex: 0x1E88E5)
    static let cyan = Color(hex: 0x34C6F4)
    static let ink = Color(hex: 0x111111)
    static let paper = Color(hex: 0xFFFDF4)
    static let line: CGFloat = 3.5

    static func title(_ s: CGFloat) -> Font { .custom("AvenirNextCondensed-HeavyItalic", size: s) }
    static func bold(_ s: CGFloat) -> Font { .custom("AvenirNextCondensed-DemiBold", size: s) }
    static func hand(_ s: CGFloat) -> Font { .custom("ChalkboardSE-Regular", size: s) }
    static func handBold(_ s: CGFloat) -> Font { .custom("ChalkboardSE-Bold", size: s) }
}

/// Titik halftone (Ben-Day) yang membesar ke kanan bawah.
struct Halftone: View {
    var color: Color = Comic.ink
    var opacity: Double = 0.07
    var spacing: CGFloat = 7
    var body: some View {
        Canvas { ctx, size in
            var y: CGFloat = 0
            var row = 0
            while y < size.height + spacing {
                var x: CGFloat = row % 2 == 0 ? 0 : spacing / 2
                while x < size.width + spacing {
                    let t = (x / max(size.width, 1) + y / max(size.height, 1)) / 2
                    let r = spacing * (0.08 + 0.17 * t)
                    ctx.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)),
                             with: .color(color.opacity(opacity)))
                    x += spacing
                }
                y += spacing * 0.87
                row += 1
            }
        }
        .allowsHitTesting(false)
    }
}

/// Kotak caption kuning ber-outline, huruf kapital tebal miring.
struct CaptionBox: View {
    let text: String
    var color: Color = Comic.yellow
    var size: CGFloat = 16
    var tilt: Double = -1.5
    var body: some View {
        Text(text.uppercased())
            .font(Comic.title(size))
            .foregroundStyle(Comic.ink)
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.horizontal, 8)
            .padding(.vertical, 1)
            .background(Rectangle().fill(color))
            .overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: 2.5))
            .background(Rectangle().fill(Comic.ink).offset(x: 3, y: 3))
            .rotationEffect(.degrees(tilt))
            .overlay(DragHandle())
    }
}

/// Panel komik: kertas + halftone, outline hitam tebal, bayangan keras, sedikit miring.
struct ComicPanel<Content: View>: View {
    let caption: String
    var captionColor: Color = Comic.yellow
    var fill: Color = Comic.paper
    var tilt: Double = 0
    var trailing: String? = nil
    /// Kontrol kecil di baris caption (sebelum teks trailing), mis. navigasi tanggal.
    var accessory: AnyView? = nil
    @ViewBuilder var content: () -> Content
    @Environment(\.widgetLifted) private var lifted

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center) {
                CaptionBox(text: caption, color: captionColor)
                Spacer(minLength: 4)
                if let accessory { accessory }
                if let trailing {
                    Text(trailing.uppercased())
                        .font(Comic.title(13))
                        .foregroundStyle(Comic.ink.opacity(0.75))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
            }
            .padding(.top, -2)
            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(ZStack { shape.fill(fill); Halftone().clipShape(shape) }.overlay(DragHandle()))   // area kosong panel
        .overlay(shape.strokeBorder(Comic.ink, lineWidth: Comic.line).allowsHitTesting(false))
        .background(shape.fill(Comic.ink).offset(x: lifted ? 9 : 6, y: lifted ? 9 : 6))
        .rotationEffect(.degrees(tilt))
        .padding(Theme.shadowPad)
    }
}

/// Tombol stiker: kotak warna, outline hitam, bayangan keras yang "ditekan".
struct StickerButtonStyle: ButtonStyle {
    var fill: Color = .white
    var text: Color = Comic.ink
    var size: CGFloat = 16
    var tilt: Double = -2
    func makeBody(configuration: Configuration) -> some View {
        StickerLabel(label: configuration.label, pressed: configuration.isPressed, fill: fill, text: text, size: size, tilt: tilt)
    }
}

private struct StickerLabel<L: View>: View {
    let label: L
    let pressed: Bool
    let fill: Color
    let text: Color
    let size: CGFloat
    let tilt: Double
    @State private var hover = false
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 4, style: .continuous)
        // Hover: stiker sedikit "terangkat" (bayangan keras memanjang); ditekan: menempel.
        let lift: CGFloat = pressed ? 0 : (hover ? 4.5 : 3)
        return label
            .font(Comic.title(size))
            .foregroundStyle(text)
            .padding(.horizontal, 9)
            .padding(.vertical, 2)
            .background(shape.fill(fill))
            .overlay(shape.strokeBorder(Comic.ink, lineWidth: 2.5))
            .background(shape.fill(Comic.ink).offset(x: lift, y: lift))
            .offset(x: 3 - lift, y: 3 - lift)
            .rotationEffect(.degrees(tilt))
            .animation(Motion.anim(.easeOut(duration: 0.1)), value: pressed)
            .trackHover($hover)
    }
}

/// Ledakan bergerigi (starburst) dengan sedikit ketidakteraturan.
struct Starburst: Shape {
    var points = 16
    var inner: CGFloat = 0.78
    func path(in r: CGRect) -> Path {
        let c = CGPoint(x: r.midX, y: r.midY)
        let n = points * 2
        var p = Path()
        for i in 0..<n {
            let a = Double(i) / Double(n) * 2 * .pi - .pi / 2
            let jitter = 1 + 0.07 * sin(Double(i) * 2.3) - 0.07
            let k = (i % 2 == 0 ? 1 : inner) * jitter
            let pt = CGPoint(x: c.x + cos(a) * r.width / 2 * k, y: c.y + sin(a) * r.height / 2 * k)
            if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
        }
        p.closeSubpath()
        return p
    }
}

/// Balon kata dengan ekor di bawah.
struct SpeechBubble: Shape {
    var radius: CGFloat = 36
    var tailHeight: CGFloat = 30
    var tailX: CGFloat = 0.16
    func path(in r: CGRect) -> Path {
        let body = CGRect(x: r.minX, y: r.minY, width: r.width, height: r.height - tailHeight)
        let bubble = Path(roundedRect: body, cornerRadius: min(radius, body.height / 2), style: .continuous)
        let bx = body.minX + body.width * tailX
        var tail = Path()
        tail.move(to: CGPoint(x: bx, y: body.maxY - 6))
        tail.addQuadCurve(to: CGPoint(x: bx - tailHeight * 0.9, y: r.maxY),
                          control: CGPoint(x: bx - tailHeight * 0.1, y: body.maxY + tailHeight * 0.5))
        tail.addQuadCurve(to: CGPoint(x: bx + tailHeight * 1.2, y: body.maxY - 6),
                          control: CGPoint(x: bx + tailHeight * 0.2, y: body.maxY + tailHeight * 0.3))
        tail.closeSubpath()
        return bubble.union(tail)
    }
}

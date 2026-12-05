import SwiftUI

// MARK: - Target/KPI (kpi.json)
//
// AppPaths.support/kpi.json: {"items": [{"id": "1", "label": "Leads", "target": 1000, "current": 640, "unit": "leads"}]}
// Diedit langsung di widget (klik baris) atau lewat `deskctl kpi …`.

struct KPIItem: Identifiable, Equatable {
    var id: String
    var label: String
    var target: Double
    var current: Double
    var unit: String

    /// Capaian / target (0 kalau target belum diisi).
    var fraction: Double { target > 0 ? current / target : 0 }
    var done: Bool { target > 0 && current >= target }
    var percentText: String { target > 0 ? "\(Int((fraction * 100).rounded()))%" : "–" }

    static func parse(_ obj: [String: Any]) -> [KPIItem] {
        ((obj["items"] as? [[String: Any]]) ?? []).enumerated().compactMap { i, d in
            guard let l = DataFile.str(d["label"])?.trimmingCharacters(in: .whitespacesAndNewlines), !l.isEmpty else { return nil }
            return KPIItem(id: DataFile.str(d["id"]) ?? "\(i + 1)", label: l,
                           target: number(d["target"]) ?? 0, current: number(d["current"]) ?? 0,
                           unit: DataFile.str(d["unit"]) ?? "")
        }
    }

    static func number(_ v: Any?) -> Double? {
        if let n = v as? NSNumber { return n.doubleValue }
        if let s = v as? String { return parseNumber(s) }
        return nil
    }

    /// Angka ketikan pengguna: "1.000" / "1.000,5" (Indonesia), "1000.5", "1,5", "12rb"/"1,2jt" → Double.
    static func parseNumber(_ raw: String) -> Double? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().replacingOccurrences(of: " ", with: "")
        var mult = 1.0
        for (suffix, m) in [("jt", 1_000_000.0), ("juta", 1_000_000.0), ("rb", 1_000.0), ("ribu", 1_000.0), ("k", 1_000.0)] where s.hasSuffix(suffix) {
            s = String(s.dropLast(suffix.count)); mult = m; break
        }
        guard !s.isEmpty else { return nil }
        let dots = s.filter { $0 == "." }.count, commas = s.filter { $0 == "," }.count
        if commas > 0 && dots > 0 {
            // Pemisah terakhir = desimal.
            if s.lastIndex(of: ",")! > s.lastIndex(of: ".")! {
                s = s.replacingOccurrences(of: ".", with: "").replacingOccurrences(of: ",", with: ".")
            } else {
                s = s.replacingOccurrences(of: ",", with: "")
            }
        } else if commas == 1 {
            s = s.replacingOccurrences(of: ",", with: ".")
        } else if commas > 1 {
            s = s.replacingOccurrences(of: ",", with: "")
        } else if dots > 0 {
            // "1.000" / "1.000.000" = ribuan; "1.5" = desimal.
            let groups = s.split(separator: ".", omittingEmptySubsequences: false)
            if dots > 1 || (groups.count == 2 && groups[1].count == 3 && groups[0].count <= 3 && groups[0] != "0") {
                s = s.replacingOccurrences(of: ".", with: "")
            }
        }
        guard let v = Double(s), v.isFinite else { return nil }
        return v * mult
    }

    static let fmt: NumberFormatter = {
        let f = NumberFormatter()
        f.locale = Theme.idLocale; f.numberStyle = .decimal; f.maximumFractionDigits = 2
        return f
    }()

    static func text(_ v: Double) -> String { fmt.string(from: NSNumber(value: v)) ?? "\(v)" }
}

@MainActor
final class KPIStore: JSONWatchStore {
    static let fileURL = DataFile.url("kpi.json")
    @Published var items: [KPIItem] = []

    init(watch: Bool = true) { super.init(url: Self.fileURL, watch: watch) }

    override func parse(_ obj: [String: Any]) {
        let l = KPIItem.parse(obj)
        if l != items { items = l }
    }

    private static func json(_ v: Double) -> Any { v == v.rounded() && abs(v) < 1e15 ? Int(v) as Any : v as Any }

    /// Simpan satu KPI (id nil = baru).
    func save(id: String?, label: String, target: Double, current: Double, unit: String) {
        let l = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !l.isEmpty else { return }
        mutate { obj in
            var list = obj["items"] as? [[String: Any]] ?? []
            let fields: [String: Any] = ["label": l, "target": Self.json(target), "current": Self.json(current),
                                         "unit": unit.trimmingCharacters(in: .whitespacesAndNewlines)]
            if let id, let i = list.indices.first(where: { (DataFile.str(list[$0]["id"]) ?? "\($0 + 1)") == id }) {
                list[i].merge(fields) { _, new in new }
                if list[i]["id"] == nil { list[i]["id"] = id }
            } else {
                var d = fields
                d["id"] = DataFile.nextID(list)
                list.append(d)
            }
            obj["items"] = list
        }
    }

    func remove(_ id: String) {
        mutate { obj in
            let list = obj["items"] as? [[String: Any]] ?? []
            obj["items"] = list.enumerated().filter { (DataFile.str($0.element["id"]) ?? "\($0.offset + 1)") != id }.map(\.element)
        }
    }
}

struct KPIWidget: View {
    @Environment(\.palette) private var p
    @ObservedObject var store: KPIStore
    /// Id yang sedang diedit; "" = KPI baru; nil = tidak ada.
    @State private var editing: String?
    @State private var fLabel = ""
    @State private var fCurrent = ""
    @State private var fTarget = ""
    @State private var fUnit = ""

    private var reached: Int { store.items.filter(\.done).count }

    var body: some View {
        KitCard(emoji: "🎯", title: "Target/KPI", captionColor: Comic.red, tilt: -0.4,
                trailing: store.items.isEmpty ? nil : "\(reached)/\(store.items.count) tercapai") {
            VStack(alignment: .leading, spacing: 7) {
                if store.items.isEmpty && editing == nil {
                    KitEmpty(title: "Belum ada target", hint: "Tambah angka target dan capaiannya")
                } else {
                    ScrollView(.vertical) {
                        VStack(spacing: p.isComic ? 6 : 5) {
                            ForEach(store.items) { it in
                                if editing == it.id { form(it.id) } else { row(it) }
                            }
                            if editing == "" { form(nil) }
                        }
                        .padding(.bottom, 6)
                    }
                    .scrollIndicators(.never)
                }
                HStack(spacing: 6) {
                    if let e = store.error {
                        Text("⚠︎ \(e)").font(p.body(10)).foregroundStyle(p.accent).lineLimit(1)
                    } else if !p.isComic && !store.items.isEmpty {
                        Text("\(reached)/\(store.items.count) tercapai · klik baris untuk mengubah")
                            .font(Theme.font(10, .semibold)).foregroundStyle(p.inkSoft).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    if editing == nil {
                        KitButton(title: "+ Target", primary: true, help: "Tambah target baru") { startEdit(nil) }
                    }
                }
            }
        }
    }

    private func row(_ it: KPIItem) -> some View {
        Button(action: { startEdit(it) }) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(it.label).font(p.body(12, bold: true)).foregroundStyle(p.text).lineLimit(1)
                    Spacer(minLength: 4)
                    Text("\(KPIItem.text(it.current)) / \(KPIItem.text(it.target))" + (it.unit.isEmpty ? "" : " \(it.unit)"))
                        .font(p.body(10.5)).foregroundStyle(p.textSoft).monospacedDigit().lineLimit(1)
                    Text(it.percentText).font(p.label(11.5)).monospacedDigit()
                        .foregroundStyle(it.done ? (p.isComic ? Comic.blue : Color(hex: p.isAnime ? 0x8FE3A0 : 0x3E9B57)) : p.text)
                        .frame(minWidth: 38, alignment: .trailing)
                }
                KitBar(fraction: it.fraction, done: it.done)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointingHand()
        .help("Klik untuk mengubah capaian / target")
        .kitRow()
    }

    private func form(_ id: String?) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            KitField(placeholder: "Nama target, mis. Leads bulan ini", text: $fLabel, onSubmit: commit)
            HStack(spacing: 5) {
                KitField(placeholder: "Capaian", text: $fCurrent, mono: true, onSubmit: commit)
                Text("/").font(p.label(12)).foregroundStyle(p.textSoft)
                KitField(placeholder: "Target", text: $fTarget, mono: true, onSubmit: commit)
                KitField(placeholder: "Satuan", text: $fUnit, onSubmit: commit).frame(width: 70)
            }
            HStack(spacing: 6) {
                KitButton(title: "Simpan", primary: true, action: commit)
                KitButton(title: "Batal") { editing = nil }
                Spacer(minLength: 0)
                if let id {
                    KitButton(title: "Hapus", help: "Hapus target ini") { store.remove(id); editing = nil }
                }
            }
        }
        .kitRow(highlighted: true)
    }

    private func startEdit(_ it: KPIItem?) {
        fLabel = it?.label ?? ""
        fCurrent = it.map { KPIItem.text($0.current) } ?? ""
        fTarget = it.map { KPIItem.text($0.target) } ?? ""
        fUnit = it?.unit ?? ""
        editing = it?.id ?? ""
    }

    private func commit() {
        guard let e = editing, !fLabel.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        store.save(id: e.isEmpty ? nil : e, label: fLabel,
                   target: KPIItem.parseNumber(fTarget) ?? 0, current: KPIItem.parseNumber(fCurrent) ?? 0, unit: fUnit)
        editing = nil
    }
}

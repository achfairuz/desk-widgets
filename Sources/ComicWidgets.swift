import SwiftUI

// MARK: - Kalender: panel dengan grid tegas bergaris hitam; hari ini dilingkari coretan merah.
extension CalendarWidget {
    var comicBody: some View {
        ComicPanel(caption: "Kalender", tilt: 1.2) {
            VStack(spacing: 7) {
                HStack {
                    Button("◀") { monthOffset -= 1 }.buttonStyle(StickerButtonStyle(fill: Comic.cyan, size: 13, tilt: 0))
                    Spacer()
                    Text(monthTitle.uppercased())
                        .font(Comic.title(21))
                        .foregroundStyle(Comic.ink)
                        .onTapGesture(count: 2) { monthOffset = 0 }
                    Spacer()
                    Button("▶") { monthOffset += 1 }.buttonStyle(StickerButtonStyle(fill: Comic.cyan, size: 13, tilt: 0))
                }
                comicGrid
            }
        }
        .onReceive(tick) { _ in today = Date() }
    }

    private var comicGrid: some View {
        let all = cells
        let rows = all.count / 7
        let act = activity
        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(Array(weekdays.enumerated()), id: \.offset) { i, w in
                    Text(w.uppercased())
                        .font(Comic.title(11))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 18)
                        .background(i >= 5 ? Comic.red : Comic.ink)
                }
            }
            ForEach(0..<rows, id: \.self) { r in
                HStack(spacing: 0) {
                    ForEach(0..<7, id: \.self) { c in comicCell(all[r * 7 + c], weekend: c >= 5, act: act) }
                }
                .frame(maxHeight: .infinity)
            }
        }
        .overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: 2.5))
    }

    private func comicCell(_ day: Int?, weekend: Bool, act: Set<Date>) -> some View {
        let today = day.map { isToday($0) } ?? false
        let sel = day.map { isSelected($0) } ?? false
        let active = day.map { hasActivity($0, in: act) } ?? false
        return ZStack {
            Rectangle().fill(day == nil ? Comic.ink.opacity(0.07) : (today ? Comic.yellow : (sel ? Comic.cyan.opacity(0.45) : Color.clear)))
            if sel { Rectangle().strokeBorder(Comic.ink, lineWidth: 2.5) }
            if active {
                Circle().fill(Comic.red).frame(width: 5, height: 5)
                    .overlay(Circle().stroke(Comic.ink, lineWidth: 0.8))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .padding(3)
            }
            Rectangle().stroke(Comic.ink, lineWidth: 0.8)
            if let day {
                Text("\(day)")
                    .font(Comic.title(15))
                    .foregroundStyle(weekend ? Comic.red : Comic.ink)
            }
            if today {
                ZStack {
                    Ellipse().stroke(Comic.red, style: StrokeStyle(lineWidth: 2.6, lineCap: .round))
                        .frame(width: 34, height: 23).rotationEffect(.degrees(-14))
                    Ellipse().trim(from: 0.05, to: 0.9)
                        .stroke(Comic.red, style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
                        .frame(width: 30, height: 26).rotationEffect(.degrees(10)).offset(x: 1, y: -1)
                }
                .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture { if let day { select(day) } }
        .modifier(PointingIf(on: day != nil))
        .help(day == nil ? "" : (active ? "Ada aktivitas audit · klik untuk melihat tanggal ini" : "Klik untuk melihat tanggal ini"))
    }
}

/// Kursor tangan hanya untuk sel yang berisi tanggal.
struct PointingIf: ViewModifier {
    let on: Bool
    func body(content: Content) -> some View {
        if on { content.pointingHand() } else { content }
    }
}

// MARK: - Timer: ledakan bergerigi berisi angka besar + tombol stiker; selesai = "BOOM!".
extension TimerWidget {
    var comicBody: some View {
        VStack(spacing: 10) {
            HStack {
                CaptionBox(text: "Timer", color: Comic.yellow)
                Spacer()
            }
            ZStack {
                Starburst(points: 15, inner: 0.8).fill(Comic.ink).offset(x: 7, y: 7)
                Starburst(points: 15, inner: 0.8).fill(store.finished ? Comic.red : Comic.cyan)
                Halftone(color: .white, opacity: 0.35, spacing: 6).clipShape(Starburst(points: 15, inner: 0.8))
                Starburst(points: 15, inner: 0.8).stroke(Comic.ink, style: StrokeStyle(lineWidth: Comic.line, lineJoin: .round))
                VStack(spacing: 3) {
                    if store.finished {
                        Text("BOOM!")
                            .font(Comic.title(46))
                            .foregroundStyle(.white)
                            .shadow(color: Comic.ink, radius: 0, x: 3, y: 3)
                    } else {
                        Text(timeText)
                            .font(Comic.title(42))
                            .monospacedDigit()
                            .foregroundStyle(Comic.ink)
                            .shadow(color: .white, radius: 0, x: 2, y: 2)
                            .contentTransition(.numericText(countsDown: true))
                            .animation(Motion.anim(Motion.value), value: timeText)
                        HStack(spacing: 2) {
                            ForEach(0..<10, id: \.self) { i in
                                Rectangle()
                                    .fill(Double(i) < store.progress * 10 - 0.001 ? Comic.red : .white)
                                    .frame(width: 9, height: 8)
                                    .overlay(Rectangle().stroke(Comic.ink, lineWidth: 1.5))
                            }
                        }
                        if let label = store.label {
                            Text(label.uppercased())
                                .font(Comic.title(13))
                                .foregroundStyle(Comic.ink)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .frame(maxWidth: 140)
                        } else {
                            Text(store.running ? (profile.isDeveloper ? "FOKUS!" : profile.timerFocusWord.replacingOccurrences(of: " ✦", with: "!").uppercased()) : "SIAP?")
                                .font(Comic.title(14))
                                .foregroundStyle(Comic.ink)
                        }
                    }
                }
                .rotationEffect(.degrees(-4))
            }
            .frame(width: 222, height: 176)
            .rotationEffect(.degrees(-2))
            .overlay(DragHandle().padding(40))

            HStack(spacing: 5) {
                Button("−") { store.setMinutes(store.minutesSetting - 1) }
                    .buttonStyle(StickerButtonStyle(fill: .white, size: 15, tilt: 0))
                ForEach(profile.timerPresets, id: \.self) { m in
                    Button("\(m)") { store.setMinutes(m) }
                        .buttonStyle(StickerButtonStyle(
                            fill: store.minutesSetting == m && store.totalSeconds >= 60 ? Comic.yellow : .white,
                            size: 15, tilt: m == profile.timerPresets[1] ? 2 : -2))
                }
                Button("+") { store.setMinutes(store.minutesSetting + 1) }
                    .buttonStyle(StickerButtonStyle(fill: .white, size: 15, tilt: 0))
            }
            HStack(spacing: 12) {
                Button(store.running ? "JEDA!" : "MULAI!") { store.running ? store.pause() : store.start() }
                    .buttonStyle(StickerButtonStyle(fill: Comic.red, text: .white, size: 19, tilt: -3))
                Button("RESET") { store.reset() }
                    .buttonStyle(StickerButtonStyle(fill: .white, size: 19, tilt: 2))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(Theme.shadowPad)
    }
}

// MARK: - Jadwal: strip storyboard, tiap acara jadi panel kecil "PANEL 1/2/3".
extension TimelineWidget {
    var comicBody: some View {
        ComicPanel(caption: day.isToday ? "Jadwal Hari Ini" : "Jadwal", captionColor: Comic.cyan, tilt: 0.5,
                   trailing: Self.dayFmt.string(from: day.day),
                   accessory: AnyView(DayNavBar(compact: true, showLabel: false))) {
            if store.events.isEmpty {
                comicEmpty
            } else {
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 12) {
                        let allDay = store.events.filter { $0.allDay }
                        ForEach(Array(allDay.enumerated()), id: \.element.id) { i, e in
                            comicPanel(e, number: i + 1)
                        }
                        ForEach(Array(rows.enumerated()), id: \.element.id) { i, row in
                            switch row {
                            case .event(let e):
                                auditTappable(e, comicPanel(e, number: allDay.count + rows[..<i].filter { if case .event = $0 { return true } else { return false } }.count + 1))
                            case .now(let d):
                                comicNow(d)
                            }
                        }
                    }
                    .padding(.trailing, 6)
                    .padding(.bottom, 6)
                }
                .scrollIndicators(.never)
            }
        }
    }

    private var comicEmpty: some View {
        let bubble = SpeechBubble(radius: 26, tailHeight: 22, tailX: 0.2)
        return VStack {
            Spacer(minLength: 0)
            ZStack {
                bubble.fill(Comic.ink).offset(x: 4, y: 4)
                bubble.fill(.white)
                bubble.stroke(Comic.ink, lineWidth: 3)
                VStack(spacing: 2) {
                    Text(store.access == .denied ? "Belum ada akses Kalender!"
                         : (day.isToday ? "Hari ini santai… ZZZ 💤" : "\(day.label()) kosong… ZZZ 💤"))
                        .font(Comic.handBold(17))
                        .foregroundStyle(Comic.ink)
                    if store.access == .denied {
                        Text("Izinkan di Pengaturan Sistem › Privasi › Kalender")
                            .font(Comic.hand(11))
                            .foregroundStyle(Comic.ink.opacity(0.7))
                    }
                }
                .padding(.bottom, 18)
            }
            .frame(width: 330, height: 94)
            .rotationEffect(.degrees(-1.5))
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity)
    }

    private func comicPanel(_ e: TimelineEvent, number: Int) -> some View {
        let done = doneItem(e)
        let ongoing = done == nil && e.start <= store.now && e.end > store.now
        let past = done != nil || e.end <= store.now
        return VStack(alignment: .leading, spacing: 3) {
            Rectangle().fill(e.color).frame(height: 7)
                .overlay(Rectangle().frame(height: 2).foregroundStyle(Comic.ink), alignment: .bottom)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text("PANEL \(number)")
                        .font(Comic.title(10))
                        .foregroundStyle(Comic.ink)
                        .padding(.horizontal, 4)
                        .background(Comic.yellow)
                        .overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: 1.5))
                    if let k = e.kind {
                        Text(k.rawValue.uppercased())
                            .font(Comic.title(10))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 4)
                            .background(e.color)
                            .overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: 1.5))
                            .rotationEffect(.degrees(-3))
                    }
                }
                Text(e.allDay ? "SEHARIAN" : Self.timeFmt.string(from: e.start))
                    .font(Comic.title(22))
                    .foregroundStyle(ongoing ? Comic.red : Comic.ink)
                Text(e.displayTitle)
                    .font(Comic.handBold(12))
                    .foregroundStyle(Comic.ink)
                    .strikethrough(done != nil, color: Comic.ink)
                    .lineLimit(3)
                Spacer(minLength: 0)
                if !e.allDay {
                    Text(done != nil ? "\(done?.isCancelled == true ? "batal" : "beres") \(Self.timeFmt.string(from: shownEnd(e, done: done)))"
                                     : "s/d \(Self.timeFmt.string(from: e.end))")
                        .font(Comic.bold(11))
                        .foregroundStyle(Comic.ink.opacity(0.7))
                }
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 7)
        }
        .frame(width: 128, height: 128, alignment: .topLeading)
        .background(ongoing ? Comic.yellow.opacity(0.6) : .white)
        .overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: 2.5))
        .background(Rectangle().fill(Comic.ink).offset(x: 4, y: 4))
        .opacity(done != nil ? 0.5 : past ? 0.55 : 1)
        .overlay(alignment: .bottomTrailing) {
            if let d = done { comicDoneStamp(cancelled: d.isCancelled).offset(x: 6, y: -4) }
        }
    }

    /// Stempel "BERES!" untuk panel acara milik tugas audit yang sudah selesai (tidak ikut redup).
    private func comicDoneStamp(cancelled: Bool) -> some View {
        HStack(spacing: 2) {
            Image(systemName: cancelled ? "xmark" : "checkmark").font(.system(size: 11, weight: .black))
            Text(cancelled ? "BATAL!" : "BERES!").font(Comic.title(16))
        }
        .foregroundStyle(Comic.ink)
        .padding(.horizontal, 6).padding(.vertical, 1)
        .background(cancelled ? Color(hex: 0xBDBDBD) : Comic.cyan)
        .overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: 2))
        .background(Rectangle().fill(Comic.ink).offset(x: 2.5, y: 2.5))
        .rotationEffect(.degrees(-10))
    }

    private func comicNow(_ d: Date) -> some View {
        VStack(spacing: 4) {
            Image(systemName: "arrowtriangle.down.fill")
                .font(.system(size: 12))
                .foregroundStyle(Comic.red)
            Text("SEKARANG!")
                .font(Comic.title(12))
                .foregroundStyle(.white)
                .fixedSize()
                .rotationEffect(.degrees(-90))
                .frame(width: 20, height: 74)
                .background(Comic.red)
                .overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: 2))
            Text(Self.timeFmt.string(from: d))
                .font(Comic.title(11))
                .foregroundStyle(Comic.red)
        }
        .frame(height: 128)
    }
}

// MARK: - Catatan: balon kata dengan ekor.
extension NotesWidget {
    var comicBody: some View {
        let bubble = SpeechBubble(radius: 42, tailHeight: 34, tailX: 0.12)
        return ZStack(alignment: .topLeading) {
            bubble.fill(Comic.ink).offset(x: 6, y: 6)
            bubble.fill(Comic.paper)
            Halftone(opacity: 0.05).clipShape(bubble)
            bubble.stroke(Comic.ink, style: StrokeStyle(lineWidth: Comic.line, lineJoin: .round))
            DragHandle()   // area kosong balon (di belakang caption + editor)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    CaptionBox(text: title, color: Comic.yellow)
                        .padding(.leading, -10)
                    if store.readOnly {
                        Text("HANYA BACA").font(Comic.title(11)).foregroundStyle(Comic.ink.opacity(0.6))
                    }
                }
                editor(font: Comic.hand(15), color: Comic.ink)
            }
            .padding(.horizontal, 30)
            .padding(.top, 14)
            .padding(.bottom, 34 + 16)
        }
        .rotationEffect(.degrees(-0.6))
        .padding(Theme.shadowPad)
    }
}

// MARK: - herdr: tombol stiker besar "BUKA HERDR! →".
extension HerdrWidget {
    var comicBody: some View {
        HStack(spacing: 10) {
            Text(">_")
                .font(.system(size: 17, weight: .heavy, design: .monospaced))
                .foregroundStyle(Comic.ink)
                .frame(width: 38, height: 34)
                .background(Comic.yellow)
                .overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: 2.5))
                .rotationEffect(.degrees(-4))
            Text("BUKA HERDR!")
                .font(Comic.title(28))
                .foregroundStyle(.white)
                .shadow(color: Comic.ink, radius: 0, x: 2.5, y: 2.5)
            Image(systemName: "arrow.right")
                .font(.system(size: 22, weight: .black))
                .foregroundStyle(.white)
                .shadow(color: Comic.ink, radius: 0, x: 2, y: 2)
                .offset(x: hover ? 6 : 0)
            Spacer(minLength: 0)
            Text(store.busy ? "MEMBUKA…" : store.lastError != nil ? "PERLU IZIN!" :
                    (store.clientRunning ? "● SEDANG JALAN" : "○ BELUM DIBUKA"))
                .font(Comic.title(13))
                .foregroundStyle(Comic.ink)
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(store.clientRunning ? Comic.yellow : .white)
                .overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: 2))
                .rotationEffect(.degrees(3))
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ZStack {
            Rectangle().fill(hover ? Comic.red : Comic.blue)
            Halftone(color: .white, opacity: 0.18, spacing: 6)
        })
        .overlay(Rectangle().strokeBorder(Comic.ink, lineWidth: Comic.line))
        .background(Rectangle().fill(Comic.ink).offset(x: hover ? 3 : 6, y: hover ? 3 : 6))
        .offset(x: hover ? 2 : 0, y: hover ? 2 : 0)
        .rotationEffect(.degrees(-0.8))
        .animation(Motion.anim(.easeOut(duration: 0.12)), value: hover)
        .overlay(ClickOrDragArea(onClick: { store.open() }, onHover: { hover = $0 }))
        .help("Klik untuk membuka herdr di Terminal")
        .padding(Theme.shadowPad)
    }
}

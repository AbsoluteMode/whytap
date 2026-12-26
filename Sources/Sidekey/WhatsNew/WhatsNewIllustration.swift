import SwiftUI

/// Illustrations only. No app state, provider, audio, task store or paste target
/// is consulted. Controls drawn in these scenes do not receive input.
struct WhatsNewIllustration: View {
    let story: WhatsNewStory, step: Int, dark: Bool
    var ink: Color { dark ? Color(white: 0.96) : Color(white: 0.1) }
    var card: Color { dark ? Color(white: 0.105) : Color(white: 0.99) }
    var soft: Color { dark ? Color(white: 0.16) : Color(white: 0.939) }
    var shade: Color { ink.opacity(0.68) }
    var body: some View {
        ZStack {
            if story == .edge { fan }
            if story == .agent { agent }
            if story == .edit { edit }
            if story == .tasks { tasks }
            if story == .history { history }
        }.foregroundStyle(ink).frame(width: 394, height: 346).clipped().environment(
            \.colorScheme, dark ? .dark : .light)
    }
    func pane<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 16, content: content).padding(20).frame(
            width: 328, alignment: .leading
        )
        .background(card, in: RoundedRectangle(cornerRadius: 17, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 17, style: .continuous).strokeBorder(
                .white.opacity(0.24), lineWidth: 0.7)
        )
        .shadow(color: .black.opacity(0.26), radius: 16, y: 9)
    }
    func cursor(_ x: CGFloat, _ y: CGFloat) -> some View {
        Image(systemName: "cursorarrow").font(.system(size: 22, weight: .semibold)).foregroundStyle(.black)
            .background {
                Image(systemName: "cursorarrow").font(.system(size: 25, weight: .black)).foregroundStyle(.white)
            }
            .shadow(color: .black.opacity(0.42), radius: 1.5, y: 1.5).position(x: x, y: y)
    }
    var fan: some View {
        ZStack {
            if step == 0 {
                Capsule().fill(.white).frame(width: 4, height: 30)
                    .shadow(color: .blue.opacity(0.85), radius: 4)
                    .shadow(color: .white.opacity(0.8), radius: 6).position(x: 390, y: 173)
            } else {
                Circle().fill(Color(white: 0.095)).frame(width: 44, height: 44)
                    .overlay(Circle().inset(by: 4).stroke(.white, lineWidth: 3))
                    .overlay(Circle().stroke(.white.opacity(0.25), lineWidth: 2))
                    .position(x: 370, y: 173)
                VStack(alignment: .trailing, spacing: 10) {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass").font(.system(size: 11))
                        Text("Search tools").font(.system(size: 13, weight: .medium))
                        Spacer()
                    }.padding(.horizontal, 12).frame(width: 184, height: 32)
                        .background(Color(white: 0.095).opacity(0.92), in: RoundedRectangle(cornerRadius: 9))
                    fanTool("History", "clock.arrow.circlepath").padding(.trailing, 24)
                    fanTool("Drop · Fast", "bolt.fill", .optionD).padding(.trailing, 48)
                    fanTool("Record", "record.circle", .optionM).padding(.trailing, 52)
                    fanTool("Tasks", "checklist").padding(.trailing, 45)
                    fanTool("Settings", "slider.horizontal.3").padding(.trailing, 24)
                    fanTool("", "plus")
                }
                .frame(width: 184, alignment: .trailing)
                .foregroundStyle(.white.opacity(0.94)).environment(\.colorScheme, .dark).position(x: 286, y: 173)
            }
            if step == 0 { cursor(299, 217) }
            if step == 1 { cursor(373, 181) }
            if step == 2 {
                RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(.white.opacity(0.82), lineWidth: 1.2)
                    .frame(width: 184, height: 32).position(x: 286, y: 47)
                cursor(281, 56)
            }
            if step == 3 { cursor(250, 141) }
        }
    }
    private func fanTool(_ title: String, _ symbol: String, _ shortcut: HotkeyTapCombo? = nil) -> some View {
        let active = step == 3 && shortcut == .optionD
        return HStack(spacing: 6) {
            if let shortcut {
                HotkeyHintView(contents: shortcut.contents, style: .keycaps, size: .compact)
            }
            if !title.isEmpty {
                Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
            }
            Image(systemName: symbol).font(.system(size: title.isEmpty ? 16 : 11, weight: .medium))
        }
        // The fan extends to the left of its narrower search field.
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, 11).frame(height: 32)
            .background(Color(white: active ? 0.26 : 0.095).opacity(0.92), in: RoundedRectangle(cornerRadius: 9))
            .overlay(
                RoundedRectangle(cornerRadius: 9).strokeBorder(.white.opacity(active ? 0.32 : 0.15), lineWidth: 0.8)
            )
            .scaleEffect(active ? 1.07 : 1)
    }

    var agent: some View {
        ZStack {
            pane {
                Text("Features  ›  Agent").font(.system(size: 13, weight: .medium)).foregroundStyle(shade)
                Text("Whytap Agent").font(.system(size: 19, weight: .semibold))
                HStack(spacing: 10) {
                    Text("Model").font(.system(size: 13.5))
                    Spacer()
                    HStack {
                        Text(step == 2 ? "OpenAI · gpt-4.1" : "Choose a model").font(.system(size: 13))
                        Spacer()
                        Image(systemName: "chevron.up.chevron.down").font(.system(size: 11, weight: .medium))
                    }
                    .padding(.horizontal, 10).frame(width: 200, height: 29).background(
                        soft, in: RoundedRectangle(cornerRadius: 7)
                    )
                    .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(ink.opacity(0.12), lineWidth: 0.65))
                }
            }.offset(y: -22)
            if step == 1 {
                VStack(alignment: .leading, spacing: 2) {
                    Text("OpenAI").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(shade).padding(
                        .horizontal, 9
                    ).padding(.vertical, 5)
                    ForEach(["gpt-4.1", "gpt-4.1-mini"], id: \.self) { k in
                        Text(k).font(.system(size: 13)).padding(.horizontal, 10).frame(
                            width: 190, height: 25, alignment: .leading
                        )
                        .foregroundStyle(k == "gpt-4.1" ? .white : ink).background(
                            k == "gpt-4.1" ? Color.blue : Color.clear, in: RoundedRectangle(cornerRadius: 5))
                    }
                }.padding(6).background(card, in: RoundedRectangle(cornerRadius: 10)).shadow(
                    color: .black.opacity(0.26), radius: 8, y: 4
                ).offset(x: 43, y: 79)
                cursor(253, 267)
            } else if step == 0 {
                cursor(333, 204)
            }
        }
    }
    var edit: some View {
        ZStack {
            if step <= 1 {
                pane {
                    Text("Features  ›  Drop").font(.system(size: 13, weight: .medium)).foregroundStyle(shade)
                    HStack {
                        Text("Edit").font(.system(size: 18, weight: .semibold))
                        Spacer()
                        Capsule().fill(step == 1 ? Color.green : ink.opacity(0.22)).frame(width: 43, height: 25)
                            .overlay(
                                Circle().fill(.white).frame(width: 21, height: 21).shadow(
                                    color: .black.opacity(0.15), radius: 1, y: 1
                                ).offset(x: step == 1 ? 9 : -9))
                    }
                    Text(
                        "Repeat Drop within 10 seconds to revise or add text. Both dictations go to the Edit model, even in Fast."
                    ).font(.system(size: 13.5)).lineSpacing(2).foregroundStyle(shade).fixedSize(
                        horizontal: false, vertical: true)
                }
                cursor(328, 162)
            } else {
                pane {
                    HStack {
                        Text("To").foregroundStyle(shade)
                        Text("Anna")
                        Spacer()
                    }.font(.system(size: 14))
                    Rectangle().fill(ink.opacity(0.18)).frame(height: 0.5)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(
                            step < 3
                                ? "Let’s meet on Tuesday at three."
                                : step == 3 ? "Can we meet on Tuesday at three?" : "Can we meet on Friday at three?"
                        ).fixedSize(horizontal: false, vertical: true)
                        if step >= 3 { Text("I’ll bring the samples.") }
                    }.font(.system(size: 16)).lineSpacing(3).frame(height: 90, alignment: .topLeading)
                }
            }
        }
    }
    var tasks: some View {
        ZStack {
            if step < 3 {
                let filtered = step == 1
                let entries = [
                    ("Check the sample labels", "Ready for review"), ("Book the photo studio", "In progress"),
                    ("Review the product photos", "Ready for review"), ("Choose a cover", "Needs you"),
                ]
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 15) {
                        Image(systemName: "xmark")
                        Image(systemName: "minus")
                        Text("Tasks").font(.system(size: 14, weight: .bold))
                        Spacer()
                        Image(
                            systemName: filtered
                                ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                        Label("History", systemImage: "clock.arrow.circlepath").font(
                            .system(size: 13, weight: .semibold)
                        ).padding(7).background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
                    }.font(.system(size: 15, weight: .medium)).padding(.leading, 6)
                    Text("Add a task, press Enter").font(.system(size: 13.5, weight: .medium)).foregroundStyle(
                        .white.opacity(0.76)
                    ).padding(.horizontal, 11)
                        .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading).background(
                            .white.opacity(0.1), in: RoundedRectangle(cornerRadius: 9))
                    ForEach(entries.indices, id: \.self) { i in
                        if !filtered || entries[i].1 == "Ready for review" {
                            HStack(alignment: .top, spacing: 9) {
                                Circle().strokeBorder(.white.opacity(0.8), lineWidth: 1.25).frame(
                                    width: 14, height: 14
                                ).padding(.top, 1)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(entries[i].0).font(.system(size: 13.5, weight: .medium))
                                    Text(entries[i].1).font(.system(size: 12.5)).foregroundStyle(
                                        .white.opacity(0.75))
                                }
                            }.padding(.horizontal, 9).frame(maxWidth: .infinity, minHeight: 49, alignment: .leading)
                                .background(.white.opacity(0.043), in: RoundedRectangle(cornerRadius: 9))
                        }
                    }
                }.padding(11).frame(width: 351).background(
                    Color(white: 0.115), in: RoundedRectangle(cornerRadius: 18)
                )
                .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(.white.opacity(0.26), lineWidth: 0.8))
                .foregroundStyle(.white).shadow(color: .black.opacity(0.24), radius: 12, y: 7).offset(
                    y: filtered ? -56 : 0)
                if step == 0 { cursor(279, 49) }
                if step == 2 { cursor(79, 50) }
            } else {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.bubble")
                    Text("1")
                    sep
                    Image(systemName: "checkmark")
                    Text("2")
                    sep
                    Circle().trim(from: 0.12, to: 0.8).stroke(
                        .white, style: StrokeStyle(lineWidth: 2, lineCap: .round)
                    ).frame(width: 14, height: 14).background(Circle().stroke(.white.opacity(0.28), lineWidth: 2))
                    Text("1")
                    sep
                    Image(systemName: "chevron.down").font(.system(size: 11, weight: .bold))
                }.font(.system(size: 14, weight: .semibold)).foregroundStyle(.white).padding(.horizontal, 11).frame(
                    height: 34
                )
                .background(Color(white: 0.09).opacity(0.95), in: Capsule()).overlay(
                    Capsule().strokeBorder(.white.opacity(0.32), lineWidth: 0.85)
                )
                .shadow(color: .black.opacity(0.3), radius: 8, y: 3)
            }
        }
    }
    var sep: some View { Rectangle().fill(.white.opacity(0.2)).frame(width: 0.8, height: 14) }
    static let entries = [
        "The meeting is set for Thursday.", "The samples are ready for review.",
        "I found three changes in the file.", "I’ve drafted the project notes.", "A quick recap of the call.",
    ]
    @ViewBuilder var history: some View {
        if step < 5 {
            let count = step > 2 ? 2 : step > 0 ? 1 : 0
            let current = step > 1 ? 1 : 0
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    Image(systemName: "arrow.left").font(.system(size: 14, weight: .medium))
                    Spacer()
                    Text("Agent").overlay(alignment: .bottom) { Capsule().frame(height: 1.5).offset(y: 4) }
                    Image(systemName: "chevron.right").font(.system(size: 11)).padding(.leading, 7).foregroundStyle(
                        .white.opacity(0.65))
                    Spacer()
                    Text("Drop").foregroundStyle(.white.opacity(0.65))
                    Spacer()
                    Text("Clipboard").foregroundStyle(.white.opacity(0.65))
                }.font(.system(size: 13, weight: .semibold)).frame(height: 30).padding(.bottom, 6)
                ForEach(Self.entries.indices, id: \.self) { i in
                    HStack(spacing: 6) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(Self.entries[i]).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                            HStack(spacing: 7) {
                                Text(["6:39 PM", "6:36 PM", "6:34 PM", "6:32 PM", "6:30 PM"][i])
                                if i == current { Text("↑ ↓") }
                            }.font(.system(size: 11.5, weight: .medium)).foregroundStyle(.white.opacity(0.72))
                        }
                        Spacer(minLength: 0)
                        if i < count {
                            Text(String(i + 1)).font(.system(size: 12, weight: .bold)).foregroundStyle(.black)
                                .frame(width: 20, height: 20).background(.white, in: Circle())
                        }
                    }.opacity(i == current ? 1 : 0.87).frame(height: 40)
                        .overlay(alignment: .leading) {
                            if i == current { Capsule().frame(width: 2, height: 26).offset(x: -9) }
                        }
                }
                Rectangle().fill(.white.opacity(0.17)).frame(height: 0.5).padding(.vertical, 7)
                HStack {
                    Text(count == 0 ? "Click to copy" : "Click to copy " + String(count))
                    Spacer()
                    Text(count == 0 ? "Esc to close" : "Esc to clear")
                }.foregroundStyle(.white.opacity(0.78))
                HStack {
                    Text(count == 0 ? "Paste into Notes" : "Paste " + String(count) + " into Notes")
                    Spacer()
                    Text("Enter")
                }.padding(.top, 5)
            }.font(.system(size: 12, weight: .medium)).foregroundStyle(.white).padding(.horizontal, 17)
                .frame(width: 310, height: 304).background(
                    Color(white: 0.08), in: RoundedRectangle(cornerRadius: 17)
                ).shadow(color: .black.opacity(0.25), radius: 10, y: 5)
        } else {
            pane {
                Text("Notes").font(.system(size: 14, weight: .semibold)).foregroundStyle(shade)
                Rectangle().fill(ink.opacity(0.18)).frame(height: 0.5)
                Text(Self.entries.prefix(2).joined(separator: "\n")).font(.system(size: 16)).lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

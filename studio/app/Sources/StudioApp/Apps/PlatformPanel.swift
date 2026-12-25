// What each OS of an app has passed, drawn like the pipeline above it: a row for each OS, a cell for each check with what was recorded there, and beside a
// failure its reason. Nothing is drawn that did not run.
@_spi(Internal) import SwilChainCore
import StudioCore
import SwiftUI

struct PlatformPanel: View {
    @EnvironmentObject var store: Store
    let app: JSON

    var body: some View {
        let slug = app["slug"].s, all = app["platforms"].arr, choices = app["choices"].arr
        Card {
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                Text("Platforms").font(.headline).foregroundStyle(Theme.text).accessibilityAddTraits(.isHeader)
                Text(summary(all)).font(.callout).foregroundStyle(Theme.muted)
                Spacer(minLength: 8)
                if !choices.isEmpty { Text("Build for").font(.callout).foregroundStyle(Theme.muted) }
                ForEach(choices, id: \.["family"].s) { c in
                    Toggle(c["name"].s, isOn: Binding(get: { c["on"].truthy }, set: { on in store.act { AppState.setPlatform(slug, c["family"].s, on) } }))
                        .toggleStyle(.switch).controlSize(.mini).font(.callout)
                }
            }
            ForEach(all, id: \.["family"].s) { p in
                Divider().overlay(Theme.line).padding(.vertical, 4)
                PlatformLine(slug: slug, app: app["name"].s, p: p)
            }
            if all.isEmpty { Text(choices.isEmpty ? "No platforms yet." : "Switch on what this app is for.").foregroundStyle(Theme.muted) }
        }
    }
    private func summary(_ all: [JSON]) -> String {
        let bad = all.filter { $0["state"].s == "fail" }.count, good = all.filter { $0["state"].s == "pass" }.count
        return all.isEmpty ? "" : bad > 0 ? "\(bad) of \(all.count) \(bad == 1 ? "has" : "have") a check that fails" : good == all.count ? "every check passes" : "\(good) of \(all.count) passed every check"
    }
}

private struct PlatformLine: View {
    @Environment(\.openWindow) private var openWindow
    let slug: String, app: String, p: JSON
    var body: some View {
        let steps = p["steps"].arr, bad = steps.filter { $0["result"].s == "fail" }
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: osIcon(p["family"].s)).font(.title3).foregroundStyle(color)
                    .frame(width: 38, height: 38).background(Circle().fill(color.opacity(0.13))).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(p["name"].s).font(.headline).foregroundStyle(Theme.text)
                    Text([p["summary"].s, p["work"].s].filter { !$0.isEmpty }.joined(separator: "  ·  ")).font(.callout).foregroundStyle(Theme.muted).lineLimit(2)
                }
                Spacer(minLength: 8)
                Button { openWindow(id: "platform", value: PlatformRef(slug: slug, family: p["family"].s)) } label: { Image(systemName: "arrow.up.forward.app") }
                    .buttonStyle(.borderless).accessibilityLabel("Open the \(p["name"].s) window").help("Every work item and check of \(p["name"].s) in a window of its own")
            }
            HStack(spacing: 0) {
                ForEach(Array(steps.enumerated()), id: \.offset) { i, s in
                    if i > 0 {
                        let through = steps[i - 1]["result"].s == "pass" && s["result"].s != "none"
                        Pipe(state: through ? .passed : .ahead, moves: false).frame(width: RoundsMap.gap).padding(.top, 21)
                    }
                    CheckCell(s: s, slug: slug, app: app) { openWindow(id: "platform", value: PlatformRef(slug: slug, family: p["family"].s)) }
                }
            }
            ForEach(Array(bad.enumerated()), id: \.offset) { _, s in
                Label { Text("\(s["short"].s): \(s["why"].s)").lineLimit(2) } icon: { Image(systemName: "arrow.turn.down.right") }
                    .font(.callout).foregroundStyle(Theme.bad).help(s["why"].s).textSelection(.enabled)
            }
        }
    }
    private var color: Color { switch p["state"].s { case "pass": return Theme.good; case "fail": return Theme.bad; case "partial": return Theme.warn; default: return Theme.muted } }
}

private struct CheckCell: View {
    @Environment(\.openWindow) private var openWindow
    let s: JSON, slug: String, app: String, more: () -> Void
    @State private var told = false
    @State private var over = false
    var body: some View {
        let result = s["result"].s, good = result == "pass", color = good ? Theme.good : Theme.bad, tests = s["passed"].int + s["failed"].int
        VStack(spacing: 6) {
            HStack(spacing: 5) { Image(systemName: s["icon"].s).accessibilityHidden(true); Text(s["short"].s).lineLimit(1).minimumScaleFactor(0.8) }
                .font(.caption.weight(.semibold)).foregroundStyle(Theme.muted)
            Button { told = true } label: {
                if result == "none" {
                    Socket().overlay { Text("not run yet").font(.caption).foregroundStyle(Theme.muted) }.contentShape(RoundedRectangle(cornerRadius: 10))
                } else {
                    VStack(spacing: 3) {
                        Group {
                            if tests > 0 { TestDots(passed: s["passed"].int, failed: s["failed"].int, total: tests) }
                            else { Image(systemName: s["icon"].s).font(.title2).foregroundStyle(color.opacity(0.85)).frame(maxHeight: .infinity) }
                        }
                        .frame(maxWidth: .infinity).frame(height: 42)
                        Text(caption).font(.caption.weight(.medium)).foregroundStyle(good ? Theme.text : color).lineLimit(1).minimumScaleFactor(0.75).monospacedDigit()
                        Text(s["when"].s).font(.caption).foregroundStyle(Theme.muted).lineLimit(1).minimumScaleFactor(0.75).monospacedDigit()
                    }
                    .padding(.horizontal, 7).padding(.vertical, 6).frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(good ? Color.black.opacity(over ? 0.45 : 0.28) : color.opacity(over ? 0.2 : 0.12)))
                    .overlay { Edge(color: color, state: good ? .good : .bad, moves: false) }
                    .contentShape(RoundedRectangle(cornerRadius: 10))
                }
            }
            .buttonStyle(.plain).onHover { over = $0 }.frame(height: 92)
            .accessibilityLabel("\(s["label"].s): \(caption)").accessibilityHint("Shows when and where it ran")
            .popover(isPresented: $told, arrowEdge: .bottom) { story }
        }
        .frame(maxWidth: .infinity)
    }
    private var caption: String {
        if s["result"].s == "none" { return "not run yet" }
        if s["failed"].int > 0 { return "\(s["failed"].int) fail\(s["failed"].int == 1 ? "s" : "")" }
        return s["result"].s == "fail" ? "fails" : s["passed"].int > 0 ? "\(s["passed"].int) pass" : "passes"
    }
    private var story: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("\(s["label"].s): \(caption)", systemImage: s["icon"].s).font(.headline)
            if s["result"].s == "none" { Text("Nobody has run this check yet.").foregroundStyle(Theme.muted) }
            if !s["why"].s.isEmpty { Text(s["why"].s).foregroundStyle(Theme.bad) }
            if !s["when"].s.isEmpty { Text([s["when"].s, s["place"].s].filter { !$0.isEmpty }.joined(separator: " · ")).font(.callout).foregroundStyle(Theme.muted) }
            HStack {
                if !s["code"].isNull { Button("View code") { told = false; openWindow(id: "code", value: CodeRef(slug: slug, title: "\(app) · \(s["label"].s)", ref: s["code"].dump())) } }
                Button(s["result"].s == "pass" ? "Run it again…" : s["result"].s == "fail" ? "Fix it…" : "Run it…") { told = false; more() }.help("Opens the window of this OS, where work is queued for a check")
            }
        }
        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true).padding(16).frame(width: 420, alignment: .leading)
    }
}

// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import Charts
import WebKit
import AdastrionClient

/// A generated visual (show_ui) drawn with native views. Inputs, tabs and quizzes change only this view;
/// a choice fills the composer. A canvas block runs in an offline, sandboxed web view.
struct VisualView: View {
    let spec: Record
    var choose: (String) -> Void = { _ in }

    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            if !spec.text("title").isEmpty { Text(spec.text("title")).font(.headline) }
            VisualBlocks(blocks:spec.records("blocks"),choose:choose)
            if live(spec.fields) {
                Label("Values that are calculated from inputs show their formulas here. Open the chat on the web to calculate them.",systemImage:"function")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(12).frame(maxWidth:.infinity,alignment:.leading)
        .background(.quaternary.opacity(0.35),in:RoundedRectangle(cornerRadius:12))
    }

    // ponytail: no formula engine; formulas and file-backed blocks are flagged instead of evaluated.
    private func live(_ value: Any) -> Bool {
        if let text = value as? String { return text.contains("{{") }
        if let list = value as? [Any] { return list.contains { live($0) } }
        if let object = value as? [String:Any] {
            if object["source"] != nil || object["fn"] != nil || object["type"] as? String == "input" { return true }
            return object.values.contains { live($0) }
        }
        return false
    }
}

private struct VisualBlocks: View {
    let blocks: [Record]
    let choose: (String) -> Void
    var body: some View {
        ForEach(blocks.indices,id:\.self) { i in VisualBlock(block:blocks[i],choose:choose) }
    }
}

private func cell(_ value: Any?) -> String {
    switch value ?? NSNull() {
    case let text as String: text
    case let flag as Bool: flag ? "Yes" : "No"
    case let number as NSNumber: number.stringValue
    default: ""
    }
}

private struct VisualBlock: View {
    let block: Record
    let choose: (String) -> Void
    @State private var tab = 0
    @State private var answers: [Int:Int] = [:]
    @State private var copied = false
    @State private var number = 0.0
    @State private var on = false
    @State private var option = ""

    var body: some View {
        switch block.text("type") {
        case "text": markdown(block.text("text"))
        case "callout":
            VStack(alignment:.leading,spacing:4) {
                if !block.text("title").isEmpty { Text(block.text("title")).font(.subheadline.bold()) }
                markdown(block.text("text"))
            }.padding(10).frame(maxWidth:.infinity,alignment:.leading)
            .background(tone.opacity(0.15),in:RoundedRectangle(cornerRadius:10))
        case "stats":
            LazyVGrid(columns:[GridItem(.adaptive(minimum:120),alignment:.leading)],alignment:.leading,spacing:10) {
                ForEach(block.records("items").indices,id:\.self) { i in
                    let item = block.records("items")[i]
                    VStack(alignment:.leading,spacing:2) {
                        Text(item.text("label")).font(.caption).foregroundStyle(.secondary)
                        Text(cell(item.fields["value"])).font(.title3.bold())
                        if !item.text("note").isEmpty { Text(item.text("note")).font(.caption2) }
                    }
                }
            }
        case "table": table
        case "chart": VisualChart(block:block)
        case "steps":
            VStack(alignment:.leading,spacing:8) {
                ForEach(block.records("items").indices,id:\.self) { i in
                    let item = block.records("items")[i]
                    HStack(alignment:.top) {
                        Text("\(i + 1).").monospacedDigit().foregroundStyle(.secondary)
                        VStack(alignment:.leading,spacing:2) {
                            Text(item.text("title")).bold()
                            if !item.text("text").isEmpty { markdown(item.text("text")) }
                            if !item.text("meta").isEmpty { Text(item.text("meta")).font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                }
            }
        case "tabs":
            let tabs = block.records("tabs")
            VStack(alignment:.leading,spacing:8) {
                Picker("Tab",selection:$tab) {
                    ForEach(tabs.indices,id:\.self) { Text(tabs[$0].text("label")).tag($0) }
                }.pickerStyle(.segmented).labelsHidden()
                if tabs.indices.contains(tab) { VisualBlocks(blocks:tabs[tab].records("blocks"),choose:choose) }
            }
        case "columns":
            ViewThatFits(in:.horizontal) {
                HStack(alignment:.top,spacing:12) { columns }
                VStack(alignment:.leading,spacing:12) { columns }
            }
        case "input": input
        case "choices":
            VStack(alignment:.leading,spacing:6) {
                if !block.text("prompt").isEmpty { Text(block.text("prompt")) }
                ForEach(block.strings("options"),id:\.self) { value in
                    Button(value) { choose(value) }.buttonStyle(.bordered)
                }
            }
        case "copy":
            VStack(alignment:.leading,spacing:6) {
                Text(verbatim:block.text("text")).font(.system(.callout,design:.monospaced)).textSelection(.enabled)
                Button(copied ? "Copied" : block.text("label","Copy"),systemImage:"doc.on.doc") { copyText(block.text("text")); copied = true }
            }
        case "quiz":
            VStack(alignment:.leading,spacing:12) {
                ForEach(block.records("questions").indices,id:\.self) { q in question(block.records("questions")[q],q) }
            }
        case "canvas":
            VStack(alignment:.leading) {
                if !block.text("title").isEmpty { Text(block.text("title")).font(.subheadline.bold()) }
                CanvasPage(html:block.text("html")).frame(height:CGFloat(block.number("height") ?? 320))
            }
        default: EmptyView()
        }
    }

    private var tone: Color {
        switch block.text("tone") {
        case "warning": .orange
        case "success": .green
        case "tip": .purple
        default: .blue
        }
    }

    private func markdown(_ text: String) -> some View {
        Text((try? AttributedString(markdown:text,options:.init(interpretedSyntax:.inlineOnlyPreservingWhitespace))) ?? AttributedString(text))
            .textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
    }

    @ViewBuilder private var columns: some View {
        ForEach(block.records("columns").indices,id:\.self) { i in
            let column = block.records("columns")[i]
            VStack(alignment:.leading,spacing:8) {
                if !column.text("title").isEmpty { Text(column.text("title")).font(.subheadline.bold()) }
                VisualBlocks(blocks:column.records("blocks"),choose:choose)
            }.frame(maxWidth:.infinity,alignment:.leading)
        }
    }

    private var table: some View {
        let heads = (block.fields["columns"] as? [Any] ?? []).map { cell($0) }
        let rows = (block.fields["rows"] as? [[Any]] ?? []).map { $0.map { cell($0) } }
        return VStack(alignment:.leading,spacing:4) {
            ScrollView(.horizontal) {
                Grid(alignment:.leading,horizontalSpacing:14,verticalSpacing:6) {
                    GridRow { ForEach(heads.indices,id:\.self) { Text(heads[$0]).font(.caption.bold()) } }
                    Divider()
                    ForEach(rows.indices,id:\.self) { r in
                        GridRow { ForEach(rows[r].indices,id:\.self) { Text(rows[r][$0]).font(.callout) } }
                    }
                }
            }
            if !block.text("caption").isEmpty { Text(block.text("caption")).font(.caption).foregroundStyle(.secondary) }
        }
    }

    @ViewBuilder private var input: some View {
        let label = block.text("label") + (block.text("unit").isEmpty ? "" : " (\(block.text("unit")))")
        switch block.text("kind") {
        case "toggle": Toggle(label,isOn:$on).onAppear { on = block.flag("value") }
        case "select":
            Picker(label,selection:$option) {
                ForEach(block.strings("options"),id:\.self) { Text($0).tag($0) }
            }.onAppear { option = block.text("value",block.strings("options").first ?? "") }
        default:
            if let numbers = NumberInput(block) {
                VStack(alignment:.leading) {
                    if block.text("kind") == "slider" { Slider(value:$number,in:numbers.range,step:numbers.step) { Text(label) } }
                    Stepper("\(label): \(number.formatted())",value:$number,in:numbers.range,step:numbers.step)
                }.onAppear { number = numbers.value }
            } else {
                Label("\(label): this input's numbers are invalid.",systemImage:"exclamationmark.triangle").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func question(_ item: Record, _ q: Int) -> some View {
        let options = item.strings("options"), picked = answers[q], right = item.number("answer")
        return VStack(alignment:.leading,spacing:5) {
            Text(item.text("question")).bold()
            ForEach(options.indices,id:\.self) { o in
                Button { answers[q] = o } label: {
                    Label(options[o],systemImage:picked == nil ? "circle" : o == right ? "checkmark.circle.fill" : o == picked ? "xmark.circle.fill" : "circle")
                }.buttonStyle(.plain).disabled(picked != nil)
            }
            if picked != nil && !item.text("explanation").isEmpty { Text(item.text("explanation")).font(.caption) }
        }
    }
}

private struct VisualChart: View {
    let block: Record
    private struct Point: Identifiable { let id: Int; let series: String; let x: String; let xValue: Double; let y: Double }
    private var points: [Point] {
        let labels = (block.fields["labels"] as? [Any] ?? []).map { cell($0) }
        var out: [Point] = []
        for series in block.records("series") {
            let name = series.text("name")
            for (i, value) in (series.fields["values"] as? [Any] ?? []).enumerated() {
                if let y = (value as? NSNumber)?.doubleValue, labels.indices.contains(i) {
                    out.append(Point(id:out.count,series:name,x:labels[i],xValue:Double(i),y:y))
                }
            }
            for pair in series.fields["points"] as? [[Any]] ?? [] where pair.count == 2 {
                if let x = (pair[0] as? NSNumber)?.doubleValue, let y = (pair[1] as? NSNumber)?.doubleValue {
                    out.append(Point(id:out.count,series:name,x:cell(pair[0]),xValue:x,y:y))
                }
            }
        }
        return out
    }

    var body: some View {
        let kind = block.text("kind","bar"), data = points
        VStack(alignment:.leading,spacing:6) {
            if !block.text("title").isEmpty { Text(block.text("title")).font(.subheadline.bold()) }
            if data.isEmpty { Text("This chart is calculated from formulas or a file.").font(.caption).foregroundStyle(.secondary) }
            else {
                let x = block.text("xLabel","X"), y = block.text("yLabel","Value")
                Chart(data) { p in
                    if kind == "pie" {
                        SectorMark(angle:.value(y,p.y)).foregroundStyle(by:.value("Label",p.x))
                    } else if kind == "line" {
                        LineMark(x:.value(x,p.x),y:.value(y,p.y)).foregroundStyle(by:.value("Series",p.series))
                    } else if kind == "area" {
                        AreaMark(x:.value(x,p.x),y:.value(y,p.y)).foregroundStyle(by:.value("Series",p.series))
                    } else if kind == "scatter" {
                        PointMark(x:.value(x,p.xValue),y:.value(y,p.y)).foregroundStyle(by:.value("Series",p.series))
                    } else {
                        BarMark(x:.value(x,p.x),y:.value(y,p.y)).foregroundStyle(by:.value("Series",p.series))
                    }
                }.frame(height:220)
            }
        }
    }
}

/// HTML from the model, shown with no network, no navigation and no storage.
@MainActor private struct CanvasPage {
    let html: String
    private var document: String {
        "<!doctype html><meta charset=utf-8><meta name=viewport content='width=device-width,initial-scale=1'>" +
        "<meta http-equiv='Content-Security-Policy' content=\"default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data:; font-src data:\">" + html
    }
    @MainActor final class Guard: NSObject, WKNavigationDelegate {
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            decisionHandler(action.request.url?.absoluteString == "about:blank" ? .allow : .cancel)
        }
    }
    func makeCoordinator() -> Guard { Guard() }
    func make(_ coordinator: Guard) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        let web = WKWebView(frame:.zero,configuration:config)
        web.navigationDelegate = coordinator
        web.loadHTMLString(document,baseURL:nil)
        return web
    }
}

#if os(iOS)
extension CanvasPage: UIViewRepresentable {
    func makeUIView(context: Context) -> WKWebView { make(context.coordinator) }
    func updateUIView(_ view: WKWebView, context: Context) {}
}
#else
extension CanvasPage: NSViewRepresentable {
    func makeNSView(context: Context) -> WKWebView { make(context.coordinator) }
    func updateNSView(_ view: WKWebView, context: Context) {}
}
#endif

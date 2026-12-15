// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import Charts
import WebKit
import AdastrionClient

/// A generated visual (show_ui) drawn with native views. Inputs recompute every {{formula}}, named value and chart here;
/// tabs and quizzes change only this view; a choice fills the composer. A canvas block runs in an offline, sandboxed web view.
struct VisualView: View {
    let spec: Record
    var choose: (String) -> Void = { _ in }
    /// Inputs the user changed, by id; shared by every block, also those inside tabs and columns.
    @State private var touched: Formula.Env = [:]

    var body: some View {
        let live = Live(env:Formula.environment(spec,touched:touched)) { touched[$0] = $1 }
        let title = live.show(spec.fields["title"])
        VStack(alignment:.leading,spacing:12) {
            if !title.isEmpty { Text(title).font(.headline) }
            VisualBlocks(blocks:spec.records("blocks"),live:live,choose:choose)
        }
        .padding(12).frame(maxWidth:.infinity,alignment:.leading)
        .background(.quaternary.opacity(0.35),in:RoundedRectangle(cornerRadius:12))
    }
}

/// The values formulas see (inputs and named values), and how an input changes them.
private struct Live {
    let env: Formula.Env
    let set: (String, Formula.Value) -> Void
    func show(_ field: Any?) -> String { Formula.show(field,env) }
}

private struct VisualBlocks: View {
    let blocks: [Record]
    let live: Live
    let choose: (String) -> Void
    var body: some View {
        ForEach(blocks.indices,id:\.self) { i in VisualBlock(block:blocks[i],live:live,choose:choose) }
    }
}

/// A table cell or chart label without formulas: numbers as formatNumber shows them, JSON true/false as Yes/No
/// (literal 0 and 1 stay numbers).
private func cell(_ value: Any?) -> String {
    guard let v = Formula.value(value) else { return "" }
    return (try? Formula.display(v)) ?? "—"
}

private func numberValue(_ v: Formula.Value?) -> Double? {
    if case .number(let n)? = v { return n }
    return nil
}

private func textValue(_ v: Formula.Value?) -> String {
    if case .text(let s)? = v { return s }
    return ""
}

private struct VisualBlock: View {
    let block: Record
    let live: Live
    let choose: (String) -> Void
    var externalData = false
    @State private var tab = 0
    @State private var answers: [Int:Int] = [:]
    @State private var copied = false

    var body: some View {
        switch block.text("type") {
        case "text": markdown(live.show(block.fields["text"]))
        case "callout":
            let title = live.show(block.fields["title"])
            VStack(alignment:.leading,spacing:4) {
                if !title.isEmpty { Text(title).font(.subheadline.bold()) }
                markdown(live.show(block.fields["text"]))
            }.padding(10).frame(maxWidth:.infinity,alignment:.leading)
            .background(tone.opacity(0.15),in:RoundedRectangle(cornerRadius:10))
        case "stats":
            LazyVGrid(columns:[GridItem(.adaptive(minimum:120),alignment:.leading)],alignment:.leading,spacing:10) {
                ForEach(block.records("items").indices,id:\.self) { i in stat(block.records("items")[i]) }
            }
        case "table" where block.fields["source"] != nil, "chart" where block.fields["source"] != nil:
            FileVisual(block:block,live:live,choose:choose)
        case "table": table
        case "chart": VisualChart(block:block,live:live)
        case "steps":
            VStack(alignment:.leading,spacing:8) {
                ForEach(block.records("items").indices,id:\.self) { i in step(block.records("items")[i],i) }
            }
        case "tabs":
            let tabs = block.records("tabs")
            VStack(alignment:.leading,spacing:8) {
                Picker("Tab",selection:$tab) {
                    ForEach(tabs.indices,id:\.self) { Text(tabs[$0].text("label")).tag($0) }
                }.pickerStyle(.segmented).labelsHidden()
                if tabs.indices.contains(tab) { VisualBlocks(blocks:tabs[tab].records("blocks"),live:live,choose:choose) }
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
            let text = live.show(block.fields["text"])
            VStack(alignment:.leading,spacing:6) {
                Text(verbatim:text).font(.system(.callout,design:.monospaced)).textSelection(.enabled)
                Button(copied ? "Copied" : block.text("label","Copy"),systemImage:"doc.on.doc") { copyText(text); copied = true }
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
        MathMarkdown(text:text).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
    }

    private func stat(_ item: Record) -> some View {
        let note = live.show(item.fields["note"])
        return VStack(alignment:.leading,spacing:2) {
            Text(live.show(item.fields["label"])).font(.caption).foregroundStyle(.secondary)
            Text(live.show(item.fields["value"])).font(.title3.bold())
            if !note.isEmpty { Text(note).font(.caption2) }
        }
    }

    private func step(_ item: Record, _ i: Int) -> some View {
        let text = live.show(item.fields["text"]), meta = live.show(item.fields["meta"])
        return HStack(alignment:.top) {
            Text("\(i + 1).").monospacedDigit().foregroundStyle(.secondary)
            VStack(alignment:.leading,spacing:2) {
                Text(live.show(item.fields["title"])).bold()
                if !text.isEmpty { markdown(text) }
                if !meta.isEmpty { Text(meta).font(.caption).foregroundStyle(.secondary) }
            }
        }
    }

    @ViewBuilder private var columns: some View {
        ForEach(block.records("columns").indices,id:\.self) { i in
            let column = block.records("columns")[i]
            let title = live.show(column.fields["title"])
            VStack(alignment:.leading,spacing:8) {
                if !title.isEmpty { Text(title).font(.subheadline.bold()) }
                VisualBlocks(blocks:column.records("blocks"),live:live,choose:choose)
            }.frame(maxWidth:.infinity,alignment:.leading)
        }
    }

    private var table: some View {
        let file = externalData
        let heads = (block.fields["columns"] as? [Any] ?? []).map { file ? cell($0) : live.show($0) }
        let rows = (block.fields["rows"] as? [[Any]] ?? []).map { $0.map { file ? cell($0) : live.show($0) } }
        let caption = live.show(block.fields["caption"])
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
            if !caption.isEmpty { Text(caption).font(.caption).foregroundStyle(.secondary) }
        }
    }

    @ViewBuilder private var input: some View {
        let label = block.text("label"), id = block.text("id")
        switch block.text("kind") {
        case "toggle":
            Toggle(label,isOn:Binding<Bool>(get:{ live.env[id] == Formula.Value.bool(true) },set:{ live.set(id,.bool($0)) }))
        case "select":
            let options = Formula.options(block)
            Picker(label,selection:Binding<String>(get:{ textValue(live.env[id]) },set:{ live.set(id,.text($0)) })) {
                ForEach(options.indices,id:\.self) { Text(options[$0].label).tag(options[$0].value) }
            }
        default:
            if let numbers = NumberInput(block) {
                let n = numberValue(live.env[id]) ?? numbers.value
                let value = Binding<Double>(get:{ n },set:{ live.set(id,.number(numbers.settle($0))) })
                VStack(alignment:.leading) {
                    if block.text("kind") == "slider" { Slider(value:value,in:numbers.range,step:numbers.step) { Text(label) } }
                    Stepper("\(label): \(Formula.withUnit(n,block.text("unit")))",value:value,in:numbers.range,step:numbers.step)
                }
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

struct VisualSource: EnvironmentKey {
    let api: CoreAPI
    let chat: String
    static let defaultValue: VisualSource? = nil
}
extension EnvironmentValues {
    var visualSource: VisualSource? {
        get { self[VisualSource.self] }
        set { self[VisualSource.self] = newValue }
    }
}

private struct FileVisual: View {
    let block: Record
    let live: Live
    let choose: (String) -> Void
    @Environment(\.visualSource) private var source
    @State private var data: VisualData?
    @State private var problem: String?
    @State private var generation = 0

    var body: some View {
        let path = block.object("source").text("file")
        VStack(alignment:.leading,spacing:6) {
            if let problem { Text(problem).foregroundStyle(.secondary) }
            else if let data {
                if let resolved = try? data.materialize(block) {
                    VisualBlock(block:resolved,live:live,choose:choose,externalData:true)
                } else { Text("Check the column names in this file.") }
            } else { ProgressView() }
            HStack {
                Label(path,systemImage:"doc.text").lineLimit(2)
                Button("Reload") { generation += 1 }.buttonStyle(.borderless)
            }.font(.caption)
        }
        .task(id:[source?.chat ?? "",path,String(generation)]) {
            data = nil
            problem = nil
            guard let source else { problem = "This conversation has no workspace."; return }
            do {
                let fresh = try await source.api.visualData(chat:source.chat,file:path)
                if !Task.isCancelled { data = fresh }
            } catch { if !Task.isCancelled { problem = error.localizedDescription } }
        }
    }
}

private struct VisualChart: View {
    let block: Record
    let live: Live
    private struct Point: Identifiable { let id: Int; let series: String; let x: String; let xValue: Double; let y: Double }

    /// Points with the current values; `categories` when a "values" series puts them on the chart's labels.
    private var model: (points: [Point], categories: Bool) {
        let labels = (block.fields["labels"] as? [Any] ?? []).map { cell($0) }
        var out: [Point] = [], categories = false
        for series in block.records("series") {
            let name = series.text("name")
            if let values = series.fields["values"] as? [Any] {
                categories = true
                for (i, value) in values.prefix(labels.count).enumerated() {
                    if let y = Formula.number(value,live.env) { out.append(Point(id:out.count,series:name,x:labels[i],xValue:Double(i),y:y)) }
                }
            } else if let fn = series.fields["fn"] as? String {
                for p in Formula.curve(fn,domain:block.object("domain"),live.env) {
                    out.append(Point(id:out.count,series:name,x:cell(p.x),xValue:p.x,y:p.y))
                }
            } else {
                for case let pair as [Any] in series.fields["points"] as? [Any] ?? [] where pair.count == 2 {
                    if let x = Formula.number(pair[0],live.env), let y = Formula.number(pair[1],live.env) {
                        out.append(Point(id:out.count,series:name,x:cell(x),xValue:x,y:y))
                    }
                }
            }
        }
        return (out, categories)
    }

    var body: some View {
        let kind = block.text("kind","bar"), data = model, unit = block.text("unit")
        let numeric = kind == "scatter" || (!data.categories && (kind == "line" || kind == "area"))
        let title = live.show(block.fields["title"])
        VStack(alignment:.leading,spacing:6) {
            if !title.isEmpty { Text(title).font(.subheadline.bold()) }
            if data.points.isEmpty { Text("No data to chart with these values.").font(.caption).foregroundStyle(.secondary) }
            else {
                let x = block.text("xLabel","X"), y = block.text("yLabel","Value")
                if kind == "pie" {
                    Chart(data.points) { p in SectorMark(angle:.value(y,p.y)).foregroundStyle(by:.value("Label",p.x)) }.frame(height:220)
                } else {
                    Chart(data.points) { p in mark(p,kind:kind,numeric:numeric,x:x,y:y) }
                        .chartYAxis {
                            AxisMarks { value in
                                AxisGridLine()
                                AxisTick()
                                AxisValueLabel { Text(Formula.withUnit(value.as(Double.self) ?? 0,unit)) }
                            }
                        }
                        .frame(height:220)
                }
            }
        }
    }

    /// Line, area, scatter or bar marks; x is numeric for scatter, and for line and area charts without labels.
    @ChartContentBuilder private func mark(_ p: Point, kind: String, numeric: Bool, x: String, y: String) -> some ChartContent {
        if numeric && kind == "line" {
            LineMark(x:.value(x,p.xValue),y:.value(y,p.y)).foregroundStyle(by:.value("Series",p.series))
        } else if numeric && kind == "area" {
            AreaMark(x:.value(x,p.xValue),y:.value(y,p.y)).foregroundStyle(by:.value("Series",p.series))
        } else if numeric {
            PointMark(x:.value(x,p.xValue),y:.value(y,p.y)).foregroundStyle(by:.value("Series",p.series))
        } else if kind == "line" {
            LineMark(x:.value(x,p.x),y:.value(y,p.y)).foregroundStyle(by:.value("Series",p.series))
        } else if kind == "area" {
            AreaMark(x:.value(x,p.x),y:.value(y,p.y)).foregroundStyle(by:.value("Series",p.series))
        } else {
            BarMark(x:.value(x,p.x),y:.value(y,p.y)).foregroundStyle(by:.value("Series",p.series))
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

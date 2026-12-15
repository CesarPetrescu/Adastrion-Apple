// SPDX-License-Identifier: GPL-3.0-only
import Foundation

public struct VisualData {
    public let columns: [String]
    public let rows: [[String]]

    public static func path(_ file: String) throws -> String {
        var path = file.trimmingCharacters(in:.whitespacesAndNewlines)
        if path.hasPrefix("/workspace/") { path.removeFirst(11) }
        while path.hasPrefix("./") { path.removeFirst(2) }
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\\"), !path.contains("\0"),
              !path.split(separator:"/").contains("..") else { throw CoreError("Invalid workspace path.") }
        return path
    }

    public init(data: Data, path: String) throws {
        guard data.count <= 2_000_000, var text = String(data:data,encoding:.utf8) else { throw CoreError("Use a UTF-8 data file up to 2 MB.") }
        if text.first == "\u{FEFF}" { text.removeFirst() }
        var grid: [[String]] = []
        if path.lowercased().hasSuffix(".json") {
            let item = try JSONSerialization.jsonObject(with: Data(text.utf8))
            let array = (item as? [String:Any])?["rows"] ?? item
            func cell(_ value: Any?) -> String {
                guard let value, !(value is NSNull) else { return "" }
                if let s = value as? String { return s }
                return (try? String(decoding:JSONSerialization.data(withJSONObject:value,options:.fragmentsAllowed),as:UTF8.self)) ?? ""
            }
            if let objects = array as? [[String:Any]] {
                let keys = Set(objects.prefix(2000).flatMap(\.keys)).sorted()
                guard keys.count <= 128 else { throw CoreError("Too many data columns.") }
                grid = [keys] + objects.prefix(2000).map { object in keys.map { cell(object[$0]) } }
            } else if let values = array as? [[Any]] { grid = values.prefix(2001).map { $0.map(cell) } }
        } else {
            let separator: Character = path.lowercased().hasSuffix(".tsv") ? "\t" : ","
            var quoted = false, token = "", row: [String] = [], i = text.startIndex
            func endLine() {
                if !row.isEmpty || !token.isEmpty { grid.append(row + [token]) }
                token = ""; row = []
            }
            while i < text.endIndex && grid.count <= 2000 {
                let c = text[i]; text.formIndex(after:&i)
                if c == "\"", quoted || token.isEmpty {
                    if quoted && i < text.endIndex && text[i] == "\"" { token.append(c); text.formIndex(after:&i) }
                    else { quoted.toggle() }
                } else if !quoted && c == separator {
                    guard row.count < 128 else { throw CoreError("Too many data columns.") }
                    row.append(token); token = ""
                } else if !quoted && c.isNewline { endLine() }
                else { token.append(c) }
            }
            if quoted { throw CoreError("Unclosed quotation in data file.") }
            endLine()
        }
        let header = (grid.first ?? []).map { $0.trimmingCharacters(in:.whitespacesAndNewlines) }
        guard header.count <= 128, header.contains(where:{ !$0.isEmpty }) else { throw CoreError("Check the file's column headings.") }
        columns = header
        rows = grid.dropFirst().prefix(2000).map { row in
            header.indices.map { row.indices.contains($0) ? row[$0].trimmingCharacters(in:.whitespacesAndNewlines) : "" }
        }
    }

    public func materialize(_ spec: Record) throws -> Record {
        var values = spec.fields
        values.removeValue(forKey:"source")
        if spec.text("type") == "table" {
            var indices = spec.strings("columns").compactMap { columns.firstIndex(of:$0) }
            if indices.isEmpty { indices = Array(columns.indices.prefix(8)) }
            values["columns"] = indices.map { columns[$0] }
            values["rows"] = rows.prefix(200).map { row in indices.map { row[$0] } }
        } else {
            guard let x = columns.firstIndex(of:spec.text("x")) else { throw CoreError("The X column is missing.") }
            let scatter = spec.text("kind") == "scatter", sample = rows.prefix(500)
            func numeric(_ raw:String) -> Double? {
                guard let n = Double(raw.replacingOccurrences(of:",",with:"")), n.isFinite else { return nil }
                return n
            }
            values["labels"] = sample.map { $0[x] }
            values["series"] = spec.records("series").compactMap { item -> [String:Any]? in
                guard let y = columns.firstIndex(of:item.text("column")) else { return nil }
                var series:[String:Any] = ["name":item.text("name",columns[y])]
                if scatter {
                    series["points"] = sample.compactMap { row -> [Double]? in
                        guard let a = numeric(row[x]), let b = numeric(row[y]) else { return nil }
                        return [a,b]
                    }
                } else { series["values"] = sample.map { (numeric($0[y]) as Any?) ?? NSNull() } }
                return series
            }
        }
        return Record(values)
    }
}

extension CoreAPI {
    public func visualData(chat:String,file:String) async throws -> VisualData {
        guard UUID(uuidString:chat) != nil else { throw CoreError("Choose a workspace first.") }
        let path = try VisualData.path(file)
        let req = try request("/api/chats/\(chat)/files/raw",query:["path":path])
        #if canImport(Darwin)
        let (bytes,response) = try await session.bytes(for:req)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw CoreError("Workspace file unavailable.") }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 2_000_000 else { throw CoreError("This file exceeds 2 MB.") }
            data.append(byte)
        }
        #else
        let data = try await perform(req).0
        #endif
        return try VisualData(data:data,path:path)
    }
}

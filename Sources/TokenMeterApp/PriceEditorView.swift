#if os(macOS)
import SwiftUI
import TokenMeterCore

/// 面板内价格表编辑器：直接改 pricing.json，免手编辑 JSON
struct PriceEditorView: View {
    @EnvironmentObject var model: AppModel

    struct Row: Identifiable {
        let id = UUID()
        var pattern: String
        var input: String
        var output: String
        var cr: String
        var cw: String
        var note: String? = nil
    }

    struct InvalidRow: LocalizedError {
        let reason: String
        var errorDescription: String? { reason }
    }

    /// 任何一行有误都不写盘，避免保存时静默丢失用户价格。
    static func validated(_ rows: [Row]) throws -> PricingTable {
        guard !rows.isEmpty else { throw InvalidRow(reason: L10n.t("没有有效行")) }
        var seen: [String: Int] = [:]
        var prices: [ModelPrice] = []
        for (index, row) in rows.enumerated() {
            let prefix = L10n.isEnglish ? "Row \(index + 1) " : "第 \(index + 1) 行"
            let name = row.pattern.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else {
                throw InvalidRow(reason: prefix + (L10n.isEnglish ? "needs a name" : "缺少模型名"))
            }
            if let first = seen[name.lowercased()] {
                throw InvalidRow(reason: prefix + (L10n.isEnglish ? "duplicates row \(first)" : "与第 \(first) 行重复"))
            }
            seen[name.lowercased()] = index + 1
            func rate(_ raw: String, _ field: String) throws -> Double {
                guard let v = Double(raw.trimmingCharacters(in: .whitespacesAndNewlines)), v >= 0, v.isFinite else {
                    throw InvalidRow(reason: prefix + L10n.t(field) + (L10n.isEnglish ? " is invalid" : "单价无效"))
                }
                return v
            }
            func optionalRate(_ raw: String, _ field: String) throws -> Double? {
                if raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return nil }
                return try rate(raw, field)
            }
            prices.append(try ModelPrice(pattern: name, input: rate(row.input, "输入"), output: rate(row.output, "输出"),
                                         cacheRead: optionalRate(row.cr, "缓存读"), cacheWrite: optionalRate(row.cw, "缓存写"),
                                         note: row.note))
        }
        return PricingTable(prices: prices)
    }

    @State private var rows: [Row] = []
    @State private var message = ""
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) { expanded.toggle() }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 8, weight: .semibold))
                    Text(L10n.t("编辑单价"))
                        .font(.caption)
                    Text("(\(rows.count)" + L10n.t("个模型") + ")")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    Spacer()
                }
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if expanded {
            Text(L10n.isEnglish ? "USD per 1M tokens. Specific rules override family matches. Ties use row order."
                                : "美元 / 百万 tokens。具体型号优先于家族规则，其余按行顺序匹配。")
                .font(.caption2).foregroundStyle(.tertiary)
            columnHeader
            ScrollView {
                VStack(spacing: 4) {
                    ForEach($rows) { $r in
                        HStack(spacing: 4) {
                            TextField(L10n.t("模型名称"), text: $r.pattern)
                                .textFieldStyle(.plain)
                                .padding(.horizontal, 5).padding(.vertical, 3)
                                .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.06)))
                                .frame(width: 132)
                            priceField($r.input)
                            priceField($r.output)
                            priceField($r.cr)
                            priceField($r.cw)
                            Button {
                                rows.removeAll { $0.id == r.id }
                            } label: {
                                Image(systemName: "minus.circle")
                                    .font(.system(size: 10))
                                    .foregroundStyle(.tertiary)
                            }
                            .buttonStyle(.borderless)
                            .help(L10n.t("删除这一行"))
                        }
                        .font(.caption2)
                    }
                }
            }
            .frame(height: 168)
            .scrollIndicators(.hidden)
            .padding(.trailing, 4)
            HStack(spacing: 8) {
                Button(L10n.t("保存")) { save() }
                Button(L10n.t("加一行")) { rows.append(Row(pattern: "", input: "", output: "", cr: "", cw: "")) }
                Button(L10n.t("恢复内置")) { reset() }
                Spacer()
                Text(message).font(.caption2).foregroundStyle(.secondary)
            }
            .font(.caption)
            }
        }
        .onAppear(perform: reload)
    }

    /// 列头：与下方输入框同宽对齐
    private func priceField(_ text: Binding<String>) -> some View {
        TextField("0", text: text)
            .textFieldStyle(.plain)
            .monospacedDigit()
            .padding(.horizontal, 5).padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.06)))
            .frame(width: 46)
    }

    private var columnHeader: some View {
        HStack(spacing: 4) {
            Text(L10n.t("模型名称")).frame(width: 132, alignment: .leading)
            Text(L10n.t("输入")).frame(width: 46)
            Text(L10n.t("输出")).frame(width: 46)
            Text(L10n.t("缓存读")).frame(width: 46)
            Text(L10n.t("缓存写")).frame(width: 46)
            Spacer(minLength: 0)
        }
        .font(.system(size: 9))
        .foregroundStyle(.tertiary)
        .padding(.horizontal, 2)
    }

    private func reload() {
        rows = PricingTable.load().prices.map {
            Row(pattern: $0.pattern,
                input: String($0.input),
                output: String($0.output),
                cr: $0.cacheRead.map { String($0) } ?? "",
                cw: $0.cacheWrite.map { String($0) } ?? "", note: $0.note)
        }
        message = ""
    }

    private func save() {
        do {
            let table = try Self.validated(rows)
            try PricingTable.save(table)
            message = L10n.t("已保存") + " \(table.prices.count)"
            model.refresh()
        } catch let issue as InvalidRow {
            message = issue.reason
        } catch {
            message = L10n.t("保存失败：") + error.localizedDescription
        }
    }

    private func reset() {
        do {
            if FileManager.default.fileExists(atPath: PricingTable.overrideURL.path) {
                try FileManager.default.removeItem(at: PricingTable.overrideURL)
            }
            reload()
            model.refresh()
            message = L10n.t("已恢复内置价格表")
        } catch {
            message = L10n.t("保存失败：") + error.localizedDescription
        }
    }
}
#endif

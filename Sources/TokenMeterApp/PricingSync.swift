#if os(macOS)
import Foundation
import TokenMeterCore

/// 只读在线价目目录同步：从仓库 raw 文件拉取最新公开价格，不上传任何本机数据。
enum PricingSyncService {
    static var catalogURL: URL {
        URL(string: "https://raw.githubusercontent.com/\(UpdateKit.repo)/main/pricing-catalog.json")!
    }

    static func fetchCatalog() async throws -> PricingCatalog {
        var req = URLRequest(url: catalogURL)
        req.setValue("TokenMeterApp", forHTTPHeaderField: "User-Agent")
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.timeoutInterval = 10
        let (data, resp) = try await URLSession.shared.data(for: req)
        if let http = resp as? HTTPURLResponse, http.statusCode != 200 {
            throw NSError(domain: "PricingSync", code: http.statusCode,
                          userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode)"])
        }
        let catalog = try JSONDecoder().decode(PricingCatalog.self, from: data)
        guard catalog.schemaVersion == 1, !catalog.prices.isEmpty else {
            throw NSError(domain: "PricingSync", code: -1,
                          userInfo: [NSLocalizedDescriptionKey: L10n.isEnglish ? "Invalid catalog format" : "价目目录格式无效"])
        }
        return catalog
    }
}

extension AppModel {
    func syncPricingCatalog(completion: ((String) -> Void)? = nil) {
        guard !pricingSyncing else { return }
        pricingSyncing = true
        Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            let result: Result<(message: String, updated: Bool), Error>
            do {
                let catalog = try await PricingSyncService.fetchCatalog()
                let current = PricingTable.load()
                let merged = current.applyingCatalog(catalog)
                let changed = merged.added > 0 || merged.updated > 0
                if changed || merged.table.templateVersion != current.templateVersion {
                    try PricingTable.save(merged.table)
                }
                let text: String
                if !changed {
                    text = await MainActor.run {
                        L10n.isEnglish ? "Prices up to date (v\(catalog.catalogVersion))"
                                       : "价目已是最新（v\(catalog.catalogVersion)）"
                    }
                } else {
                    text = await MainActor.run {
                        L10n.isEnglish
                            ? "Synced: +\(merged.added) added, \(merged.updated) updated"
                            : "已同步：新增 \(merged.added) 条，更新 \(merged.updated) 条"
                    }
                }
                result = .success((text, changed))
            } catch {
                result = .failure(error)
            }
            await MainActor.run {
                self.pricingSyncing = false
                switch result {
                case .success(let outcome):
                    if outcome.updated { self.refresh() }
                    completion?(outcome.message)
                case .failure(let error):
                    let ns = error as NSError
                    let detail = ns.domain == NSURLErrorDomain ? AppModel.friendly(error) : error.localizedDescription
                    let prefix = L10n.isEnglish ? "Sync failed: " : "同步失败："
                    completion?(prefix + detail)
                }
            }
        }
    }
}
#endif

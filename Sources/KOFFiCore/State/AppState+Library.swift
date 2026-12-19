import Foundation

extension AppState {
    public var totalLocalIPAsSizeBytes: Int64 {
        localIPAs.reduce(0) { $0 + $1.fileSizeBytes }
    }

    public var formattedTotalLocalIPAsSize: String {
        ByteCountFormatter.string(fromByteCount: totalLocalIPAsSizeBytes, countStyle: .file)
    }

    public func existingLocalIPA(forBundleId bundleId: String) -> LocalIPAFile? {
        guard !bundleId.isEmpty else { return nil }
        return localIPAs.first(where: { $0.bundleId.lowercased() == bundleId.lowercased() })
    }

    /// Возвращает более старые дубликаты для одного и того же Bundle ID (оставляя самую новую по семантической версии и дате сборку).
    public nonisolated static func findOldDuplicateIPAs(in files: [LocalIPAFile]) -> [LocalIPAFile] {
        var groups: [String: [LocalIPAFile]] = [:]
        for file in files {
            let key = file.bundleId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !key.isEmpty else { continue }
            groups[key, default: []].append(file)
        }
        var duplicates: [LocalIPAFile] = []
        for (_, items) in groups where items.count > 1 {
            let sorted = items.sorted { a, b in
                let aHasVer = !a.version.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                let bHasVer = !b.version.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                if aHasVer && bHasVer {
                    if CatalogParser.isNewerVersion(a.version, than: b.version) { return true }
                    if CatalogParser.isNewerVersion(b.version, than: a.version) { return false }
                } else if aHasVer != bHasVer {
                    return aHasVer
                }
                if a.modifiedDate != b.modifiedDate { return a.modifiedDate > b.modifiedDate }
                return a.path < b.path
            }
            duplicates.append(contentsOf: sorted.dropFirst())
        }
        return duplicates
    }

    public func oldDuplicateLocalIPAs() -> [LocalIPAFile] {
        Self.findOldDuplicateIPAs(in: localIPAs)
    }

    public func trashOldDuplicateIPAs() {
        let old = oldDuplicateLocalIPAs()
        guard !old.isEmpty else {
            statusText = "Старых дубликатов не найдено"
            return
        }
        var freedBytes: Int64 = 0
        var removedCount = 0
        for file in old {
            let url = URL(fileURLWithPath: file.path)
            var didDelete = false
            do {
                try FileManager.default.trashItem(at: url, resultingItemURL: nil)
                didDelete = true
            } catch {
                if (try? FileManager.default.removeItem(at: url)) != nil {
                    didDelete = true
                }
            }
            if didDelete {
                freedBytes += file.fileSizeBytes
                removedCount += 1
                localIPAs.removeAll { $0.id == file.id }
                transferQueue.removeAll { $0.ipaPath == file.path }
                localIPACache.removeValue(forKey: file.path)
            }
        }
        saveLocalIPACache()
        let freedStr = ByteCountFormatter.string(fromByteCount: freedBytes, countStyle: .file)
        statusText = removedCount > 0
            ? "Удалено дубликатов: \(removedCount) (освобождено \(freedStr))"
            : "Не удалось удалить старые копии — проверьте права доступа"
    }

    /// Параллельное сканирование папки .ipa через ограниченный TaskGroup (до 4 потоков) с дисковым кэшем.
    public func scanLocalLibrary() async {
        if isScanningLibrary {
            needsRescanLibrary = true
            return
        }
        isScanningLibrary = true
        defer { isScanningLibrary = false }

        repeat {
            needsRescanLibrary = false
            let dir = downloadsDir
            let existingCache = localIPACache

            let (found, nextCache, cacheChanged) = await Task.detached(priority: .userInitiated) { () -> ([LocalIPAFile], [String: LocalIPAFile], Bool) in
                let fm = FileManager.default
                guard let urls = try? fm.contentsOfDirectory(
                    at: dir,
                    includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
                    options: [.skipsHiddenFiles]
                ) else {
                    return ([], [:], !existingCache.isEmpty)
                }

                let ipaURLs = urls.filter { $0.pathExtension.lowercased() == "ipa" }
                var foundItems: [LocalIPAFile] = []
                var next: [String: LocalIPAFile] = [:]
                var toInspect: [(url: URL, modDate: Date)] = []

                for url in ipaURLs {
                    let vals = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
                    let modDate = vals?.contentModificationDate ?? Date()
                    let size = Int64(vals?.fileSize ?? 0)

                    if let cached = existingCache[url.path],
                       cached.fileSizeBytes == size,
                       abs(cached.modifiedDate.timeIntervalSince(modDate)) < 1.0 {
                        foundItems.append(cached)
                        next[url.path] = cached
                    } else {
                        toInspect.append((url, modDate))
                    }
                }

                var changed = (next.count != existingCache.count) || !toInspect.isEmpty

                // Инспектируем новые/изменившиеся .ipa параллельно пачками по 4
                for start in stride(from: 0, to: toInspect.count, by: 4) {
                    let slice = Array(toInspect[start..<min(start + 4, toInspect.count)])
                    await withTaskGroup(of: LocalIPAFile.self) { group in
                        for entry in slice {
                            group.addTask {
                                let info = await ShellEngine.shared.inspectIPA(path: entry.url.path, checkDRM: false)
                                return LocalIPAFile(
                                    path: entry.url.path,
                                    fileName: entry.url.lastPathComponent,
                                    appName: info.name,
                                    bundleId: info.bundleId,
                                    version: info.version,
                                    minOS: info.minOS,
                                    fileSizeBytes: info.fileSizeBytes,
                                    modifiedDate: entry.modDate
                                )
                            }
                        }
                        for await item in group {
                            foundItems.append(item)
                            next[item.path] = item
                            changed = true
                        }
                    }
                }

                foundItems.sort { $0.modifiedDate > $1.modifiedDate }
                return (foundItems, next, changed)
            }.value

            localIPACache = nextCache
            localIPAs = found
            if cacheChanged {
                saveLocalIPACache()
            }
        } while needsRescanLibrary
    }

    public func moveLocalIPAToTrash(_ file: LocalIPAFile) {
        let url = URL(fileURLWithPath: file.path)
        var didDelete = false
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            didDelete = true
        } catch {
            if (try? FileManager.default.removeItem(at: url)) != nil {
                didDelete = true
            }
        }
        guard didDelete else {
            statusText = "Не удалось удалить «\(file.fileName)» — проверьте права доступа"
            return
        }
        localIPAs.removeAll { $0.id == file.id }
        transferQueue.removeAll { $0.ipaPath == file.path }
        localIPACache.removeValue(forKey: file.path)
        saveLocalIPACache()
        statusText = "Файл «\(file.fileName)» перемещён в Корзину"
    }
}

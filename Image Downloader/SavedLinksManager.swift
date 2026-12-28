//
//  SavedLinksManager.swift
//  Image Downloader
//
//  Created by 埃苯泽 on 2026/2/7.
//

import Foundation
import SwiftUI

// Saved Link Status
enum SavedLinkStatus: String, Codable, Equatable {
    case none
    case success
    case failure
}

// Saved Link Item Model
struct SavedLinkItem: Identifiable, Codable, Equatable {
    let id: UUID
    var url: String
    var timestamp: Date
    var downloaderType: String
    var status: SavedLinkStatus
    
    // Sync Metadata
    var updatedAt: Date
    var isDeleted: Bool
    var isDirty: Bool
    
    var contentKey: String?
    // Cached resource URLs from preheating
    var cachedUrls: [String]?
    
    init(url: String, downloaderType: String, status: SavedLinkStatus = .none) {
        self.id = UUID()
        self.url = url
        self.timestamp = Date()
        self.downloaderType = downloaderType
        self.status = status
        
        self.updatedAt = Date()
        self.isDeleted = false
        self.isDirty = true
        self.cachedUrls = nil
    }
    
    // Internal init for merging/syncing
    init(id: UUID, url: String, timestamp: Date, downloaderType: String, status: SavedLinkStatus, updatedAt: Date, isDeleted: Bool, isDirty: Bool, cachedUrls: [String]? = nil, contentKey: String? = nil) {
        self.id = id
        self.url = url
        self.timestamp = timestamp
        self.downloaderType = downloaderType
        self.status = status
        self.updatedAt = updatedAt
        self.isDeleted = isDeleted
        self.isDirty = isDirty
        self.cachedUrls = cachedUrls
        self.contentKey = contentKey
    }
    
    // Custom decoding for migration
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(UUID.self, forKey: .id)
        self.url = try container.decode(String.self, forKey: .url)
        self.timestamp = try container.decode(Date.self, forKey: .timestamp)
        self.downloaderType = try container.decodeIfPresent(String.self, forKey: .downloaderType) ?? "小红书图片下载器"
        self.status = try container.decodeIfPresent(SavedLinkStatus.self, forKey: .status) ?? .none
        
        // Migration: New sync fields
        self.updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt) ?? timestamp
        self.isDeleted = try container.decodeIfPresent(Bool.self, forKey: .isDeleted) ?? false
        self.isDirty = try container.decodeIfPresent(Bool.self, forKey: .isDirty) ?? true
        self.contentKey = try container.decodeIfPresent(String.self, forKey: .contentKey)
        self.cachedUrls = try container.decodeIfPresent([String].self, forKey: .cachedUrls)
    }
}

// Saved Links Manager
class SavedLinksManager: ObservableObject {
    static let shared = SavedLinksManager()
    
    @Published private(set) var items: [SavedLinkItem] = []
    
    var visibleItems: [SavedLinkItem] {
        items.filter { !$0.isDeleted }
    }
    
    // Track active downloads (transient state, not saved)
    @Published var downloadingItems: [UUID: String] = [:]
    
    private let storageKey = "savedLinks"
    private let lastSyncedKey = "savedLinksLastSyncedAt"
    private let maxItems = 500
    
    var lastSyncedAt: Date? {
        get {
            UserDefaults.standard.object(forKey: lastSyncedKey) as? Date
        }
        set {
            UserDefaults.standard.set(newValue, forKey: lastSyncedKey)
        }
    }
    
    private init() {
        loadItems()
    }
    
    // Check if a link exists and is active (not deleted)
    func hasActiveLink(url: String) -> Bool {
        return visibleItems.contains { $0.url == url }
    }

    // Add a new saved link
    @discardableResult
    func addLink(url: String, downloaderType: String) -> [SavedLinkItem] {
        return addLinks(urls: [url], downloaderType: downloaderType)
    }
    
    // Add multiple links at once
    @discardableResult
    func addLinks(urls: [String], downloaderType: String, contentKeys: [String: String] = [:]) -> [SavedLinkItem] {
        var needsSave = false
        var touchedItems: [SavedLinkItem] = []
        
        for url in urls {
            let resolvedKey = contentKeys[url]
            
            // Find all matching items (active or deleted) by URL or contentKey
            let matchingIndices = items.indices.filter { index in
                if items[index].url == url {
                    return true
                }
                if let resolvedKey, !resolvedKey.isEmpty, items[index].contentKey == resolvedKey {
                    return true
                }
                return false
            }
            
            if !matchingIndices.isEmpty {
                // Pick primary (prefer active)
                let winnerIndex = matchingIndices.first(where: { !items[$0].isDeleted }) ?? matchingIndices.first!
                var winner = items[winnerIndex]
                let wasDeleted = winner.isDeleted
                let downloaderChanged = winner.downloaderType != downloaderType
                
                // Restore if deleted
                if wasDeleted {
                    winner.isDeleted = false
                    winner.cachedUrls = nil
                }
                
                // Clear cachedUrls if downloader type changed; otherwise preserve existing cachedUrls
                if downloaderChanged {
                    logInfo("Updating saved link downloader: \(winner.downloaderType) -> \(downloaderType)")
                    winner.downloaderType = downloaderType
                    winner.cachedUrls = nil
                } else if wasDeleted {
                    logDebug("Restoring deleted link (same type): \(winner.downloaderType)")
                } else {
                    logDebug("Updating existing saved link: \(winner.url) -> \(url)")
                }
                
                // Update metadata for the winner
                winner.url = url
                winner.contentKey = resolvedKey ?? winner.contentKey
                winner.status = .none
                winner.timestamp = Date()
                winner.updatedAt = Date()
                winner.isDirty = true
                
                // Mark all OTHER matches as deleted (soft delete duplicates)
                for index in matchingIndices where index != winnerIndex {
                    if !items[index].isDeleted {
                        items[index].isDeleted = true
                        items[index].cachedUrls = nil
                        items[index].updatedAt = Date()
                        items[index].isDirty = true
                        needsSave = true
                    }
                }
                
                // Move to top
                items.remove(at: winnerIndex)
                items.insert(winner, at: 0)
                if let existingTouchedIndex = touchedItems.firstIndex(where: { $0.id == winner.id }) {
                    touchedItems.remove(at: existingTouchedIndex)
                }
                touchedItems.append(winner)
                needsSave = true
                
            } else {
                // New item
                var item = SavedLinkItem(url: url, downloaderType: downloaderType)
                item.contentKey = resolvedKey
                items.insert(item, at: 0)
                touchedItems.append(item)
                needsSave = true
            }
        }
        
        if needsSave {
            items = Array(items.prefix(maxItems))
            saveItems()
        }
        
        return touchedItems
    }
    
    // Update status for a specific item
    func updateStatus(for item: SavedLinkItem, newStatus: SavedLinkStatus) {
        if let index = items.firstIndex(where: { $0.id == item.id }) {
            items[index].status = newStatus
            items[index].updatedAt = Date()
            items[index].isDirty = true
            saveItems()
        }
    }
    
    // Update cached URLs for a specific item
    func updateCachedUrls(for item: SavedLinkItem, cachedUrls: [String]) {
        if let index = items.firstIndex(where: { $0.id == item.id }) {
            items[index].cachedUrls = cachedUrls
            items[index].updatedAt = Date()
            items[index].isDirty = true
            saveItems()
        }
    }
    
    // Soft delete a single saved link
    func deleteItem(_ item: SavedLinkItem) {
        if let index = items.firstIndex(where: { $0.id == item.id }) {
            items[index].isDeleted = true
            items[index].cachedUrls = nil
            // items[index].status = .none
            items[index].updatedAt = Date()
            items[index].isDirty = true
            saveItems()
        }
    }
    
    // Soft delete items at specific indices (from visibleItems)
    func deleteItems(at offsets: IndexSet) {
        let itemsToDelete = offsets.map { visibleItems[$0] }
        for item in itemsToDelete {
            deleteItem(item)
        }
    }
    
    // Soft delete all items
    func clearAll() {
        for index in items.indices {
            if !items[index].isDeleted {
                items[index].isDeleted = true
                items[index].cachedUrls = nil
                // items[index].status = .none
                items[index].updatedAt = Date()
                items[index].isDirty = true
            }
        }
        saveItems()
    }
    
    // Hard delete items that have been soft-deleted for more than 30 days
    func cleanupStaleDeletedItems() {
        let cutoffDate = Calendar.current.date(byAdding: .day, value: -30, to: Date()) ?? Date()
        let countBefore = items.count
        items.removeAll { $0.isDeleted && $0.updatedAt < cutoffDate }
        
        if items.count < countBefore {
            saveItems()
            logInfo("Cleaned up \(countBefore - items.count) stale saved links")
        }
    }
    
    // Fetch dirty records for sync
    func fetchDirtyRecords() -> [SavedLinkItem] {
        return items.filter { $0.isDirty }
    }
    
    // Mark records as synced
    func markAsSynced(snapshot: [UUID: Date]) {
        for index in items.indices {
            if snapshot[items[index].id] == items[index].updatedAt {
                items[index].isDirty = false
            }
        }
        saveItems()
    }
    
    // Merge remote records
    func merge(remoteRecords: [SavedLinkItem]) {
        var needsSave = false
        
        for remote in remoteRecords {
            if let index = items.firstIndex(where: { $0.id == remote.id }) {
                let local = items[index]
                if remote.updatedAt >= local.updatedAt {
                    logDebug("Merge [Update]: \(remote.id) - Local isDeleted: \(local.isDeleted) -> Remote isDeleted: \(remote.isDeleted) (Remote updatedAt: \(remote.updatedAt) >= Local: \(local.updatedAt))")
                    var merged = remote
                    merged.isDirty = false
                    if merged.url == local.url, merged.contentKey == nil, let key = local.contentKey {
                        merged.contentKey = key
                        merged.updatedAt = Date()
                        merged.isDirty = true
                    }
                    items[index] = merged
                    needsSave = true
                } else {
                    logDebug("Merge [Skip]: \(remote.id) - Remote updatedAt: \(remote.updatedAt) < Local: \(local.updatedAt)")
                }
            } else {
                logDebug("Merge [New]: \(remote.id) - isDeleted: \(remote.isDeleted)")
                var newRecord = remote
                newRecord.isDirty = false
                items.append(newRecord)
                needsSave = true
            }
        }
        
        items.sort { $0.timestamp > $1.timestamp }
        
        if needsSave {
            saveItems()
        }
    }
    
    func setDownloading(itemId: UUID, progress: String = "准备中...") {
        downloadingItems[itemId] = progress
    }
    
    func finishDownloading(itemId: UUID) {
        downloadingItems.removeValue(forKey: itemId)
    }
    
    private func loadItems() {
        guard let data = UserDefaults.standard.data(forKey: storageKey) else {
            items = []
            return
        }
        
        do {
            items = try JSONDecoder().decode([SavedLinkItem].self, from: data)
        } catch {
            logError("Failed to load saved links: \(error.localizedDescription)")
            items = []
        }
    }
    
    private func saveItems() {
        do {
            let data = try JSONEncoder().encode(items)
            UserDefaults.standard.set(data, forKey: storageKey)
        } catch {
            logError("Failed to save links: \(error.localizedDescription)")
        }
    }
}


// Date Formatting Extension & Helpers
extension SavedLinkItem {
    var formattedDate: String {
        let formatter = DateFormatter()
        let calendar = Calendar.current
        
        if calendar.isDateInToday(timestamp) {
            formatter.dateFormat = "今天 HH:mm"
        } else if calendar.isDateInYesterday(timestamp) {
            formatter.dateFormat = "昨天 HH:mm"
        } else if calendar.isDate(timestamp, equalTo: Date(), toGranularity: .year) {
            formatter.dateFormat = "MM/dd HH:mm"
        } else {
            formatter.dateFormat = "yyyy/MM/dd HH:mm"
        }
        
        return formatter.string(from: timestamp)
    }
    
    // Get a short display name for the downloader type
    var shortDownloaderName: String {
        switch downloaderType {
        case "小红书图片下载器":
            return "小红书图片"
        case "小红书实况图片下载器":
            return "小红书实况"
        case "小红书视频下载器":
            return "小红书视频"
        case "米游社图片下载器":
            return "米游社"
        case "微博图片下载器":
            return "微博"
        case "哔哩哔哩视频下载器":
            return "哔哩哔哩"
        case "Pixiv 插画下载器":
            return "Pixiv 插画"
        case "Pixiv 动图下载器":
            return "Pixiv 动图"
        case "Twitter (X) 图片下载器":
            return "Twitter (X) 图片"
        case "Twitter (X) 视频下载器":
            return "Twitter (X) 视频"
        default:
            return downloaderType
        }
    }
}

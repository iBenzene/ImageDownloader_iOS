//
//  SavedLinksSyncManager.swift
//  Image Downloader
//
//  Created by 埃苯泽 on 2026/2/7.
//

import Foundation
import SwiftUI

// API Request/Response Models
struct SavedLinksSyncRequest: Codable {
    let records: [SavedLinkItemAPI]
}

struct SavedLinksSyncResponse: Codable {
    let records: [SavedLinkItemAPI]
    let syncedAt: String
    var cursor: String? = nil
}

// API representation of SavedLinkItem
struct SavedLinkItemAPI: Codable {
    let id: UUID
    let url: String
    let downloader: String
    let status: String
    let created_at: String
    let updated_at: String
    let is_deleted: Bool
    let metadata: [String: String]?
    let content_key: String?
    let cached_urls: [String]?
    
    init(from item: SavedLinkItem) {
        self.id = item.id
        self.url = item.url
        self.downloader = item.downloaderType
        self.status = item.status.rawValue
        self.created_at = ISO8601DateFormatter.string(from: item.timestamp, timeZone: TimeZone(secondsFromGMT: 0)!, formatOptions: [.withInternetDateTime, .withFractionalSeconds])
        self.updated_at = ISO8601DateFormatter.string(from: item.updatedAt, timeZone: TimeZone(secondsFromGMT: 0)!, formatOptions: [.withInternetDateTime, .withFractionalSeconds])
        self.is_deleted = item.isDeleted
        self.metadata = nil
        self.content_key = item.contentKey
        self.cached_urls = item.cachedUrls
    }
    
    func toLocalItem() -> SavedLinkItem {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        
        let timestampDate = formatter.date(from: created_at) ?? Date()
        let updatedAtDate = formatter.date(from: updated_at) ?? Date()
        let parsedStatus = SavedLinkStatus(rawValue: status) ?? .none
        
        if is_deleted {
            logDebug("Parsing Remote Item: \(id) - URL: \(url.prefix(20))... - is_deleted: \(is_deleted), updated_at: \(updated_at)")
        }
        
        return SavedLinkItem(
            id: id,
            url: url,
            timestamp: timestampDate,
            downloaderType: downloader,
            status: parsedStatus,
            updatedAt: updatedAtDate,
            isDeleted: is_deleted,
            isDirty: false,
            cachedUrls: cached_urls,
            contentKey: content_key
        )
    }
}

class SavedLinksSyncManager: ObservableObject {
    static let shared = SavedLinksSyncManager()
    
    @AppStorage("serverUrl") private var serverUrl: String = ""
    @AppStorage("serverToken") private var serverToken: String = ""
    
    @Published private(set) var progress: SyncProgress?

    var isSyncing: Bool { progress?.isActive == true }
    
    private init() {}
    
    @MainActor func sync() async {
        guard !isSyncing else { return }
        guard !serverUrl.isEmpty, !serverToken.isEmpty else {
            logWarn("SavedLinks Sync skipped: Missing backend URL or Token")
            return
        }
        
        progress = .syncing
        defer {
            if isSyncing { progress = nil }
        }
        
        logDebug("Starting SavedLinks Sync...")
        
        let dirtyItems = SavedLinksManager.shared.fetchDirtyRecords()
        let apiItems = dirtyItems.map { SavedLinkItemAPI(from: $0) }
        
        let requestBody = SavedLinksSyncRequest(records: apiItems)
        
        let baseUrl = serverUrl.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let endpoint = "\(baseUrl)/v1/saved-links/sync"
        
        guard var components = URLComponents(string: endpoint) else {
            logWarn("SavedLinks Sync failed: Invalid URL")
            return
        }
        
        let token = serverToken
        let cursorKey = syncCursorKey(endpoint: endpoint, token: token)
        var queryItems = [URLQueryItem(name: "token", value: token)]
        
        let incrementalSync = UserDefaults.standard.object(forKey: "incrementalSync") as? Bool ?? true
        if incrementalSync, let cursor = UserDefaults.standard.string(forKey: cursorKey) {
            queryItems.append(URLQueryItem(name: "cursor", value: cursor))
        } else if !incrementalSync {
            logDebug("Performing full SavedLinks sync (Incremental sync disabled)")
        }
        
        components.queryItems = queryItems
        
        guard let url = components.url else { return }
        
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        
        do {
            request.httpBody = try JSONEncoder().encode(requestBody)
        } catch {
            logWarn("SavedLinks Sync failed: Failed to encode body - \(error.localizedDescription)")
            return
        }
        
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            
            guard let httpResponse = response as? HTTPURLResponse else {
                logWarn("SavedLinks Sync failed: Invalid response")
                return
            }
            
            if httpResponse.statusCode != 200 {
                if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let errorMessage = json["error"] as? String {
                    logError("SavedLinks Sync failed: Backend error - \(errorMessage)")
                } else {
                    logError("SavedLinks Sync failed: HTTP \(httpResponse.statusCode)")
                }
                return
            }
            
            let syncResponse = try JSONDecoder().decode(SavedLinksSyncResponse.self, from: data)
            
            logDebug("Pulled \(syncResponse.records.count) records from remote. SyncedAt: \(syncResponse.syncedAt)")
            
            let remoteRecords = syncResponse.records.map { $0.toLocalItem() }
            
            guard baseUrl == serverUrl.trimmingCharacters(in: CharacterSet(charactersIn: "/")),
                  token == serverToken else { return }

            let pushed = Dictionary(dirtyItems.map { ($0.id, $0.updatedAt) }, uniquingKeysWith: max)
            SavedLinksManager.shared.markAsSynced(snapshot: pushed)
            SavedLinksManager.shared.merge(remoteRecords: remoteRecords)
            UserDefaults.standard.set(syncResponse.cursor, forKey: cursorKey)

            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let newSyncedAt = formatter.date(from: syncResponse.syncedAt) {
                SavedLinksManager.shared.lastSyncedAt = newSyncedAt
            }
            
            if apiItems.count > 0 || remoteRecords.count > 0 {
                logInfo("SavedLinks Sync Completed. Pushed: \(apiItems.count), Pulled: \(remoteRecords.count)")
            } else {
                logDebug("SavedLinks Sync Completed. No changes detected.")
            }

            progress = .completed(sent: apiItems.count, received: remoteRecords.count, at: .now)
        } catch {
            logError("SavedLinks Sync failed: \(error.localizedDescription)")
        }
    }
}

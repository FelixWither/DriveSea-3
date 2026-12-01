//
//  FileCache.swift
//  DriveSea 3
//
//  Created by FelixWither on 2026/12/1.
//

import Foundation

final class FileCache {
	final class Entry {
		let repoID: String
		let serverPath: String
		let fileID: String
		let size: Int64
		var downloaded: Int64 = 0
		var isComplete: Bool
		var lastAccess = Date()

		init(repoID: String, serverPath: String, fileID: String, size: Int64) {
			self.repoID = repoID
			self.serverPath = serverPath
			self.fileID = fileID
			self.size = size
			self.isComplete = (size == 0)
		}
	}
	
	private let lock = NSLock()
	private var entries: [String: Entry] = [:]
	// fileID: Entry info
	private var downloading: Set<String> = []
	// The set of paths of downloading items
	private let root: URL
	
	init(root: URL) { 
		self.root = root
	}
	
	func cachePath(repoID: String, fileID: String) -> String {
		root.appendingPathComponent(repoID)
			.appendingPathComponent(fileID)
			.path
	}
	
	// Make sure the path to entry is there
	// Also, return the entry info
	// If not there, create the info and return
	func entry(repoID: String, serverPath: String, fileID: String, size: Int64) -> Entry {
		lock.lock(); defer { lock.unlock() }
		
		if let existing = entries[fileID] { return existing }
		let entry = Entry(repoID: repoID, serverPath: serverPath, fileID: fileID, size: size)
		entries[fileID] = entry
		try? FileManager.default.createDirectory(
			at: root.appendingPathComponent(repoID), withIntermediateDirectories: true)
		return entry
	}
	
	func markAccessed(_ fileID: String) {
		lock.lock(); entries[fileID]?.lastAccess = Date(); lock.unlock()
	}
	
	func downloadedBytes(_ fileID: String) -> (downloaded: Int64, complete: Bool) {
		lock.lock(); defer { lock.unlock() }
		guard let entry = entries[fileID] else { return (0, false) }
		return (entry.downloaded, entry.isComplete)
	}
	
	func addToDownloaded(fileID: String, bytes: Int64) {
		lock.lock()
		if let entry = entries[fileID] {
			entry.downloaded = max(entry.downloaded, bytes)
			if entry.downloaded >= entry.size { 
				entry.isComplete = true
			}
		}
		lock.unlock()
	}
	
	func ensureDownloaded(_ entry: Entry, token: String) {
		lock.lock()
		guard !entry.isComplete, !downloading.contains(entry.fileID) else {
			lock.unlock(); return
		}
		
		downloading.insert(entry.fileID)
		lock.unlock()
		
		FileDownloader.download(entry: entry, cache: self, token: token) {
			self.lock.lock()
			self.downloading.remove(entry.fileID)
			self.lock.unlock()
		}
	}
}

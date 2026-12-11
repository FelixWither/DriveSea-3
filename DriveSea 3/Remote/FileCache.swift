//
//  FileCache.swift
//  DriveSea 3
//
//  Created by FelixWither on 2026/12/1.
//

import Foundation

final class FileCache {
	final class Entry {
		let key: String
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
			self.key = repoID + "/" + serverPath
			self.fileID = fileID
			self.size = size
			self.isComplete = (size == 0)
		}
	}
	
	final class FileHandleContext {
		let entry: FileCache.Entry
		let fd: Int32
		
		init(entry: FileCache.Entry, fd: Int32) {
			self.entry = entry
			self.fd = fd
		}
	}
	
	private let lock = NSLock()
	private var entries: [String: Entry] = [:]
	// fileID: Entry info
	private var downloading: Set<String> = []
	// The set of paths of downloading items
	private var downloaded: Set<String> = []
	private let root: URL
	
	init(root: URL) { 
		self.root = root
	}
	
	func cachePath(repoID: String, serverPath: String) -> String {
		let components = serverPath.split(separator: "/").map(String.init)
		let safe = components.map { part in
			part.replacingOccurrences(of: ":", with: "_")
		}
		
		return safe.reduce(root.appendingPathComponent(repoID)) { accumulated, part in
			accumulated.appendingPathComponent(part)
		}.path
	}
	
	// Make sure the path to entry is there
	// Also, return the entry info
	// If not there, create the info and return
	func entry(repoID: String, serverPath: String, fileID: String, size: Int64) -> Entry {
		lock.lock(); defer { lock.unlock() }
		
		let entry = Entry(repoID: repoID, serverPath: serverPath, fileID: fileID, size: size)
		if let existing = entries[entry.key] {
			existing.lastAccess = Date()
			return existing
		}
		
		entries[entry.key] = entry
		
		let parent = (cachePath(repoID: repoID, serverPath: serverPath) as NSString).deletingLastPathComponent
		try? FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
		return entry
	}
	
	func markAccessed(_ entry: Entry) {
		lock.lock()
		entries[entry.key]?.lastAccess = Date()
		lock.unlock()
	}
	
	// An simplified version of downloadedBytes, avoided the need of creating an Entry
	func downloadedBytes(repoID: String, serverPath: String) -> (downloaded: Int64, complete: Bool)? {
		lock.lock(); defer { lock.unlock() }
		guard let entry = entries[repoID + "/" + serverPath] else { return nil }
		return (entry.downloaded, entry.isComplete)
	}
	
	func downloadedBytes(_ entry: Entry) -> (downloaded: Int64, complete: Bool) {
		lock.lock(); defer { lock.unlock() }
		guard let entry = entries[entry.key] else { return (0, false) }
		return (entry.downloaded, entry.isComplete)
	}
	
	private func directoryKey(repoID: String, serverPath: String) -> String {
		let parts = serverPath.split(separator: "/").map(String.init)
		return ([repoID] + parts).joined(separator: "/")
	}
	
	private func markDownloadedAncestors(of entry: Entry) {
		downloaded.insert(directoryKey(repoID: entry.repoID, serverPath: ""))
		
		let components = entry.serverPath.split(separator: "/").map(String.init).dropLast()
		_ = components.reduce("") { accumulated, part in
			let next = accumulated.isEmpty ? part : accumulated + "/" + part
			downloaded.insert(directoryKey(repoID: entry.repoID, serverPath: next))
			return next
		}
	}
	
	func hasCacheContent(repoID: String, serverPath: String) -> Bool {
		lock.lock(); defer { lock.unlock() }
		return downloaded.contains(directoryKey(repoID: repoID, serverPath: serverPath))
	}
	
	func addToDownloaded(_ entry: Entry, bytes: Int64) {
		lock.lock()
		if let entry = entries[entry.key] {
			entry.downloaded = max(entry.downloaded, bytes)
			if entry.downloaded >= entry.size { 
				entry.isComplete = true
				markDownloadedAncestors(of: entry)
			}
		}
		lock.unlock()
	}
	
	func ensureDownloaded(_ entry: Entry, token: String) {
		lock.lock()
		guard !entry.isComplete, !downloading.contains(entry.key) else {
			lock.unlock(); return
		}
		
		downloading.insert(entry.key)
		lock.unlock()
		
		FileDownloader.download(entry: entry, cache: self, token: token) {
			self.lock.lock()
			self.downloading.remove(entry.key)
			self.lock.unlock()
		}
	}
}

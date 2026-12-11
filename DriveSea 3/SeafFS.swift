//
//  SeafFS.swift
//  DriveSea 3
//
//  Created by FelixWither on 2026/11/17.
//

import Foundation

final class SeafFS: NSObject {
	private let lock = NSLock()
	private var spaceTimer: DispatchSourceTimer?
	
	// MARK: - 3-Tier TOC caching
	// Repo name → Repo UUID
	private var repoIndex: [String: String] = [:]
	// repoIndex["My Libraries/Repo_Name"] → repo uuid
	
	// Path → Entries under the path
	private var dirCache: [String: (oid: String?, loadedAt: Date, items: [String])] = [:]
	// dirCache["My Libraries/PrivateLib"] → ["12315", "Books", "CodeLib", ...]
	
	// Path to file → File attributes
	private var entryCache: [String: DirInfo] = [:]
	// entryCache["My Libraries/PrivateLib/a.pdf"] → DirInfo(type:"file", id:"…", size:2341233, mtime:…)
	
	private var loading: Set<String> = []
	// File list for files that are loading
	
	private let fetchQueue = DispatchQueue(label: "drivesea.fetch", qos: .utility)
	var volume: GMUserFileSystem?
	// For assigning a pointer to volume, so we can trigger refresh.
	
	private static let systemProbeNames: Set<String> = [
		".Trashes", ".fseventsd", ".Spotlight-V100", ".TemporaryItems",
		".DS_Store", ".localized", ".hidden", ".VolumeIcon.icns", ".background"
	]
	
	private struct DirectoryTarget {
		let repositoryID: String
		let innerPath: String
	}
	
	private static let cacheLifetime: TimeInterval = 30
	private let fileCache = FileCache(root: URL(filePath: "/Volumes/RamDisk/DriveseaCache"))
	// TODO: Replace this with adjustable root folder
	
	// MARK: - Private helper functions
	private func normalizeKey(_ path: String?) -> String {
		let p = (path ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "/"))
		// Remove the "/" at the both ends of String
		return p.precomposedStringWithCanonicalMapping
		// Normalize the String, see Wiki
	}
	
	private func fullPath(of name: String, under path: String) -> String {
		path.isEmpty ? name : path + "/" + name
	}
	
	private func isSystemProbe(_ path: String) -> Bool {
		guard let name = path.split(separator: "/").last.map(String.init) else { return false }
		return Self.systemProbeNames.contains(name) || name.hasPrefix("._")
	}
	
	private func libraryType(forGroup groupName: String) -> LibraryType? {
		switch groupName {
		case "My Libraries":       return .mine
		case "Shared with me":     return .shared
		case "Shared with groups": return .group
		default:                   return nil
		}
	}
	
	private func finishLoading(_ path: String) {
		lock.lock()
		loading.remove(path)
		lock.unlock()
	}
	
	//MARK: - Private helper functions: Populating directory and file attributes
	private func dirAttrs() -> [AnyHashable: Any]{
		var attrs: [AnyHashable: Any] = [:]
		attrs[FileAttributeKey.type] = FileAttributeType.typeDirectory
		attrs[FileAttributeKey.modificationDate] = Date()
		attrs[FileAttributeKey.posixPermissions] = NSNumber(value: 0o755)
		attrs[FileAttributeKey.size] = NSNumber(value: 0)
		return attrs
	}
	
	private func fileAttrs(of entry: DirInfo) -> [AnyHashable: Any]{
		var attrs: [AnyHashable: Any] = [:]
		attrs[FileAttributeKey.type] = FileAttributeType.typeRegular
		attrs[FileAttributeKey.posixPermissions] = NSNumber(value: 0o644)
		attrs[FileAttributeKey.size] = NSNumber(value: entry.size ?? 0)
		attrs[FileAttributeKey.modificationDate] = Date(timeIntervalSince1970: TimeInterval(entry.mtime ?? 0))
		return attrs
	}
	
	private func fetchAccountSpace() {
		guard let credential = SessionStore.shared.token else { return }
		NetworkAPI.AccountSpace(credential: credential) { result in
			switch result {
			case .success(let space):
				SessionStore.shared.accountSpace = space
			case .failure(let failure):
				NSLog("[DriveSea] Failed to get free space on Seafile, reason: %@", String(describing: failure))
			}
		}
	}
	
	//MARK: - Storing libraries, entries
	private func storeLibraries (_ libraries: LibraryList, underGroup groupName: String) {
		var repoNames: [String] = []
		// dirCache["My Libraries"] → ["PrivateLib", "Shared", "FileSecureVault", ...]
		// repoNames is for subdirectories, like ["PrivateLib", "Shared", "FileSecureVault", ...]

		lock.lock()
		for library in libraries {
			let repoName = library.name
			repoNames.append(repoName)
			
			let entryPath = fullPath(of: repoName, under: groupName)
			repoIndex[entryPath] = library.id
			
			// Directories attribute list under the repo folder
			entryCache[entryPath] = DirInfo(type: "dir",
											name: repoName,
											id: library.id,
											size: library.size,
											mtime: library.mtime,
											permission: library.permission)
		}
		// Directories list under the repo folder
		dirCache[groupName] = (oid: nil, loadedAt: Date(), items: repoNames)
		lock.unlock()
		
		try? volume?.invalidateItem(atPath: groupName)
	}
	
	private func storeEntries (_ entries: [DirInfo], at path: String, oid: String?) {
		var entryNames: [String] = []
		
		lock.lock()
		for entry in entries {
			entryNames.append(entry.name)
			entryCache[fullPath(of: entry.name, under: path)] = entry
		}
		dirCache[path] = (oid: oid, loadedAt: Date(), items: entryNames)
		lock.unlock()
		
		try? volume?.invalidateItem(atPath: path)
	}
	
	// MARK: - Retriving repo UUID from cache for network fetching
	private func resolveRepository (for path: String) -> DirectoryTarget?{
		let components = path.split(separator: "/").map(String.init)
		// Split path into [String]
		guard components.count >= 2 else { return nil }
		// Must have more than 2 elements to be enough for fecthing directories
		// under the repository
		// e.g. My Libraries/PrivateLib
		
		let repositoryPath = components.prefix(2).joined(separator: "/")
		
		lock.lock()
		let repositoryID = repoIndex[repositoryPath]
		lock.unlock()
		
		guard let repositoryID else { return nil }
		
		let innerPath = "/" + components.dropFirst(2).joined(separator: "/")
		
		return DirectoryTarget(repositoryID: repositoryID, innerPath: innerPath)
	}
	
	//MARK: - Schedule a fetch
	private func scheduleFetch(_ path: String) {
		let credential = SessionStore.shared.token ?? ""
		
		if let libraryType = libraryType(forGroup: path) {
			NetworkAPI.ListLibraries(for: libraryType, credential: credential) { [weak self] result in
				guard let self else { return }
				defer { self.finishLoading(path) }

				switch result {
				case .success(let libraries):
					self.storeLibraries(libraries, underGroup: path)
				case .failure(let error):
					NSLog("[DriveSea] listLibraries %@ failed: %@", path, String(describing: error))
					// TODO: Move log info into i18n file
				}
			}
			return
		}
//		NSLog("%@ -> %@", path, String(describing: libraryType(forGroup: path)))
		
		guard let target = resolveRepository(for: path) else {
			NSLog("[DriveSea] cannot resolve repository for %@", path)
			finishLoading(path)
			return
		}
		
		lock.lock()
		let cachedOid = dirCache[path]?.oid
		lock.unlock()
		
		NetworkAPI.ListDirs(for: target.repositoryID, path: target.innerPath, oid: cachedOid, credential: credential) {
			[weak self] result in
			guard let self else { return }
			defer { self.finishLoading(path) }
			
			switch result {
			case .success(let entries):
				switch entries{
				case .entries(let oid, let dirList):
					self.storeEntries(dirList, at: path, oid: oid)
				case.unchanged:
					lock.lock()
					self.dirCache[path]?.loadedAt = Date()
					lock.unlock()
				}
			case.failure(let error):
				NSLog("[DriveSea] listDirectories %@ failed: %@", path, String(describing: error))
			}
		}
	}
	
	// MARK: - Overriding FS operations
	
	override func willMount() {
		fetchAccountSpace()
		let timer = DispatchSource.makeTimerSource(queue: .main)
		timer.schedule(deadline: .now() + 60, repeating: 60)
		timer.setEventHandler { [weak self] in self?.fetchAccountSpace() }
		timer.resume()
		spaceTimer = timer
	}
	
	override func willUnmount() {
		spaceTimer?.cancel()
		spaceTimer = nil
	}
	
	override func attributesOfItem(atPath path: String!, userData: Any!) throws -> [AnyHashable: Any] {
		let path = normalizeKey(path)
		if isSystemProbe(path) { throw NSError(posixErrorCode: ENOENT) }

		if path.isEmpty || ["My Libraries", "Shared with me", "Shared with groups"].contains(path) {
			return dirAttrs()
		}

		lock.lock()
		let entry = entryCache[path]
		lock.unlock()

		guard let entry else { 
			let parent = (path as NSString).deletingLastPathComponent
			guard !parent.isEmpty else { throw NSError(posixErrorCode: ENOENT) }
			
			lock.lock()
			let shouldFetch = !loading.contains(parent)
			if shouldFetch { loading.insert(parent) }
			lock.unlock()
			if shouldFetch { scheduleFetch(parent) }
			throw NSError(posixErrorCode: ENOENT)
		}

		return entry.type == "dir" ? dirAttrs() : fileAttrs(of: entry)
	}

	override func contentsOfDirectory(atPath path: String!) throws -> [Any] {
		let path = normalizeKey(path)

		// MARK: For ROOT
		if path.isEmpty {
			return ["My Libraries", "Shared with me", "Shared with groups"]
		}

		// MARK: For Other directories
		// Critical Section //
		lock.lock()
		
		// STEP1: Is the path is under loading?
		let busy = loading.contains(path)
		
		if let names = dirCache[path] {
			let isStale = Date().timeIntervalSince(names.loadedAt) >= Self.cacheLifetime
			var needFetch = false
			if isStale, !busy {
				loading.insert(path)
				needFetch = true
			}
			lock.unlock()
			if needFetch { scheduleFetch(path) }
			return names.items
		}
		// STEP2: Is there is a cache hit?
		// A: YES, CAN UNWRAP
		// If we can unwrap, it is a **Cache Hit**, return and unlock
		
		// B: NO, CANNOT UNWRAP
		// NO HIT, CALL THE FETCH, GO STEP3
		
		
		if !busy { loading.insert(path) }
		// STEP3: If not loading, add this path to loading
		
		lock.unlock()
		// Critical Section //

		// Cache Miss
		if !busy { scheduleFetch(path) }
		return []
	}

	override func attributesOfFileSystem(forPath path: String!) throws -> [AnyHashable: Any] {
		var attrs: [AnyHashable: Any] = [:]
		attrs[FileAttributeKey(rawValue: kGMUserFileSystemVolumeNameKey)] = "DriveSea"
		guard let accountSpace = SessionStore.shared.accountSpace else {
			attrs[FileAttributeKey.systemSize] = NSNumber(value: 1 << 30)       // 1 GB 占位
			attrs[FileAttributeKey.systemFreeSize] = NSNumber(value: 1 << 30)
			return attrs
		}
		let total = accountSpace.total > 0 ? accountSpace.total : (1 << 40)
		attrs[FileAttributeKey.systemSize] = NSNumber(value: total)
		attrs[FileAttributeKey.systemFreeSize] = NSNumber(value: max(0, total - accountSpace.usage))
		return attrs
	}
	
	override func openFile(atPath path: String!, mode: Int32, userData: AutoreleasingUnsafeMutablePointer<AnyObject?>!) throws {
		guard mode & (O_WRONLY | O_RDWR) == 0 else { throw NSError(posixErrorCode: EROFS) }
		// Read-only in Phase 2
		
		let key = normalizeKey(path)
		lock.lock()
		let info = entryCache[key]
		lock.unlock()
		guard let info, let target = resolveRepository(for: key) else {
			throw NSError(posixErrorCode: ENOENT)
		}
		
		let entry = fileCache.entry(repoID: target.repositoryID, serverPath: target.innerPath, fileID: info.id, size: info.size ?? 0)
		let fd = open(fileCache.cachePath(repoID: entry.repoID, serverPath: entry.serverPath), O_RDWR | O_CREAT, 0o644)
		guard fd >= 0 else { throw NSError(posixErrorCode: errno) }
		// FUSE will pass us a userData pointer for storing data we need
		// pass it a context, we can access in other places have userData pointer
		userData.pointee = FileCache.FileHandleContext(entry: entry, fd: fd)
	}
	
	override func readFile(atPath path: String!, userData: Any!, buffer: UnsafeMutablePointer<Int8>!, size: Int, offset: off_t, error: NSErrorPointer) -> Int32 {
		guard let ctx = userData as? FileCache.FileHandleContext else {
			error?.pointee = NSError(posixErrorCode: EBADF)
			return -1
		}
		
		fileCache.ensureDownloaded(ctx.entry, token: SessionStore.shared.token ?? "")
		
		// offset: read offset, size: read how much size
		var isReady: Bool { ctx.entry.isComplete ||
			(offset + Int64(size)) <= fileCache.downloadedBytes(ctx.entry).downloaded }
		let deadline = Date().addingTimeInterval(5)
		
		while !isReady && Date() < deadline {
			usleep(100_000)
		}
		
		guard isReady else {
			error?.pointee = NSError(posixErrorCode: EIO)
			return -1
		}
		
		let readBytes = pread(ctx.fd, buffer, size, offset)
		
		guard readBytes >= 0 else {
			error?.pointee = NSError(posixErrorCode: errno)
			return -1
		}
		
		return Int32(readBytes)
	}
	
	override func releaseFile(atPath path: String!, userData: Any!) {
		guard let ctx = userData as? FileCache.FileHandleContext else {
			return
		}
		
		fileCache.markAccessed(ctx.entry)
		
		close(ctx.fd)
	}
	
	override func extendedAttributesOfItem(atPath path: Any!) throws -> [Any] {
		[ "com.drivesea.state" ]
	}

	override func value(ofExtendedAttribute name: String!, ofItemAtPath path: String!,
						position: off_t) throws -> Data {
		guard name == "com.drivesea.state" else { throw NSError(posixErrorCode: ENOATTR) }
		
		let normalizedKey = normalizeKey(path)
		
		lock.lock()
		let entry = entryCache[normalizedKey]
		lock.unlock()
		
		// Root/group
		guard let target = resolveRepository(for: normalizedKey) else {
			return Data("todo".utf8)
		}
		
		// Directories under repo
		if entry?.type == "dir" {
			let cacheStatus = fileCache.hasCacheContent(repoID: target.repositoryID, serverPath: target.innerPath) ? "partial" : "todo"
			return Data(cacheStatus.utf8)
		}
		
		// Files under repo/directories
		guard let downloaded = fileCache.downloadedBytes(repoID: target.repositoryID, serverPath: target.innerPath)
		else { return Data("todo".utf8) }
		
		let state = downloaded.complete
					? "done"
					: (downloaded.downloaded > 0 ? "downloading" : "todo")
		return Data(state.utf8)
	}
	
	override func setExtendedAttribute(_ name: String!, ofItemAtPath path: String!,
									   value: Data!, position: off_t, options: Int32) throws {
		if name == "com.apple.FinderInfo" { return }     // 吞掉，不报错
		throw NSError(posixErrorCode: ENOTSUP)
	}
}

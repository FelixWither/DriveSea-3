//
//  FileDownloader.swift
//  DriveSea 3
//
//  Created by FelixWither on 2026/12/1.
//

import Foundation

final class FileDownloader {
	static let chunkSize: Int64 = 4 * 1024 * 1024
	
	static func download(entry: FileCache.Entry, cache: FileCache, token: String,
						 finished: @escaping () -> Void) {
		NetworkAPI.FileDownloadLink(for: entry.repoID, path: entry.serverPath,
									credential: token) { result in
			switch result {
			case let .success(url):
				fetchChunks(entry: entry, cache: cache, url: url, finished: finished)
			case let .failure(error):
				NSLog("[DriveSea] download link failed: %@", String(describing: error))
				finished()
			}
		}
	}
	
	private static func fetchChunks(entry: FileCache.Entry, cache: FileCache, url: URL,
									finished: @escaping () -> Void) {
		let (start, _) = cache.downloadedBytes(entry.fileID)
		guard start < entry.size else { finished(); return }
		
		let end = min(start + chunkSize, entry.size) - 1
		
		NetworkManager.shared.downloadChunk(url, range: start...end) { result in
			switch result{
			case .success(let data):
				let path = cache.cachePath(repoID: entry.repoID, fileID: entry.fileID)
				let fd = open (path, O_WRONLY | O_CREAT, 0o644)
				guard fd >= 0 else {
					NSLog("[DriveSea] open cache file failed: %s", strerror(errno))
					finished()
					return
				}
				
				defer { close(fd) }
				
				let written = data.withUnsafeBytes { rawBuffer in
					pwrite(fd, rawBuffer.baseAddress, data.count, off_t(start))
				}
				
				guard written == data.count else {
					NSLog("[DriveSea] pwrite %lld failed: %s", start, strerror(errno))
					finished()
					return
				}
				
				cache.addToDownloaded(fileID: entry.fileID, bytes: start + Int64(data.count))
				fetchChunks(entry: entry, cache: cache, url: url, finished: finished)
				
			case .failure(let error):
				NSLog("[DriveSea] chunk %lld-%lld failed: %@", start, end, String(describing: error))
				finished()
			}
		}
	}
}

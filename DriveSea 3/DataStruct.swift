//
//  DataStruct.swift
//  DriveSea 3
//
//  Created by FelixWither on 2025/1/5.
//

import Foundation

struct User: JSONCodable {
	var username: String
	var password: String
}

struct AuthResponse: Codable {
	let token: String
}

struct AccountSpace: Decodable {
	let total: Int64
	let usage: Int64
}

struct LibraryInfo: Codable {
	let ownerContactEmail: String
	let ownerName: String
	let owner: String
	let modifierEmail: String
	let modifierContactEmail: String
	let modifierName: String
	let name: String
	let id: String
	let permission: String
	let virtual: Bool?
	let mtime: Int64
	let mtimeRelative: String
	let encrypted: Bool
	let version: Int
	let headCommitId: String
	let root: String
	let type: String
	let salt: String
	let sizeFormatted: String
	let size: Int64
	let groupName: String?
	let shareType: String?
	let isAdmin: Bool?
	
	enum CodingKeys: String, CodingKey {
		case ownerContactEmail = "owner_contact_email"
		case ownerName = "owner_name"
		case owner
		case modifierEmail = "modifier_email"
		case modifierContactEmail = "modifier_contact_email"
		case modifierName = "modifier_name"
		case name
		case id
		case permission
		case virtual
		case mtime
		case mtimeRelative = "mtime_relative"
		case encrypted
		case version
		case headCommitId = "head_commit_id"
		case root
		case type
		case salt
		case sizeFormatted = "size_formatted"
		case size
		case groupName = "group_name"
		case shareType = "share_type"
		case isAdmin = "is_admin"
	}
}

enum LibraryType: String {
	case mine = "mine"
	case shared = "shared"
	case group = "group"
	case org = "org"
	case all
}

struct DirInfo: Decodable {
	let type: String        // "file" / "dir"
	let name: String
	let id: String          // file id / dir 对象 id（P2 缓存 key 用它）
	let size: Int64?        // 只有文件有
	let mtime: Int64?       // Unix 秒
	let permission: String? // P4 写权限判断用
}

enum DirFetchResult {
	case unchanged(oid: String?)
	case entries(oid: String?, dirList: DirList)
}

typealias LibraryList = [LibraryInfo]
typealias DirList = [DirInfo]

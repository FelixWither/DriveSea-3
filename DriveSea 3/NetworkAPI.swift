//
//  NetworkAPI.swift
//  DriveSea 3
//
//  Created by FelixWither on 2025/1/5.
//

import Foundation

typealias DecodedResult <T: Decodable> = Result<T, Error>
typealias DecodedResultHandler <T: Decodable> = (DecodedResult<T>) -> Void

class NetworkAPI{
	static func Login(user: User, completion: @escaping (Result<AuthResponse, Error>) -> Void){
		NetworkManager.shared.login(user: user) { result in
			HandleResult(result, completion: completion)
		}
	}
	
	static func ListLibraries(for libType: LibraryType, credential: String, 
							  completion: @escaping (Result<LibraryList, Error>) -> Void) {
		NetworkManager.shared.listLibraries(for: libType, credential: credential) { result in
			HandleResult(result, completion: completion)
		}
	}
	
	static func ListDirs(for repoUUID: String, path: String, oid: String?, credential:String, completion: @escaping (Result<DirFetchResult, Error>) -> Void) {
		NetworkManager.shared.listDirs(for: repoUUID, path: path, oid: oid, credential: credential) { result in
			switch result {
			case let .success(result):
				ParseDirResponse(result.data, oid: result.oid) { parsedResult in
					DispatchQueue.main.async {
						completion(parsedResult)
					}
				}
			case let .failure(error):
				DispatchQueue.main.async {
					completion(.failure(error))
				}
			}
		}
	}
	
	static func FileDownloadLink(for repoUUID: String, path: String, credential: String,
								 completion: @escaping (Result<URL, Error>) -> Void) {
		NetworkManager.shared.fileDownloadLink(for: repoUUID, path: path, credential: credential) { result in
			HandleResult(result, completion: completion)
		}
	}
	
	static func AccountSpace(credential: String, completion: @escaping (Result<AccountSpace, Error>) -> Void) {
		NetworkManager.shared.accountSpace(credential: credential) { result in
			HandleResult(result, completion: completion)
		}
	}
	
	private static func HandleResult <T: Decodable>(_ result: NetworkRequestResult, completion: @escaping DecodedResultHandler<T>) {
		switch result{
		case let .success(data):
			ParseData(data) { parsedResult in
				DispatchQueue.main.async {
					completion(parsedResult)
				}
			}
		case let .failure(error):
			DispatchQueue.main.async {
				completion(.failure(error))
			}
		}
	}
	
	
	private static func ParseData <T: Decodable>(_ data: Data, completion: @escaping (Result<T, Error>) -> Void) {
		DispatchQueue.global(qos: .userInitiated).async {
			do {
				let decodedData = try JSONDecoder().decode(T.self, from: data)
				completion(.success(decodedData))
			} catch {
				let parseError = NSError(
					domain: "NetworkAPIError",
					code: 0,
					userInfo: [NSLocalizedDescriptionKey: "\(NSLocalizedString("Data_Parse_Failed", comment: "")) \(error.localizedDescription)"]
				)
				completion(.failure(parseError))
			}
		}
	}
	
	private static func ParseDirResponse(_ data: Data, oid: String?,
										 completion: @escaping (Result<DirFetchResult, Error>) -> Void) {
		DispatchQueue.global(qos: .userInitiated).async {
			do {
				let body = data.drop { $0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09 }
				guard let first = body.first else {
					throw NSError(domain: "NetworkAPIError", code: 0,
								  userInfo: [NSLocalizedDescriptionKey: "Empty directory response"])
				}

				if first == UInt8(ascii: "\"") {
					let status = try JSONDecoder().decode(String.self, from: data)
					guard status == "uptodate" else {
						throw NSError(domain: "NetworkAPIError", code: 0,
									  userInfo: [NSLocalizedDescriptionKey: "Unexpected response: \(status)"])
					}
					completion(.success(.unchanged(oid: oid)))
				} else {
					let dirs = try JSONDecoder().decode(DirList.self, from: data)
					completion(.success(.entries(oid: oid, dirList: dirs)))
				}
			} catch {
				let parseError = NSError(
					domain: "NetworkAPIError",
					code: 0,
					userInfo: [NSLocalizedDescriptionKey: "\(NSLocalizedString("Data_Parse_Failed", comment: "")) \(error.localizedDescription)"]
				)
				completion(.failure(parseError))
			}
		}
	}
}

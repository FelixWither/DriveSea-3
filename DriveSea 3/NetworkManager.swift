//
//  NetworkManager.swift
//  DriveSea 3
//
//  Created by FelixWither on 2025/1/4.
//

import Foundation
import Alamofire

typealias NetworkRequestResult = Result<Data, Error>
typealias NetworkRequestCompletion = (NetworkRequestResult) -> Void

// DirFetch result is a tuple containing oid and data when success
typealias DirFectchRequestResult = Result<(oid: String?, data: Data), Error>
typealias DirFetchCompletion = (DirFectchRequestResult) -> Void

private let baseURL = "http://192.168.0.200:8000/api2/"
private let getToken = "auth-token/"
private let getLibraries = "repos/"
private let getDirs = "dir/"
private let getFile = "file/"
private let accountInfo = "account/info/"

class NetworkManager {
	//MARK: - Create Shared Instance
	static let shared = NetworkManager()
	//MARK: - Single(Shared) Instance Only
	private init() {}
	
	@discardableResult
	func login(user: User, completion: @escaping NetworkRequestCompletion) -> DataRequest{
		// Define the API endpoint
		let url = baseURL + getToken
		let parameters = user.toDictionary()
		
		// Perform the POST request
		return AF.request(url,
						  method: .post,
						  parameters: parameters,
						  encoding: JSONEncoding.default)
			.validate() // Automatically checks HTTP response status codes
			.responseDecodable(of: AuthResponse.self) { [weak self] response in
				guard let self = self else { return }
				self.APISuccessCheck(response, completion: completion)
		}
	}
	
	@discardableResult
	func listLibraries(for libType: LibraryType, credential: String,
					   completion: @escaping NetworkRequestCompletion) -> DataRequest {
		let url = baseURL + getLibraries
		
		// If listing for all libraries, no parameters required (thus setting it to nil)
		// If listing for other libraries, set parameters to ["type": "mine"] or others
		let parameters = libType == .all ? nil : ["type": libType.rawValue]
		
		let headers = ConstructHeader(for: credential)
		
		return AF.request(url,
						  method: .get,
						  parameters: parameters,
						  encoding: URLEncoding.default,
						  headers: headers)
			.validate()
			.responseDecodable(of: LibraryList.self) { [weak self] response in
				guard let self = self else { return }
				self.APISuccessCheck(response, completion: completion)
		}
	}
	
	@discardableResult
	func listDirs (for repoUUID: String, path: String, oid: String?, credential: String, completion: @escaping DirFetchCompletion) -> DataRequest {
		let url = baseURL + getLibraries + repoUUID + "/" + getDirs
		var parameters = ["p": path]
		if let oid { parameters["oid"] = oid }
		let headers = ConstructHeader(for: credential)
		
		return AF.request(url,
						  method: .get,
						  parameters: parameters,
						  encoding: URLEncoding.queryString,
						  headers: headers)
			.validate() // Automatically checks HTTP response status codes
			.responseData { [weak self] response in
				guard let self = self else { return }
				switch response.result {
				case .success(let data):
					completion(.success((response.response?.value(forHTTPHeaderField: "oid"), data)))
				case .failure(let error): 
					completion(HandleNetConnectError(error))
				}
		}
	}
	
	@discardableResult
	func accountSpace (credential: String, completion: @escaping NetworkRequestCompletion) -> DataRequest{
		let url = baseURL + accountInfo
		let headers = ConstructHeader(for: credential)
		return AF.request(url,
						  method: .get,
						  headers: headers)
			.validate()
			.responseDecodable(of: AccountSpace.self) { [weak self] response in
				guard let self = self else { return }
				self.APISuccessCheck(response, completion: completion)
			}
	}
	
	@discardableResult
	func fileDownloadLink (for repoUUID: String, path: String, credential: String,
						   completion: @escaping NetworkRequestCompletion) -> DataRequest {
		let url = baseURL + getLibraries + repoUUID + "/" + getFile
		let parameters: [String: Any] = ["p": path, "reuse": 1]
		let headers = ConstructHeader(for: credential)
		
		return AF.request(url,
						  method: .get,
						  parameters: parameters,
						  encoding: URLEncoding.queryString,
						  headers: headers)
			.validate()
			.responseDecodable(of: String.self) { [weak self] response in
				guard let self = self else { return }
				self.APISuccessCheck(response, completion: completion)
			}
	}
	
	@discardableResult
	func downloadChunk (_ url: URL, range: ClosedRange<Int64>,
						completion: @escaping NetworkRequestCompletion) -> DataRequest {
		return AF.request(url,
						  headers: ["Range": "bytes=\(range.lowerBound)-\(range.upperBound)"])
			.validate()
			.responseData { [weak self] response in
				guard let self = self else { return }
				switch response.result {
				case .success(_):
					let status = response.response?.statusCode ?? 0
					if status == 206 {
						let data = response.data
						completion(.success(data!))
					} else {
						let error = AFError.responseValidationFailed(reason: .unacceptableStatusCode(code: status))
						completion(self.HandleNetConnectError(error))
					}
				case .failure(let error):
					completion(self.HandleNetConnectError(error))
				}
			}
	}
	
	//MARK: - Header former
	private func ConstructHeader (for credential: String) -> HTTPHeaders {
		return ["Authorization": "Token \(credential)", "Accept": "application/json"]
	}
	
	//MARK: - General API success check
	private func APISuccessCheck <T: Decodable>(_ response: DataResponse<T, AFError>, completion: @escaping NetworkRequestCompletion){
		switch response.result{
		case .success(_):
			let data = response.data
			completion(.success(data!))
		// TODO: There is a second-time decode, try to rewrite
		case let .failure(error): completion(HandleNetConnectError(error))
		}
	}
	
	//MARK: - Return specific network error type with localized description
	private func HandleNetConnectError<T>(_ error: AFError) -> Result<T, Error> {
		let userInfo: [String: String]
		let domain = "com.drivesea.network"
		let errMsg = NSLocalizedDescriptionKey
		
		// First, handle specific HTTP response codes
		if let responseCode = error.responseCode {
			switch responseCode {
			case 400:
				userInfo = [errMsg: String(format: NSLocalizedString("HTTPBadRequestMsg", comment: ""),
													NSLocalizedString("HTTPBadRequest", comment: ""),
													responseCode)]
			case 401:
				userInfo = [errMsg: String(format: NSLocalizedString("HTTPUnauthorizedMsg", comment: ""),
													NSLocalizedString("HTTPUnauthorized", comment: ""),
													responseCode)]
			default:
				userInfo = [errMsg: String(format: NSLocalizedString("HTTPErrCodeMsg", comment: ""),
													NSLocalizedString("HTTPErrCode", comment:""),
													responseCode)]
			}
			let currentError = NSError(domain: domain, code: responseCode, userInfo: userInfo)
			return .failure(currentError)
		}

		// Handle underlying system-level errors
		if let underlyingError = error.underlyingError {
			let nserror = underlyingError as NSError
			let code = nserror.code
			var userInfo = nserror.userInfo
			
			switch code {
			//MARK: - Network related
			case NSURLErrorNotConnectedToInternet:
				userInfo[NSLocalizedDescriptionKey] = NSLocalizedString("NotConnectedToInternet", comment: "")
			case NSURLErrorTimedOut:
				userInfo[NSLocalizedDescriptionKey] = NSLocalizedString("ConnectionTimedOut", comment: "")
			case NSURLErrorInternationalRoamingOff:
				userInfo[NSLocalizedDescriptionKey] = NSLocalizedString("InternationalRoamingOff", comment: "")
			case NSURLErrorDataNotAllowed:
				userInfo[NSLocalizedDescriptionKey] = NSLocalizedString("DataNetworkNotAllowed", comment: "")
			case NSURLErrorCannotFindHost:
				userInfo[NSLocalizedDescriptionKey] = NSLocalizedString("CannotFindHost", comment: "")
			case NSURLErrorCannotConnectToHost:
				userInfo[NSLocalizedDescriptionKey] = NSLocalizedString("CannotConnectToHost", comment: "")
			case NSURLErrorNetworkConnectionLost:
				userInfo[NSLocalizedDescriptionKey] = NSLocalizedString("NetworkConnectionLost", comment: "")
			//MARK: - Other
			case NSCoderReadCorruptError:
				userInfo[NSLocalizedDescriptionKey] = NSLocalizedString("DecodeFailed", comment: "")
			default:
				userInfo[NSLocalizedDescriptionKey] = String(format: NSLocalizedString("OtherNetworkError", comment: ""),
															 NSLocalizedString("UnknownError", comment: ""),
															 NSLocalizedString("SystemErrorCode", comment: ""),
															 code)
			}
			let currentError = NSError(domain: nserror.domain, code: code, userInfo: userInfo)
			return .failure(currentError)
		}

		// Fallback for any other AFError
		return .failure(error)
	}
}

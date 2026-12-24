import Foundation

public struct PronounSet: Sendable, Hashable {
	public let summary: String
	public let language: String
	public let grammaticalGender: String

	public init(summary: String, language: String, grammaticalGender: String) {
		self.summary = summary
		self.language = language
		self.grammaticalGender = grammaticalGender
	}

	public var json: JSONValue {
		["summary": .string(summary), "language": .string(language), "grammatical_gender": .string(grammaticalGender)]
	}

	public static let common = [
		PronounSet(summary: "they/them", language: "en", grammaticalGender: "neuter"),
		PronounSet(summary: "she/her", language: "en", grammaticalGender: "feminine"),
		PronounSet(summary: "he/him", language: "en", grammaticalGender: "masculine"),
		PronounSet(summary: "it/its", language: "en", grammaticalGender: "inanimate"),
	]
}

public struct UserProfile: Sendable {
	public let raw: JSONValue
	public let profile: MemberProfile
	public let bioHTML: String?
	public let bioSource: String?
	public let timeZone: TimeZone?
	public let pronouns: [PronounSet]

	init(_ json: JSONValue) {
		raw = json["profile"] ?? .object([:])
		profile = MemberProfile(raw)
		bioHTML = json["bio"]?["html"]?.nonEmptyString
		bioSource = json["bio"]?["edit_source"]?.nonEmptyString
		timeZone = (raw["m.tz"] ?? raw["us.cloke.msc4175.tz"])?.string.flatMap(TimeZone.init(identifier:))
		pronouns = raw["io.fsky.nyx.pronouns"]?.array?.compactMap { set in
			set["summary"]?.nonEmptyString.map {
				PronounSet(
					summary: $0, language: set["language"]?.string ?? "",
					grammaticalGender: set["grammatical_gender"]?.string ?? ""
				)
			}
		} ?? []
	}
}

public enum TrustState: String, Sendable {
	case blacklisted
	case deviceKeyMismatch = "device-key-mismatch"
	case unverified
	case verified
	case crossSignedUntrusted = "cross-signed-untrusted"
	case crossSignedTOFU = "cross-signed-tofu"
	case crossSignedVerified = "cross-signed-verified"
	case unknownDevice = "unknown-device"
	case forwarded
	case invalid

	public func explanation(hasMasterKey: Bool) -> String {
		switch self {
		case .blacklisted: "Device has been blacklisted manually"
		case .deviceKeyMismatch: "Device has illegally changed its signing key"
		case .unverified:
			hasMasterKey ? "Device has not been verified by cross-signing keys" : "No cross-signing keys were found"
		case .verified: "Device was verified manually"
		case .crossSignedUntrusted: "Device is cross-signed, cross-signing keys are NOT trusted"
		case .crossSignedTOFU: "Device is cross-signed, cross-signing keys were trusted on first use"
		case .crossSignedVerified: "Device is cross-signed, cross-signing keys were verified manually"
		case .unknownDevice, .forwarded, .invalid: "Invalid trust state"
		}
	}
}

public struct Device: Sendable, Identifiable, Hashable {
	public let deviceID: String
	public let name: String
	public let fingerprint: String
	public let trustState: TrustState

	public var id: String { deviceID }
}

public struct EncryptionInfo: Sendable {
	public let isTracked: Bool
	public let devices: [Device]
	public let masterKey: String?
	public let firstMasterKey: String?
	public let isUserTrusted: Bool
	public let errors: [String]

	init(_ json: JSONValue) {
		isTracked = json["devices_tracked"]?.bool ?? false
		devices = json["devices"]?.array?.compactMap { device in
			device["device_id"]?.string.map {
				Device(
					deviceID: $0, name: device["name"]?.nonEmptyString ?? $0,
					fingerprint: device["fingerprint"]?.string ?? "",
					trustState: device["trust_state"]?.string.flatMap(TrustState.init) ?? .invalid
				)
			}
		} ?? []
		masterKey = json["master_key"]?.nonEmptyString
		firstMasterKey = json["first_master_key"]?.nonEmptyString
		isUserTrusted = json["user_trusted"]?.bool ?? false
		errors = json["errors"]?.stringArray ?? []
	}

	public var masterKeyChanged: Bool { masterKey != nil && masterKey != firstMasterKey }
}

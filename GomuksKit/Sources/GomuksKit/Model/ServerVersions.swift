/// The features that a homeserver advertises in `/versions`.
struct ServerVersions {
	private let unstableFeatures: JSONValue?

	init(_ json: JSONValue) {
		unstableFeatures = json["unstable_features"]
	}

	/// Calls need sticky events, delayed events and MatrixRTC.
	var supportsCalls: Bool {
		supports("org.matrix.msc4354") && supports("org.matrix.msc4140") && supports("org.matrix.msc4143")
	}

	private func supports(_ feature: String) -> Bool {
		unstableFeatures?[feature]?.bool == true || unstableFeatures?["\(feature).stable"]?.bool == true
	}
}

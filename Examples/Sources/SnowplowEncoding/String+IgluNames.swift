// Iglu's rules for the parts of a schema's URI, from iglu-core's SchemaKey and Iglu Central's
// self-describing meta-schema (iglu:com.snowplowanalytics.self-desc/schema/jsonschema/1-0-0, read
// on 2026-11-27): a vendor matches `^[a-zA-Z0-9-_.]+$` and a name `^[a-zA-Z0-9-_]+$`.
// TrackingPlans holds the same rules for its Iglu export, internal to it: these few lines are
// copied rather than made public there, and must agree with them, so the URIs this encoder writes
// name the files the export writes.

extension String {
    /// Whether the string is an Iglu vendor: one or more ASCII letters, digits, `-` or `_`, in
    /// labels joined by `.`, none of them empty, as in reverse domain notation (`com.acme`).
    ///
    /// Iglu takes a vendor of any of those characters, a leading, trailing or doubled `.` included,
    /// but reverse domain notation never has an empty label, so one is a slip rather than a
    /// vendor. One label alone is taken, as Iglu takes it.
    var isIgluVendor: Bool {
        // The empty string is one empty label, so it is refused with the rest.
        split(separator: ".", omittingEmptySubsequences: false).allSatisfy { label in
            !label.isEmpty && label.utf8.allSatisfy(\.isIgluNameByte)
        }
    }

    /// Whether Iglu can name the schema of version `version` of the event this string names: the
    /// name is one or more ASCII letters, digits, `-` or `_`, and the version is 1 or more, as a
    /// SchemaVer's MODEL is.
    func hasIgluSchemaKey(version: Int) -> Bool {
        !isEmpty && utf8.allSatisfy(\.isIgluNameByte) && version >= 1
    }

    /// The Iglu URI, under `vendor`, of the schema of version `version` of the event this string
    /// names: `iglu:<vendor>/<name>/jsonschema/<version>-0-0`, as each version of an event is a
    /// SchemaVer MODEL.
    func igluSchemaURI(vendor: String, version: Int) -> String {
        "iglu:\(vendor)/\(self)/jsonschema/\(version)-0-0"
    }
}

extension UInt8 {
    /// ASCII letters, digits, `-` and `_`.
    fileprivate var isIgluNameByte: Bool {
        (0x30...0x39).contains(self) || (0x41...0x5A).contains(self) || (0x61...0x7A).contains(self) || self == 0x2D || self == 0x5F
    }
}

import Foundation

/// XMP sidecars (base name + .xmp, the Lightroom / Capture One convention). An existing sidecar is
/// merged: only our fields change, everything else (develop settings, keywords…) is kept.
///   xmp:Rating  0…5, or -1 for Reject (Adobe convention)
///   xmp:Label   Red / Yellow / Green / Blue / Purple
///   pick:Flag   pick | reject (no standard field exists for Pick; only Pick reads it back)
///   pick:Rating the stars of a rejected photo, so un-rejecting restores them
public enum XMP {
    static let nsXMP = "http://ns.adobe.com/xap/1.0/"
    static let nsPick = "http://ns.local/pick/1.0/"
    static let nsRDF = "http://www.w3.org/1999/02/22-rdf-syntax-ns#"

    public static func read(_ url: URL) -> Tags? {
        guard let doc = try? XMLDocument(contentsOf: url, options: []), let d = description(doc) else { return nil }
        var t = Tags()
        let rating = value(d, "Rating", nsXMP).flatMap { Int($0) } ?? 0
        if let l = value(d, "Label", nsXMP) { t.label = ColorLabel(xmpName: l) }
        switch value(d, "Flag", nsPick) {
        case "pick": t.flag = .pick
        case "reject": t.flag = .reject
        default: t.flag = rating < 0 ? .reject : .none
        }
        t.rating = rating < 0 ? (value(d, "Rating", nsPick).flatMap { Int($0) } ?? 0) : min(rating, 5)
        return t
    }

    public static func write(_ tags: Tags, to url: URL) throws {
        let doc: XMLDocument
        if let existing = try? XMLDocument(contentsOf: url, options: [.nodePreserveAll]), description(existing) != nil {
            doc = existing
        } else {
            doc = try XMLDocument(xmlString: template, options: [])
        }
        guard let d = description(doc) else { return }
        ensureNamespace(d, "xmp", nsXMP)
        ensureNamespace(d, "pick", nsPick)
        let xmpPrefix = d.resolvePrefix(forNamespaceURI: nsXMP) ?? "xmp"
        let pickPrefix = d.resolvePrefix(forNamespaceURI: nsPick) ?? "pick"
        set(d, xmpPrefix, "Rating", nsXMP, tags.flag == .reject ? "-1" : String(tags.rating))
        set(d, xmpPrefix, "Label", nsXMP, tags.label.xmpName)
        set(d, pickPrefix, "Flag", nsPick, tags.flag == .none ? nil : tags.flag.rawValue)
        set(d, pickPrefix, "Rating", nsPick, tags.flag == .reject && tags.rating > 0 ? String(tags.rating) : nil)
        let data = doc.xmlData(options: [.nodePrettyPrint])
        try data.write(to: url, options: .atomic)
    }

    private static let template = """
    <x:xmpmeta xmlns:x="adobe:ns:meta/" x:xmptk="Pick"><rdf:RDF xmlns:rdf="\(nsRDF)"><rdf:Description rdf:about=""/></rdf:RDF></x:xmpmeta>
    """

    private static func description(_ doc: XMLDocument) -> XMLElement? {
        (try? doc.nodes(forXPath: "//*[local-name()='Description']"))?.first as? XMLElement
    }

    /// A field written either as an attribute or as a child element.
    private static func value(_ d: XMLElement, _ local: String, _ uri: String) -> String? {
        if let a = d.attribute(forLocalName: local, uri: uri) { return a.stringValue }
        return d.elements(forLocalName: local, uri: uri).first?.stringValue
    }

    private static func set(_ d: XMLElement, _ prefix: String, _ local: String, _ uri: String, _ v: String?) {
        if let a = d.attribute(forLocalName: local, uri: uri), let n = a.name { d.removeAttribute(forName: n) }
        for e in d.elements(forLocalName: local, uri: uri) { e.detach() }
        guard let v else { return }
        let attr = XMLNode.attribute(withName: "\(prefix):\(local)", uri: uri, stringValue: v) as! XMLNode
        d.addAttribute(attr)
    }

    private static func ensureNamespace(_ d: XMLElement, _ prefix: String, _ uri: String) {
        if d.resolvePrefix(forNamespaceURI: uri) != nil { return }
        d.addNamespace(XMLNode.namespace(withName: prefix, stringValue: uri) as! XMLNode)
    }
}

/// Writes sidecars off the main thread. Edits to the same file within 0.3 s are coalesced (P, X,
/// then 3 in a row write the file once). `flush()` writes everything pending, synchronously.
public final class XMPWriter: @unchecked Sendable {
    private let queue = DispatchQueue(label: "Pick.xmp")
    private var pending: [URL: Tags] = [:]
    private var scheduled = false
    public var onError: ((URL, Error) -> Void)?

    public init() {}

    public func write(_ tags: Tags, to url: URL) {
        queue.async {
            self.pending[url] = tags
            guard !self.scheduled else { return }
            self.scheduled = true
            self.queue.asyncAfter(deadline: .now() + 0.3) { self.drain() }
        }
    }

    public func flush() { queue.sync { drain() } }

    private func drain() {
        scheduled = false
        let work = pending
        pending = [:]
        for (url, tags) in work {
            // No sidecar is created just to say "nothing".
            if tags.isEmpty, !FileManager.default.fileExists(atPath: url.path) { continue }
            do { try XMP.write(tags, to: url) } catch {
                let cb = onError
                DispatchQueue.main.async { cb?(url, error) }
            }
        }
    }
}

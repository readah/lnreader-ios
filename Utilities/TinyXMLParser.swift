import Foundation

/// EPUB chooses vocabularies by namespace URI, not a particular prefix.
final class XMLNode {
    let name: String
    let namespace: String
    let attributes: [String: String]
    var value = ""
    var children: [XMLNode] = []

    init(name: String, namespace: String, attributes: [String: String]) {
        self.name = name
        self.namespace = namespace
        self.attributes = attributes
    }

    func child(named name: String) -> XMLNode? { children(named: name).first }
    func children(named name: String) -> [XMLNode] {
        let local = name.split(separator: ":").last.map(String.init) ?? name
        return children.filter { $0.name.caseInsensitiveCompare(local) == .orderedSame }
    }

    func descendants(named local: String) -> [XMLNode] {
        var result: [XMLNode] = []
        func visit(_ node: XMLNode) {
            if node.name.caseInsensitiveCompare(local) == .orderedSame { result.append(node) }
            for child in node.children { visit(child) }
        }
        visit(self)
        return result
    }

    // Metadata/TOC labels can contain spans, CDATA and split character events.
    // Do not keep a second copy of a whole chapter at every depth.
    fileprivate func append(_ text: String) {
        let available = 4096 - value.utf8.count
        if available > 0 { value += String(text.prefix(available)) }
    }
}

private final class TinyXMLParser: NSObject, XMLParserDelegate {
    var root: XMLNode?
    private var stack: [XMLNode] = []
    private var nodes = 0
    private(set) var rejected = false
    private func reject(_ parser: XMLParser) { rejected = true; parser.abortParsing() }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String] = [:]) {
        nodes += 1
        guard stack.count < 96, nodes <= 100_000 else { reject(parser); return }
        let node = XMLNode(name: name, namespace: namespaceURI ?? "", attributes: attributes)
        if let parent = stack.last { parent.children.append(node) } else { root = node }
        stack.append(node)
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        guard let node = stack.popLast() else { return }
        stack.last?.append(node.value)
        node.value = node.value.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    func parser(_ parser: XMLParser, foundCharacters text: String) { stack.last?.append(text) }
    func parser(_ parser: XMLParser, foundCDATA data: Data) { stack.last?.append(String(decoding: data, as: UTF8.self)) }
    func parser(_ parser: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?) { reject(parser) }
}

func parseXML(data: Data) -> XMLNode? {
    guard data.count <= 16 * 1024 * 1024 else { return nil }
    let parser = XMLParser(data: data), delegate = TinyXMLParser()
    parser.delegate = delegate
    parser.shouldProcessNamespaces = true
    parser.shouldResolveExternalEntities = false
    parser.externalEntityResolvingPolicy = .never
    guard parser.parse(), parser.parserError == nil, !delegate.rejected else { return nil }
    return delegate.root
}

import Foundation

/// One content line: NAME;PARAM=value:VALUE (value kept raw; use `text` for TEXT unescaping).
public struct ICalProperty: Hashable, Sendable {
    public var name: String
    public var params: [String: String]
    public var value: String

    public init(_ name: String, _ value: String, params: [String: String] = [:]) {
        self.name = name.uppercased()
        self.value = value
        self.params = params
    }

    /// Unescaped TEXT value.
    public var text: String { ContentLine.unescape(value) }

    public func param(_ key: String) -> String? { params[key.uppercased()] }
}

/// A component (VCALENDAR, VEVENT, VTIMEZONE, VALARM ...) with its properties and sub-components.
public final class ICalComponent: @unchecked Sendable {
    public var name: String
    public var properties: [ICalProperty]
    public var components: [ICalComponent]

    public init(_ name: String, properties: [ICalProperty] = [], components: [ICalComponent] = []) {
        self.name = name.uppercased()
        self.properties = properties
        self.components = components
    }

    public func first(_ name: String) -> ICalProperty? {
        let n = name.uppercased()
        return properties.first { $0.name == n }
    }

    public func all(_ name: String) -> [ICalProperty] {
        let n = name.uppercased()
        return properties.filter { $0.name == n }
    }

    public func set(_ prop: ICalProperty) {
        remove(prop.name)
        properties.append(prop)
    }

    public func set(_ name: String, _ value: String, params: [String: String] = [:]) {
        set(ICalProperty(name, value, params: params))
    }

    public func setText(_ name: String, _ value: String?) {
        if let value, !value.isEmpty {
            set(name, ContentLine.escape(value))
        } else {
            remove(name)
        }
    }

    public func remove(_ name: String) {
        let n = name.uppercased()
        properties.removeAll { $0.name == n }
    }

    public func children(_ name: String) -> [ICalComponent] {
        let n = name.uppercased()
        return components.filter { $0.name == n }
    }

    public func copy() -> ICalComponent {
        ICalComponent(name, properties: properties, components: components.map { $0.copy() })
    }

    // MARK: Parse / serialise

    /// Parses iCalendar text; returns the first top-level component (normally VCALENDAR).
    public static func parse(_ text: String) -> ICalComponent? {
        var stack: [ICalComponent] = []
        var root: ICalComponent?
        for line in ContentLine.unfold(text) {
            guard let prop = parseLine(line) else { continue }
            if prop.name == "BEGIN" {
                let c = ICalComponent(prop.value)
                stack.last?.components.append(c)
                stack.append(c)
            } else if prop.name == "END" {
                let c = stack.popLast()
                if stack.isEmpty, root == nil { root = c }
            } else {
                stack.last?.properties.append(prop)
            }
        }
        return root ?? stack.first
    }

    static func parseLine(_ line: String) -> ICalProperty? {
        guard let l = ContentLine(line) else { return nil }
        var params: [String: String] = [:]
        for case let (key, values?) in l.params { params[key] = values.joined(separator: ",") }
        return ICalProperty(l.name, l.value, params: params)
    }

    public func serialize() -> String {
        var out = ""
        write(to: &out)
        return out
    }

    private func write(to out: inout String) {
        out += "BEGIN:\(name)\r\n"
        for p in properties {
            var line = p.name
            for (k, v) in p.params.sorted(by: { $0.key < $1.key }) {
                let needsQuote = v.contains(where: { $0 == ":" || $0 == ";" || $0 == "," }) && !v.hasPrefix("\"")
                line += ";\(k)=\(needsQuote ? "\"\(v)\"" : v)"
            }
            line += ":" + p.value
            out += ContentLine.fold(line)
        }
        for c in components { c.write(to: &out) }
        out += "END:\(name)\r\n"
    }

}

import Foundation

/// One part of a composed block, saved as text such as "gauge:protein", "photos" or "note:…".
struct Part: Equatable {
    enum Kind: String, CaseIterable {
        case number, gauge, left, line, pareto, photos, goal, note

        var title: String {
            switch self {
            case .number: return "Number"
            case .gauge: return "Gauge"
            case .left: return "What is left"
            case .line: return "Line"
            case .pareto: return "Pareto"
            case .photos: return "Meal photos"
            case .goal: return "Goal band"
            case .note: return "A host’s note"
            }
        }

        var needsNumber: Bool { [.number, .gauge, .left, .line, .pareto].contains(self) }

        /// A gauge and what is left fill up toward a goal, which a bedtime and a weight do not.
        func shows(_ metric: Metric) -> Bool { !(self == .gauge || self == .left) || (metric != .asleep && metric != .weight) }
    }

    static let noteLimit = 140
    var kind: Kind
    var metric: Metric?
    var note: String?

    init(_ kind: Kind, _ metric: Metric? = nil) {
        self.kind = kind
        self.metric = metric
    }

    init?(_ text: String) {
        let halves = text.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        guard let kind = Kind(rawValue: halves[0]) else { return nil }
        self.kind = kind
        if kind == .note {
            let words = halves.count == 2 ? halves[1].trimmingCharacters(in: .whitespacesAndNewlines) : ""
            guard !words.isEmpty, words.count <= Part.noteLimit else { return nil }
            note = words
        } else if kind.needsNumber {
            guard halves.count == 2, let metric = Metric(rawValue: halves[1]), kind.shows(metric) else { return nil }
            self.metric = metric
        } else if halves.count != 1 {
            return nil
        }
    }

    var text: String { note.map { "note:\($0)" } ?? metric.map { "\(kind.rawValue):\($0.rawValue)" } ?? kind.rawValue }

    var title: String {
        guard let metric else { return kind.title }
        return kind == .left ? "\(metric.title) left" : "\(metric.title) \(kind.title.lowercased())"
    }
}

/// What Home, a widget, a host and an agent mean by a block: a number with a face, or one to three parts.
struct BlockShape: Codable, Equatable {
    static let faces = ["today", "trend", "pareto"]
    /// The face a composed block is saved with.
    static let composed = "parts"

    var number: String?
    var face: String
    var size: Int
    var parts: [String]

    // Offers saved before blocks had parts carry no `parts` key.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        number = try values.decodeIfPresent(String.self, forKey: .number)
        face = try values.decode(String.self, forKey: .face)
        size = try values.decode(Int.self, forKey: .size)
        parts = try values.decodeIfPresent([String].self, forKey: .parts) ?? []
    }

    init(number: Metric, face: String, size: Int) {
        (self.number, self.face, self.size, parts) = (number.rawValue, face, size, [])
    }

    init(parts: [Part], size: Int) {
        (number, face, self.size, self.parts) = (nil, BlockShape.composed, size, parts.map(\.text))
    }

    /// Nil when it can be drawn. The store checks the same rules for agents.
    var isValid: Bool {
        guard size == 1 || size == 2 else { return false }
        if let number { return Metric(rawValue: number) != nil && BlockShape.faces.contains(face) && parts.isEmpty }
        let read = parts.compactMap(Part.init)
        return face == BlockShape.composed && read.count == parts.count && (1...3).contains(read.count)
            && (read.count < 3 || size == 2) && (read.count == 1 || !read.contains { $0.kind == .goal })
    }

    var title: String {
        if let metric = number.flatMap(Metric.init(rawValue:)) {
            return "\(metric.title), \(face == "pareto" ? "Pareto" : face)"
        }
        let read = parts.compactMap(Part.init)
        if read == [Part(.goal)] { return "Your goal" }
        return read.map(\.title).joined(separator: ", ")
    }
}

extension Block {
    static let goalID = UUID(uuidString: "00000000-0000-0000-0001-000000000007")!
    /// A removed goal band stays in the list with this face, so that Home can tell it from a Home saved before
    /// the band was a block.
    static let removed = "off"
    static let goal = Block(id: goalID, shape: BlockShape(parts: [Part(.goal)], size: 2))

    init(id: UUID = UUID(), shape: BlockShape, by: String? = nil) {
        self.init(id: id, number: shape.number, face: shape.face, size: shape.size, parts: shape.parts,
                  homePosition: nil, widget: false, by: by)
    }

    var shape: BlockShape {
        var shape = BlockShape(parts: [], size: size)
        (shape.number, shape.face, shape.parts) = (number, face, parts)
        return shape
    }

    var metric: Metric? { number.flatMap(Metric.init(rawValue:)) }
    var isGoal: Bool { parts == [Part(.goal).text] }
    var title: String { shape.title }

    /// As a widget draws it, which may be with a face of its own.
    var asWidget: Block {
        var block = self
        if number != nil, let widgetFace { block.face = widgetFace }
        return block
    }
}

/// On how many lines the labels under a chart's bars take turns, so that every label is whole and none touches the next.
func labelLines(_ count: Int, widest: Double, in width: Double) -> Int {
    guard width > 0 else { return 1 }
    return max(1, Int(((widest + 2) * Double(count) / width).rounded(.up)))
}

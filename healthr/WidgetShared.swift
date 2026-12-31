import AppIntents
import Observation
import WidgetKit

@MainActor @Observable
final class GrabRequest {
    static let shared = GrabRequest()
    var pending = false
}

/// Opens the camera card. The Action button's shortcut and a widget's button run it.
struct GrabIntent: AppIntent {
    static let title: LocalizedStringResource = "Grab"
    static let description = IntentDescription("Open the camera to log a meal.")
    static let supportedModes: IntentModes = .foreground

    @MainActor
    func perform() async throws -> some IntentResult {
        GrabRequest.shared.pending = true
        return .result()
    }
}

extension WidgetData {
    /// In the app group, which the app and its widgets share. Nil in a build without one.
    static var file: URL? {
        (Bundle.main.object(forInfoDictionaryKey: "AppGroup") as? String)
            .flatMap(FileManager.default.containerURL(forSecurityApplicationGroupIdentifier:))?
            .appendingPathComponent("widget.json")
    }

    /// Nil until the app has written it.
    static func load() -> WidgetData? {
        file.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(WidgetData.self, from: $0) }
    }

    /// The block a widget shows before the person picks one.
    var first: Block? {
        let home = snapshot.snapshot.home
        return home.first(where: \.widget) ?? home.first
    }
}

/// One block of Home, as the widget's settings list it.
struct BlockEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Block"
    static let defaultQuery = BlockQuery()
    let id: UUID
    let title: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(title)") }

    init(_ block: Block) { (id, title) = (block.id, block.title) }
    init(removed id: UUID) { (self.id, title) = (id, "Removed block") }
}

struct BlockQuery: EntityQuery {
    private var home: [Block] { WidgetData.load()?.snapshot.snapshot.home ?? [] }

    /// A removed block keeps its place in the widget, so that it does not silently show another one.
    func entities(for identifiers: [UUID]) async throws -> [BlockEntity] {
        let home = home
        return identifiers.map { id in home.first { $0.id == id }.map(BlockEntity.init) ?? BlockEntity(removed: id) }
    }

    func suggestedEntities() async throws -> [BlockEntity] {
        // Blocks marked as widgets come first.
        home.filter(\.widget).map(BlockEntity.init) + home.filter { !$0.widget }.map(BlockEntity.init)
    }
}

struct BlockWidgetIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Block"
    static let description = IntentDescription("Pick the block of Home this widget shows.")

    @Parameter(title: "Block") var block: BlockEntity?
}

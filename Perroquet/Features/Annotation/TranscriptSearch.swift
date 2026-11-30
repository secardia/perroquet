import Observation
import PerroquetCore

/// Search typed in the "To review" and "Validated" pages: one value for both, so switching page keeps the text and the
/// options. Owned by the app, so it outlives the pages; each page applies it to its own list.
@MainActor
@Observable
final class TranscriptSearch {
    var query = SearchQuery()
}

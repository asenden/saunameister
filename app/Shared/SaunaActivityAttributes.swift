import ActivityKit
import SaunaKit

/// The Live Activity the bridge starts by push-to-start. The type name, the `name` attribute
/// (`{"name": "Sauna"}`) and the content-state keys are the bridge's contract: do not rename.
struct SaunaActivityAttributes: ActivityAttributes {
    typealias ContentState = SaunaActivityContent

    var name: String
}

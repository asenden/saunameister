import SwiftUI
import WidgetKit

@main
struct SaunaWidgetsBundle: WidgetBundle {
    var body: some Widget {
        SmallWidget()
        MediumWidget()
        CircularWidget()
        SaunaLiveActivity()
    }
}

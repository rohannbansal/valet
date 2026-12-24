import SwiftUI
import WidgetKit

@main
struct ValetWidgetsBundle: WidgetBundle {
    var body: some Widget {
        TodayWidget()
        IdeasWidget()
        WrapWidget()
    }
}

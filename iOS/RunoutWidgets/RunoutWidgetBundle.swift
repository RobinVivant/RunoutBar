import SwiftUI
import WidgetKit

@main
struct RunoutWidgetBundle: WidgetBundle {
    var body: some Widget {
        RunoutHomeWidget()
        #if canImport(ActivityKit)
        RunoutLiveActivity()
        #endif
    }
}

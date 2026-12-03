import SwiftUI
import WidgetKit

@main
struct DomePilotWidgets: WidgetBundle {
    var body: some Widget {
        BatteryWidget()
        ConnectionLiveActivity()
    }
}

import SwiftUI
import WidgetKit

@main
struct MarstekWidgetBundle: WidgetBundle {
    var body: some Widget {
        BatteryWidget()
        PowerFlowWidget()
        EnergyTodayWidget()
        BatteryHealthWidget()
        OverviewWidget()
        OutageWidget()
    }
}


import SwiftUI
import VeszBuszCore
import VeszBuszShared
import WidgetKit

@main
struct VeszBuszWidgets: WidgetBundle {
    var body: some Widget {
        StopWidget()
        FavoritesWidget()
        RideActivityWidget()
        DetectControl()
        NextDepartureControl()
    }
}

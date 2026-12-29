import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

/// The call in the Dynamic Island and on the Lock Screen. Closed, it is only a
/// symbol, because the recording and the way back leave no room for words. Held
/// open, it has the request and the step.
struct CallIsland: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: DiveCallAttributes.self) { context in
            CallCard(call: CallSight(context.state, gone: context.isStale))
        } dynamicIsland: { context in
            let call = CallSight(context.state, gone: context.isStale)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { CallMark(call: call, dark: true).frame(width: 38, height: 38).padding(.leading, 6).padding(.top, 6) }
                DynamicIslandExpandedRegion(.center) { CallTitle(call: call, flat: true).foregroundStyle(.white) }
                DynamicIslandExpandedRegion(.trailing) { CallStop(size: 38).padding(.trailing, 6).padding(.top, 6) }
                DynamicIslandExpandedRegion(.bottom) {
                    CallWords(call: call).foregroundStyle(.white).padding(.horizontal, 10).padding(.top, 2)
                }
            } compactLeading: {
                // iOS cuts off whatever reaches the edge, like the ring.
                CallMark(call: call, dark: true).frame(width: 22, height: 22).padding(2)
            } compactTrailing: {
                EmptyView()
            } minimal: {
                CallMark(call: call, dark: true).frame(width: 24, height: 24)
            }
        }
    }
}

import AppKit
import SwiftUI

/// A native segmented control whose segments can be disabled one by one
/// (SwiftUI's segmented `Picker` cannot disable a single option).
struct SegmentedControl<Value: Hashable>: NSViewRepresentable {
    struct Segment {
        let value: Value
        let title: String
        var isEnabled = true
        /// Tooltip, e.g. why the segment is disabled.
        var help: String?
    }

    let segments: [Segment]
    @Binding var selection: Value
    var accessibilityLabel: String

    func makeNSView(context: Context) -> NSSegmentedControl {
        let control = NSSegmentedControl(labels: segments.map(\.title), trackingMode: .selectOne,
                                         target: context.coordinator, action: #selector(Coordinator.changed(_:)))
        control.segmentDistribution = .fillEqually
        control.setAccessibilityLabel(accessibilityLabel)
        return control
    }

    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        context.coordinator.parent = self
        if control.segmentCount != segments.count { control.segmentCount = segments.count }
        for (i, segment) in segments.enumerated() {
            control.setLabel(segment.title, forSegment: i)
            control.setEnabled(segment.isEnabled, forSegment: i)
            control.setToolTip(segment.help, forSegment: i)
        }
        control.selectedSegment = segments.firstIndex { $0.value == selection } ?? -1
        control.isEnabled = context.environment.isEnabled
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    @MainActor
    final class Coordinator: NSObject {
        var parent: SegmentedControl

        init(parent: SegmentedControl) { self.parent = parent }

        @objc func changed(_ sender: NSSegmentedControl) {
            let i = sender.selectedSegment
            guard parent.segments.indices.contains(i), parent.segments[i].isEnabled else { return }
            parent.selection = parent.segments[i].value
        }
    }
}

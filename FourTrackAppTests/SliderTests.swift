import XCTest
import UIKit
@testable import FourTrack

/// What a swipe on a slider (or on the bar above the play button) reports.
@MainActor
final class SliderTests: XCTestCase {
    private final class Pan: UIPanGestureRecognizer {
        var now = UIGestureRecognizer.State.possible, moved = CGPoint.zero, speed = CGPoint.zero
        override var state: UIGestureRecognizer.State {
            get { now }
            set { now = newValue }
        }
        override func translation(in view: UIView?) -> CGPoint { moved }
        override func velocity(in view: UIView?) -> CGPoint { speed }
    }

    private var said: [String] = []

    private func slider(_ axis: SliderAxis) -> AxisPan.Coordinator {
        said = []
        return AxisPan.Coordinator(AxisPan(
            axis: axis,
            onChanged: { self.said.append("\(Int($0))") },
            onEnded: { self.said.append("end") },
            onDoubleTap: nil
        ))
    }

    /// While the phone is busy, a quick swipe can arrive as a start and an end.
    func testTheEndOfAQuickSwipeCounts() {
        for (axis, first, last) in [
            (SliderAxis.horizontal, CGPoint(x: 4, y: 1), CGPoint(x: 120, y: 3)),
            (.vertical, CGPoint(x: 1, y: -4), CGPoint(x: 3, y: -120)),
        ] {
            let slider = slider(axis), pan = Pan()
            (pan.now, pan.moved) = (.began, first)
            slider.handlePan(pan)
            (pan.now, pan.moved) = (.ended, last)
            slider.handlePan(pan)
            XCTAssertEqual(said, ["4", "120", "end"])
        }
    }

    /// A touch the system takes away changes nothing more.
    func testACancelledSwipeStaysWhereItWas() {
        let slider = slider(.horizontal), pan = Pan()
        (pan.now, pan.moved) = (.changed, CGPoint(x: 30, y: 0))
        slider.handlePan(pan)
        (pan.now, pan.moved) = (.cancelled, CGPoint(x: 90, y: 0))
        slider.handlePan(pan)
        XCTAssertEqual(said, ["30", "end"])
    }

    func testOnlySwipesAlongTheSliderMoveIt() {
        let slider = slider(.horizontal), pan = Pan()
        (pan.speed, pan.moved) = (CGPoint(x: 200, y: 20), CGPoint(x: 9, y: 1))
        XCTAssertTrue(slider.gestureRecognizerShouldBegin(pan))
        (pan.speed, pan.moved) = (CGPoint(x: 20, y: 200), CGPoint(x: 1, y: 9))
        XCTAssertFalse(slider.gestureRecognizerShouldBegin(pan))
        // Without a speed yet, the way so far decides.
        (pan.speed, pan.moved) = (.zero, CGPoint(x: 9, y: 1))
        XCTAssertTrue(slider.gestureRecognizerShouldBegin(pan))
        (pan.speed, pan.moved) = (.zero, CGPoint(x: 1, y: 9))
        XCTAssertFalse(slider.gestureRecognizerShouldBegin(pan))
    }
}

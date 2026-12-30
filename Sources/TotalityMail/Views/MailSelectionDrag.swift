#if os(iOS)
import SwiftUI
import UIKit
import TotalityUI

/// One recognizer per list. Keep the original row positions as the header and rows
/// change size on entering selection. One-finger scrolling and swipes stay native.
@MainActor
final class MailSelectionDrag: NSObject, UIGestureRecognizerDelegate {
    let rows = NSHashTable<MailDragRow.Marker>.weakObjects()
    private weak var scroll: UIScrollView?
    private lazy var pan: UIPanGestureRecognizer = {
        let gesture = UIPanGestureRecognizer(target: self, action: #selector(track(_:)))
        gesture.minimumNumberOfTouches = 2
        gesture.maximumNumberOfTouches = 2
        gesture.delegate = self
        return gesture
    }()
    private var positions: [UUID: CGRect] = [:]
    private var initial = Set<UUID>()
    private var anchor: UUID?
    private weak var model: MailModel?

    func attachIfNeeded() {
        guard pan.view == nil else { return }
        var parent = rows.allObjects.first(where: { $0.window != nil })?.superview
        while let view = parent {
            if let list = view as? UIScrollView {
                scroll = list
                list.addGestureRecognizer(pan)
                return
            }
            parent = view.superview
        }
    }

    func detach() {
        pan.view?.removeGestureRecognizer(pan)
        scroll = nil
        anchor = nil
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        otherGestureRecognizer === scroll?.panGestureRecognizer
    }

    @objc private func track(_ gesture: UIPanGestureRecognizer) {
        let point = gesture.location(in: nil)
        if gesture.state == .began {
            positions.removeAll()
            anchor = nil
            let start = point.y - gesture.translation(in: nil).y
            for row in rows.allObjects where row.window != nil {
                let rect = row.convert(row.bounds, to: nil)
                positions[row.id] = rect
                if rect.insetBy(dx: 0, dy: -Space.s1).contains(CGPoint(x: point.x, y: start)) {
                    anchor = row.id
                    model = row.model
                }
            }
            guard let model, anchor != nil else { return }
            initial = model.selection
            scroll?.panGestureRecognizer.isEnabled = false
            scroll?.panGestureRecognizer.isEnabled = true
        }
        guard gesture.state == .began || gesture.state == .changed,
              let anchor, let model else { return }
        let nearest = positions.min { abs($0.value.midY - point.y) < abs($1.value.midY - point.y) }
        if let last = nearest?.key { model.selectRange(from: anchor, through: last, addingTo: initial) }
    }
}

struct MailDragRow: UIViewRepresentable {
    let id: UUID
    let model: MailModel
    let drag: MailSelectionDrag

    final class Marker: UIView {
        var id = UUID()
        weak var model: MailModel?
        weak var drag: MailSelectionDrag?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { drag?.attachIfNeeded() }
        }
    }

    func makeUIView(context: Context) -> Marker {
        let view = Marker()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: Marker, context: Context) {
        view.id = id
        view.model = model
        view.drag = drag
        drag.rows.add(view)
        drag.attachIfNeeded()
    }
}
#endif

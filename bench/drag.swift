// Real mouse drag for the Password Game runner (VM only): swift drag.swift X1 Y1 X2 Y2 [STEPS]
// Screen points, top-left origin. Posts mouse down, a series of drags, then mouse up, so a
// cross-origin view (Street View in an iframe) pans the way it does under a person's hand.
import CoreGraphics
import Foundation

let args = CommandLine.arguments.dropFirst().compactMap { Double($0) }
guard args.count >= 4 else {
  FileHandle.standardError.write("usage: drag X1 Y1 X2 Y2 [STEPS]\n".data(using: .utf8)!)
  exit(64)
}
let start = CGPoint(x: args[0], y: args[1])
let end = CGPoint(x: args[2], y: args[3])
let steps = max(2, Int(args.count > 4 ? args[4] : 20))

func post(_ type: CGEventType, _ point: CGPoint) {
  CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)?
    .post(tap: .cghidEventTap)
}

post(.mouseMoved, start)
usleep(80_000)
post(.leftMouseDown, start)
usleep(60_000)
for step in 1...steps {
  let t = Double(step) / Double(steps)
  post(.leftMouseDragged, CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t))
  usleep(15_000)
}
post(.leftMouseUp, end)

import SwiftUI

enum MapKey: CaseIterable {
  case left, right, up, down, child, sibling, edit, delete

  var input: String {
    switch self {
    case .left: UIKeyCommand.inputLeftArrow
    case .right: UIKeyCommand.inputRightArrow
    case .up: UIKeyCommand.inputUpArrow
    case .down: UIKeyCommand.inputDownArrow
    case .child: "\t"
    case .sibling: "\r"
    case .edit: " "
    case .delete: UIKeyCommand.inputDelete
    }
  }

  var direction: MindMapKeyboard.ArrowDirection? {
    switch self {
    case .left: .left
    case .right: .right
    case .up: .up
    case .down: .down
    default: nil
    }
  }

  var cardAction: MapCardAction? {
    switch self {
    case .child: .child
    case .sibling: .sibling
    case .edit: .edit
    case .delete: .delete
    default: nil
    }
  }
}

@MainActor final class MapKeyboardFocus {
  fileprivate weak var view: MapKeyView?
  func select() { view?.selectMap() }
  func abandon() { view?.leaveMap() }
}

struct MapKeyRoute: UIViewRepresentable {
  let focus: MapKeyboardFocus
  let enabled: Bool
  let action: (MapKey) -> Void

  func makeUIView(context: Context) -> MapKeyView {
    let view = MapKeyView()
    focus.view = view
    return view
  }
  func updateUIView(_ view: MapKeyView, context: Context) {
    view.action = enabled ? action : nil
    view.updateCommands()
  }
}

final class MapKeyView: UIView, UIGestureRecognizerDelegate {
  var action: ((MapKey) -> Void)?
  private lazy var commands = MapKey.allCases.map { key in
    let command = UIKeyCommand(input: key.input, modifierFlags: [], action: #selector(UIWindow.runMapCommand(_:)))
    command.wantsPriorityOverSystemBehavior = true
    return command
  }
  private lazy var outsideTouch: UITapGestureRecognizer = {
    let observer = UITapGestureRecognizer(target: nil, action: nil)
    observer.delegate = self
    observer.cancelsTouchesInView = false
    return observer
  }()
  fileprivate static let activeViews = NSMapTable<UIWindow, MapKeyView>.weakToWeakObjects()
  private weak var host: UIViewController?
  private weak var textInput: UIView?
  private var ownsInput = false

  override var canBecomeFirstResponder: Bool { ownsInput && action != nil && textInput == nil }
  override func point(inside point: CGPoint, with event: UIEvent?) -> Bool { false }

  func selectMap() {
    guard let window, action != nil, !ownsInput else { return }
    Self.activeViews.object(forKey: window)?.leaveMap()
    window.endEditing(true)
    ownsInput = true
    Self.activeViews.setObject(self, forKey: window)
    window.addGestureRecognizer(outsideTouch)
    let center = NotificationCenter.default
    for name in [UITextField.textDidBeginEditingNotification, UITextView.textDidBeginEditingNotification] {
      center.addObserver(self, selector: #selector(fieldBegan(_:)), name: name, object: nil)
    }
    for name in [UITextField.textDidEndEditingNotification, UITextView.textDidEndEditingNotification] {
      center.addObserver(self, selector: #selector(fieldEnded(_:)), name: name, object: nil)
    }
    updateCommands()
  }

  func updateCommands() {
    let next = ownsInput && action != nil && textInput == nil ? window?.rootViewController : nil
    guard next !== host else { return }
    if let host { commands.forEach(host.removeKeyCommand) }
    host = next
    if let next {
      commands.forEach(next.addKeyCommand)
      becomeFirstResponder()
    } else if isFirstResponder { resignFirstResponder() }
  }

  func leaveMap() {
    ownsInput = false
    textInput = nil
    NotificationCenter.default.removeObserver(self)
    updateCommands()
    if let window, Self.activeViews.object(forKey: window) === self {
      Self.activeViews.removeObject(forKey: window)
    }
    outsideTouch.view?.removeGestureRecognizer(outsideTouch)
  }

  @objc private func fieldBegan(_ notification: Notification) {
    guard let field = notification.object as? UIView, field.window === window else { return }
    guard bounds.intersects(field.convert(field.bounds, to: self)) else { leaveMap(); return }
    textInput = field
    updateCommands()
  }

  @objc private func fieldEnded(_ notification: Notification) {
    guard let field = notification.object as? UIView, field === textInput else { return }
    textInput = nil
    updateCommands()
  }

  override func willMove(toWindow newWindow: UIWindow?) {
    if newWindow !== window { leaveMap() }
    super.willMove(toWindow: newWindow)
  }
  func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
    if !bounds.contains(touch.location(in: self)) || host?.presentedViewController != nil {
      leaveMap()
    }
    return false
  }
}
private extension UIWindow {
  @objc func runMapCommand(_ command: UIKeyCommand) {
    guard let view = MapKeyView.activeViews.object(forKey: self),
          rootViewController?.presentedViewController == nil,
          let key = MapKey.allCases.first(where: { $0.input == command.input }) else { return }
    // Finish dispatching the current press before inserting a focused title
    // field. Otherwise the same Tab can move focus out of the new editor.
    DispatchQueue.main.async { [weak self, weak view] in
      guard let self, let view, MapKeyView.activeViews.object(forKey: self) === view else { return }
      view.action?(key)
    }
  }
}

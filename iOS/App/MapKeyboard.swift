import SwiftUI

enum MapKey: CaseIterable {
  case left, right, up, down, child, sibling, edit, delete
  case selectAll, copySelection, finishSelection, focusBranch, leaveBranch

  static let selectionKeys: [Self] = [.selectAll, .copySelection, .finishSelection]
  static let cardKeys = allCases.filter { !selectionKeys.contains($0) && $0 != .leaveBranch }

  var modifiers: UIKeyModifierFlags {
    switch self {
    case .selectAll, .copySelection, .focusBranch: .command
    default: []
    }
  }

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
    case .selectAll: "a"
    case .copySelection: "c"
    case .focusBranch: "."
    case .finishSelection, .leaveBranch: UIKeyCommand.inputEscape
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
  func finishTitle() { view?.window?.endEditing(true) }
}

struct MapKeyRoute: UIViewRepresentable {
  let focus: MapKeyboardFocus
  let enabled: Bool
  var keys = MapKey.cardKeys
  let action: (MapKey) -> Void

  func makeUIView(context: Context) -> MapKeyView {
    let view = MapKeyView(keys: keys)
    view.action = enabled ? action : nil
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
  fileprivate let keys: [MapKey]
  private var focusOnAttachment: Bool

  init(frame: CGRect = .zero, keys: [MapKey] = MapKey.cardKeys) {
    self.keys = keys
    focusOnAttachment = keys == MapKey.selectionKeys || keys.contains(.leaveBranch)
    super.init(frame: frame)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  private lazy var commands = keys.map { key in
    let command = UIKeyCommand(input: key.input, modifierFlags: key.modifiers, action: #selector(UIWindow.runMapCommand(_:)))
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
    LectureKeys.Host.active.object(forKey: window)?.updateCommands()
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
      LectureKeys.Host.active.object(forKey: window)?.updateCommands()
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

  override func didMoveToWindow() {
    super.didMoveToWindow()
    // The Select overlay can appear before its UIView has a window.
    // Register once, without reclaiming focus after a document tap.
    if window != nil, focusOnAttachment {
      focusOnAttachment = false
      selectMap()
    }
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

  // iPadOS can route the system Edit menu directly to the first responder
  // instead of invoking a custom key command on the hosting controller.
  override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
    if action == #selector(selectAll(_:)) || action == #selector(copy(_:)) {
      return canBecomeFirstResponder && keys.contains(.selectAll)
    }
    return super.canPerformAction(action, withSender: sender)
  }

  override func selectAll(_ sender: Any?) { enqueue(.selectAll) }
  override func copy(_ sender: Any?) { enqueue(.copySelection) }

  fileprivate func enqueue(_ key: MapKey) {
    guard let window, keys.contains(key), canBecomeFirstResponder,
          window.rootViewController?.presentedViewController == nil else { return }
    // Finish dispatching the current press before inserting a focused title
    // field. Otherwise the same Tab can move focus out of the new editor.
    DispatchQueue.main.async { [weak self, weak window] in
      guard let self, let window, Self.activeViews.object(forKey: window) === self,
            self.canBecomeFirstResponder, window.rootViewController?.presentedViewController == nil else { return }
      self.action?(key)
    }
  }
}

private extension UIWindow {
  @objc func runMapCommand(_ command: UIKeyCommand) {
    guard let view = MapKeyView.activeViews.object(forKey: self),
          let key = view.keys.first(where: { $0.input == command.input && $0.modifiers == command.modifierFlags }) else { return }
    view.enqueue(key)
  }
}

// SwiftUI keyboardShortcut can keep the original playhead and collapse
// shifted arrow variants. Register native shortcuts only for the owning window.
struct LectureKeys: UIViewRepresentable {
  let action: (Double) -> Void
  func makeUIView(context: Context) -> Host { Host() }
  func updateUIView(_ view: Host, context: Context) { view.action = action }

  final class Host: UIView {
    static let active = NSMapTable<UIWindow, Host>.weakToWeakObjects()
    var action: ((Double) -> Void)?
    private weak var controller: UIViewController?
    private weak var editing: UIView?
    private lazy var commands: [UIKeyCommand] = {
      let left = UIKeyCommand.inputLeftArrow, right = UIKeyCommand.inputRightArrow
      return ["j", "k", "l", left, right, left, right].enumerated().map { i, key in
        let item = UIKeyCommand(input: key, modifierFlags: i >= 5 ? .shift : [],
                                action: #selector(UIWindow.runLectureCommand(_:)))
        item.wantsPriorityOverSystemBehavior = true
        return item
      }
    }()

    override func willMove(toWindow next: UIWindow?) {
      if let window, window !== next {
        if Self.active.object(forKey: window) === self { Self.active.removeObject(forKey: window) }
        NotificationCenter.default.removeObserver(self)
        editing = nil
        updateCommands()
      }
      super.willMove(toWindow: next)
    }

    override func didMoveToWindow() {
      super.didMoveToWindow()
      guard let window else { return }
      let previous = Self.active.object(forKey: window)
      Self.active.setObject(self, forKey: window)
      previous?.updateCommands()
      for name in [UITextField.textDidBeginEditingNotification, UITextView.textDidBeginEditingNotification,
                   UITextField.textDidEndEditingNotification, UITextView.textDidEndEditingNotification] {
        NotificationCenter.default.addObserver(self, selector: #selector(field(_:)), name: name, object: nil)
      }
      updateCommands()
    }

    @objc private func field(_ note: Notification) {
      guard let field = note.object as? UIView, field.window === window else { return }
      if note.name == UITextView.textDidBeginEditingNotification || note.name == UITextField.textDidBeginEditingNotification {
        editing = field
      } else if editing === field { editing = nil }
      updateCommands()
    }

    func updateCommands() {
      let next = window.flatMap { window in
        editing == nil && Self.active.object(forKey: window) === self &&
        MapKeyView.activeViews.object(forKey: window) == nil ? window.rootViewController : nil
      }
      guard controller !== next else { return }
      if let controller { commands.forEach(controller.removeKeyCommand) }
      controller = next
      if let next { commands.forEach(next.addKeyCommand) }
    }
  }
}

private extension UIWindow {
  @objc func runLectureCommand(_ command: UIKeyCommand) {
    guard let host = LectureKeys.Host.active.object(forKey: self), host.window === self,
          rootViewController?.presentedViewController == nil else { return }
    let step = command.modifierFlags.contains(.shift) ? 15.0 : 5.0
    switch command.input {
    case "k": host.action?(0)
    case "j", UIKeyCommand.inputLeftArrow: host.action?(-step)
    case "l", UIKeyCommand.inputRightArrow: host.action?(step)
    default: break
    }
  }
}

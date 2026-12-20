import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Allows Android TV D-pad Up/Down to exit single-line text fields and ensures
/// pressing Back/Escape exits an active text field before popping the route or app.
///
/// Must wrap [MaterialApp] so its [WidgetsBindingObserver] is registered ahead
/// of [MaterialApp]'s Navigator observer, while [wrapAppChild] sits inside
/// [MaterialApp.builder] below [DefaultTextEditingShortcuts].
class TvTextFieldNavigationScope extends StatefulWidget {
  final Widget child;

  const TvTextFieldNavigationScope({super.key, required this.child});

  /// Returns the currently focused node, resolving pending synchronous scope
  /// updates ahead of [FocusManager.instance.applyFocusChangesIfNeeded].
  static FocusNode? _effectiveFocusedNode() {
    FocusNode? node = FocusManager.instance.rootScope;
    while (node is FocusScopeNode && node.focusedChild != null) {
      node = node.focusedChild;
    }
    if (node == FocusManager.instance.rootScope) {
      return FocusManager.instance.primaryFocus;
    }
    return node;
  }

  static EditableText? _editableTextForNode(FocusNode? node) {
    final ctx = node?.context;
    if (ctx == null) return null;
    if (ctx.widget is EditableText) {
      return ctx.widget as EditableText;
    }
    return ctx.findAncestorWidgetOfExactType<EditableText>();
  }

  static Object? _enclosingInputWidget(FocusNode? node) {
    final ctx = node?.context;
    if (ctx == null) return null;
    return ctx.findAncestorWidgetOfExactType<TextField>() ??
        ctx.findAncestorWidgetOfExactType<InputDecorator>();
  }

  static bool _isValidExitTarget(FocusNode from, Object? fromOwner, FocusNode? candidate) {
    if (candidate == null || candidate == from || candidate is FocusScopeNode) {
      return false;
    }
    if (fromOwner != null && identical(_enclosingInputWidget(candidate), fromOwner)) {
      return false;
    }
    return true;
  }

  static void _clearNodesFromFocusHistory(Iterable<FocusNode> nodes) {
    for (final node in nodes) {
      if (node.parent == null) continue;
      // Only nodes that have focus or are currently _markedForFocus are removed by
      // unfocus(), so request focus first before evicting from scope history.
      node.requestFocus();
      node.unfocus(disposition: UnfocusDisposition.previouslyFocusedChild);
    }
  }

  /// Returns the currently focused [EditableText] widget, or `null` if focus is
  /// not inside a text input.
  static EditableText? focusedEditableText() => _editableTextForNode(_effectiveFocusedNode());

  /// Moves focus vertically away from [current], retrying once if Flutter's
  /// directional traversal history pops a stale opposite-direction entry
  /// pointing back to [current] itself, then falling back to linear traversal
  /// while skipping decoration buttons (prefixIcon/suffixIcon) inside the same input.
  static bool _moveFocusOutVertically(FocusNode current, TraversalDirection direction) {
    final fromOwner = _enclosingInputWidget(current);
    final moved = current.focusInDirection(direction);
    var target = _effectiveFocusedNode();
    if (_isValidExitTarget(current, fromOwner, target)) {
      return true;
    }
    if (moved) {
      final retryFrom = target ?? current;
      retryFrom.focusInDirection(direction);
      target = _effectiveFocusedNode();
      if (_isValidExitTarget(current, fromOwner, target)) {
        return true;
      }
    }

    if (_effectiveFocusedNode() != current) {
      current.requestFocus();
    }
    final seen = <FocusNode>{current};
    var probe = current;
    for (var step = 0; step < 4; step++) {
      final advanced =
          direction == TraversalDirection.up ? probe.previousFocus() : probe.nextFocus();
      target = _effectiveFocusedNode();
      if (_isValidExitTarget(current, fromOwner, target)) {
        return true;
      }
      if (!advanced || target == null || !seen.add(target)) {
        break;
      }
      probe = target;
    }

    if (_effectiveFocusedNode() != current) {
      current.requestFocus();
    }
    return false;
  }

  /// Exits an active text field if one is currently focused.
  /// Returns `true` when focus was inside an [EditableText] and handled.
  static bool exitFocusedTextField() {
    final initial = _effectiveFocusedNode();
    if (_editableTextForNode(initial) == null || initial == null) {
      return false;
    }

    // Step past consecutive stacked TextFields (e.g. Host -> Port) so Back
    // leaves text editing for a non-input control in one press.
    final visited = <FocusNode>{initial};
    for (final direction in const [TraversalDirection.down, TraversalDirection.up]) {
      if (_effectiveFocusedNode() != initial) {
        initial.requestFocus();
      }
      var current = initial;
      for (var step = 0; step < 6; step++) {
        if (!_moveFocusOutVertically(current, direction)) {
          break;
        }
        final next = _effectiveFocusedNode();
        if (next == null || next is FocusScopeNode) break;
        if (_editableTextForNode(next) == null) {
          // Evict all traversed TextFields from scope history so unmounting `next`
          // won't bounce focus back into a text box and reopen the soft keyboard.
          _clearNodesFromFocusHistory(visited);
          next.requestFocus();
          return true;
        }
        if (!visited.add(next)) break;
        current = next;
      }
    }

    _clearNodesFromFocusHistory(visited);
    if (_editableTextForNode(_effectiveFocusedNode()) != null) {
      _effectiveFocusedNode()?.unfocus();
    }
    return true;
  }

  /// Intercepts vertical D-pad navigation on single-line [TextField]s and
  /// Back/Escape keys before [DefaultTextEditingShortcuts] consumes them.
  static KeyEventResult handleKeyEvent(KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }

    final hw = HardwareKeyboard.instance;
    if (hw.isShiftPressed || hw.isControlPressed || hw.isAltPressed || hw.isMetaPressed) {
      return KeyEventResult.ignored;
    }

    final current = _effectiveFocusedNode();
    final editable = _editableTextForNode(current);
    if (editable == null || current == null) {
      return KeyEventResult.ignored;
    }

    final key = event.logicalKey;
    if (event is KeyDownEvent &&
        (key == LogicalKeyboardKey.goBack || key == LogicalKeyboardKey.escape)) {
      exitFocusedTextField();
      return KeyEventResult.handled;
    }

    if (editable.maxLines == 1) {
      if (key == LogicalKeyboardKey.arrowUp) {
        _moveFocusOutVertically(current, TraversalDirection.up);
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.arrowDown) {
        _moveFocusOutVertically(current, TraversalDirection.down);
        return KeyEventResult.handled;
      }
    }

    return KeyEventResult.ignored;
  }

  /// Wraps [MaterialApp.builder]'s child so key interception sits below
  /// [DefaultTextEditingShortcuts] and above all routes and dialogs.
  /// Must be paired with [TvTextFieldNavigationScope] outside [MaterialApp].
  static Widget wrapAppChild(BuildContext context, Widget? child) {
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: (_, event) => handleKeyEvent(event),
      child: child ?? const SizedBox.shrink(),
    );
  }

  @override
  State<TvTextFieldNavigationScope> createState() => _TvTextFieldNavigationScopeState();
}

class _TvTextFieldNavigationScopeState extends State<TvTextFieldNavigationScope>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    // Register before MaterialApp mounts its Navigator observer so Back exits an
    // open TextField ahead of route/dialog/app pop.
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Future<bool> didPopRoute() async {
    return TvTextFieldNavigationScope.exitFocusedTextField();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

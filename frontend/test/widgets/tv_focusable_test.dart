import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_app/widgets/tv_focusable.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'swapping an external FocusNode between rows rebinds onKeyEvent cleanly in both orders and clears it on dispose',
    (tester) async {
      final sharedNode = FocusNode();
      addTearDown(sharedNode.dispose);

      var selected = 0;
      var tapsA = 0;
      var tapsB = 0;
      var rightA = 0;
      var rightB = 0;

      late StateSetter rebuild;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                rebuild = setState;
                return Column(
                  children: [
                    TvFocusable(
                      focusNode: selected == 0 ? sharedNode : null,
                      onTap: () => tapsA++,
                      onRight: () => rightA++,
                      child: const Text('Row A'),
                    ),
                    TvFocusable(
                      focusNode: selected == 1 ? sharedNode : null,
                      onTap: () => tapsB++,
                      onRight: () => rightB++,
                      child: const Text('Row B'),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      );
      await tester.pump();

      // Swap A -> B (A updates before B).
      rebuild(() => selected = 1);
      await tester.pump();

      sharedNode.requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();

      expect(tapsA, 0);
      expect(rightA, 0);
      expect(tapsB, 1);
      expect(rightB, 1);

      // Row A's new internal FocusNode handles key events independently.
      Focus.of(tester.element(find.text('Row A'))).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pump();

      expect(tapsA, 1);
      expect(tapsB, 1);

      // Swap B -> A (A updates before B; B must not clear A's new handler).
      rebuild(() => selected = 0);
      await tester.pump();

      sharedNode.requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();

      expect(tapsA, 2);
      expect(rightA, 1);
      expect(tapsB, 1);
      expect(rightB, 1);

      // Row B's new internal FocusNode handles key events independently.
      Focus.of(tester.element(find.text('Row B'))).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pump();

      expect(tapsB, 2);

      // Disposing the widget holding sharedNode clears onKeyEvent.
      await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
      expect(sharedNode.onKeyEvent, isNull);
    },
  );
}

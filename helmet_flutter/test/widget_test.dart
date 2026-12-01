import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:helmet_monitor/detection.dart';
import 'package:helmet_monitor/main.dart';

void main() {
  testWidgets('renders the detection overlay painter', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: SizedBox(
          width: 320,
          height: 320,
          child: CustomPaint(
            painter: DetectionPainter([
              Detection(
                left: 0.2,
                top: 0.2,
                right: 0.8,
                bottom: 0.8,
                label: 'NO HELMET',
                confidence: 0.9,
              ),
            ]),
          ),
        ),
      ),
    );

    expect(
      find.byWidgetPredicate(
        (widget) => widget is CustomPaint && widget.painter is DetectionPainter,
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });
}

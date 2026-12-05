import 'package:flutter_test/flutter_test.dart';

import 'package:make4k/main.dart';

void main() {
  testWidgets('Home screen shows app name and drop hint', (tester) async {
    await tester.pumpWidget(const Make4KApp());

    expect(find.text('Make4K'), findsOneWidget);
    expect(find.text('Drop images here to upscale them to 4K'), findsOneWidget);
  });
}

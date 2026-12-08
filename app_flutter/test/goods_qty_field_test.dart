import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tram_flutter/features/reports/goods_check_screen.dart';

void main() {
  testWidgets('ô Ra / Về: nút + không đóng bàn phím, hiện kết quả, rời ô thì ra số cuối', (tester) async {
    double? last;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Column(children: [
          GoodsQtyField(label: 'Ra', initial: 0, onChanged: (v) => last = v),
          const TextField(key: Key('other')),
        ]),
      ),
    ));
    expect(find.text('+'), findsNothing); // chưa chạm ô thì chưa hiện nút phép tính
    await tester.tap(find.byType(TextField).first);
    await tester.pump();
    await tester.enterText(find.byType(TextField).first, '2,5');
    await tester.pump();
    await tester.tap(find.text('+'));
    await tester.pump();
    expect(tester.testTextInput.hasAnyClients, isTrue);
    expect(find.text('+'), findsOneWidget); // vẫn đang nhập
    await tester.enterText(find.byType(TextField).first, '2,5+1,2');
    await tester.pump();
    expect(find.text('= 3,7'), findsOneWidget);
    expect(last, 3.7);

    await tester.enterText(find.byType(TextField).first, '2,5+');
    await tester.pump();
    expect(find.text('Phép tính chưa đúng'), findsOneWidget);

    await tester.enterText(find.byType(TextField).first, '4x2,5');
    await tester.pump();
    await tester.tap(find.byKey(const Key('other')));
    await tester.pump();
    expect(find.text('10'), findsOneWidget); // phép tính đã thay bằng số cuối
    expect(find.text('+'), findsNothing);
    expect(last, 10);
  });

  testWidgets('nút phép tính chèn đúng chỗ con trỏ', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: GoodsQtyField(label: 'Về', initial: 3, onChanged: (_) {})),
    ));
    await tester.tap(find.byType(TextField));
    await tester.pump();
    final field = tester.widget<TextField>(find.byType(TextField));
    field.controller!.selection = const TextSelection.collapsed(offset: 1);
    await tester.tap(find.text('×'));
    await tester.pump();
    expect(field.controller!.text, '3x');
    expect(find.text('Phép tính chưa đúng'), findsOneWidget);
  });
}

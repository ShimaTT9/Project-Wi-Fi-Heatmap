import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

// เปลี่ยน import ให้ตรงกับชื่อโปรเจกต์ของคุณ
import 'package:my_first_app/main.dart';

void main() {
  testWidgets('SignalScout App starts successfully', (
    WidgetTester tester,
  ) async {
    // สั่งให้ระบบเทสจำลองการเปิดแอป SignalScoutPro
    await tester.pumpWidget(const MaterialApp(home: SignalScoutPro()));

    // ตรวจสอบเบื้องต้นว่าแอปเปิดขึ้นมาและมีคำว่า 'Wi-Fi Analysis' แสดงบนหน้าจอหรือไม่
    expect(find.text('Wi-Fi Analysis'), findsOneWidget);
  });
}

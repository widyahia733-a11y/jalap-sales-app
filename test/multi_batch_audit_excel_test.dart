import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jalap_sales_app/core/constants/al_rabie_catalog.dart';
import 'package:jalap_sales_app/core/constants/app_constants.dart';
import 'package:jalap_sales_app/core/models/audit_batch_model.dart';
import 'package:jalap_sales_app/core/utils/excel_exporter.dart';
import 'package:jalap_sales_app/core/utils/offline_sync_service.dart';
import 'package:jalap_sales_app/core/widgets/flexible_batch_date_picker.dart';
import 'package:jalap_sales_app/features/auth/data/models/user_profile_model.dart';
import 'package:jalap_sales_app/features/reports/presentation/pages/reports_page.dart';
import 'package:jalap_sales_app/features/sales_rep/presentation/pages/sales_rep_field_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// قارئ بسيط لأرشيف ZIP (STORE) للتحقق من سلامة ملف .xlsx المُصدّر
Map<String, Uint8List> _readZipStoreEntries(Uint8List zipBytes) {
  final ByteData bd = ByteData.sublistView(zipBytes);
  final Map<String, Uint8List> entries = <String, Uint8List>{};
  int offset = 0;

  while (offset + 30 <= zipBytes.length) {
    final int sig = bd.getUint32(offset, Endian.little);
    if (sig != 0x04034B50) break;

    final int compMethod = bd.getUint16(offset + 8, Endian.little);
    expect(compMethod, 0, reason: 'Expected STORE compression method');
    final int compSize = bd.getUint32(offset + 18, Endian.little);
    final int nameLen = bd.getUint16(offset + 26, Endian.little);
    final int extraLen = bd.getUint16(offset + 28, Endian.little);

    final int nameStart = offset + 30;
    final int dataStart = nameStart + nameLen + extraLen;
    final int dataEnd = dataStart + compSize;

    final String name = utf8.decode(zipBytes.sublist(nameStart, nameStart + nameLen));
    entries[name] = zipBytes.sublist(dataStart, dataEnd);
    offset = dataEnd;
  }
  return entries;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Flexible Date Parsing', () {
    test('parses D/M/YYYY, YYYY-MM-DD, and Arabic digits freely', () {
      expect(parseFlexibleBatchDateInput('10/9/2027'), DateTime(2027, 9, 10));
      expect(parseFlexibleBatchDateInput('15-02-2027'), DateTime(2027, 2, 15));
      expect(parseFlexibleBatchDateInput('2027-03-20'), DateTime(2027, 3, 20));
      expect(parseFlexibleBatchDateInput('١٠/٩/٢٠٢٧'), DateTime(2027, 9, 10));
      expect(parseFlexibleBatchDateInput('31/2/2027'), isNull);
      expect(parseFlexibleBatchDateInput('invalid'), isNull);
    });
  });

  group('Multi-Batch Storage & Multi-Sheet Excel Export', () {
    test(
      'stores two dated batches for same product & outlet independently and exports valid multi-sheet .xlsx',
      () async {
        SharedPreferences.setMockInitialValues(<String, Object>{});
        final offlineSync = OfflineSyncService.instance;
        await offlineSync.initialize();

        final product = AlRabieCatalog.items.first;
        const outletA = 'بقالة السعادة';
        const outletB = 'سوبر ماركت النور';

        final batch1 = AuditProductBatch(
          id: 'BATCH-1',
          outletName: outletA,
          wCode: 'WH-01',
          wName: 'مخزن فرع صنعاء',
          productId: product.id,
          productCode: product.code,
          productName: product.name,
          cartonQty: 300,
          packQty: 0,
          batchDate: DateTime(2027, 9, 10),
          updatedAt: DateTime(2026, 12, 23, 10, 0),
          isSubmitted: true,
        );
        final batch2 = AuditProductBatch(
          id: 'BATCH-2',
          outletName: outletA,
          wCode: 'WH-01',
          wName: 'مخزن فرع صنعاء',
          productId: product.id,
          productCode: product.code,
          productName: product.name,
          cartonQty: 120,
          packQty: 6,
          batchDate: DateTime(2027, 2, 15),
          updatedAt: DateTime(2026, 12, 23, 10, 1),
          isSubmitted: true,
        );
        final batchOutletB = AuditProductBatch(
          id: 'BATCH-3',
          outletName: outletB,
          wCode: 'WH-01',
          wName: 'مخزن فرع صنعاء',
          productId: product.id,
          productCode: product.code,
          productName: product.name,
          cartonQty: 50,
          packQty: 0,
          batchDate: DateTime(2027, 3, 25),
          updatedAt: DateTime(2026, 12, 23, 10, 2),
          isSubmitted: true,
        );

        await offlineSync.saveAuditBatches(<Map<String, dynamic>>[
          batch1.toJson(),
          batch2.toJson(),
          batchOutletB.toJson(),
        ]);

        final loaded = offlineSync
            .getCachedAuditBatches()
            .map(AuditProductBatch.fromJson)
            .toList();
        expect(loaded.length, 3);
        expect(
          loaded.where((b) => b.outletName == outletA && b.productId == product.id).length,
          2,
        );
        expect(loaded[0].batchDateIso, '2027-09-10');
        expect(loaded[0].cartonQty, 300);
        expect(loaded[1].batchDateIso, '2027-02-15');
        expect(loaded[1].cartonQty, 120);
        expect(loaded[2].outletName, outletB);
        expect(loaded[2].batchDateIso, '2027-03-25');

        // محاكاة طابور المزامنة لرفع الدفعتين كسجلين مستقلين دون دمج
        await offlineSync.enqueueOrSyncOperation(
          table: AppConstants.tableInventoryAudits,
          payload: <String, dynamic>{
            'product_id': product.id,
            'stock_qty': batch1.cartonQty,
            'batch_date': batch1.batchDateIso,
            'audit_date': DateTime(2026, 12, 23, 10, 0).toIso8601String(),
          },
        );
        await offlineSync.enqueueOrSyncOperation(
          table: AppConstants.tableInventoryAudits,
          payload: <String, dynamic>{
            'product_id': product.id,
            'stock_qty': batch2.cartonQty,
            'batch_date': batch2.batchDateIso,
            'audit_date': DateTime(2026, 12, 23, 10, 1).toIso8601String(),
          },
        );

        final queue = offlineSync.getPendingQueue();
        expect(queue.length, 2);
        expect(queue[0].id != queue[1].id, isTrue);
        expect(queue[0].payload['stock_qty'], 300);
        expect(queue[1].payload['stock_qty'], 120);

        // اختبار تصدير ملف Excel متعدد الأوراق (.xlsx): الورقة الرئيسية + ورقة تفاصيل تواريخ المنافذ
        final mainRows = <List<ExcelCellValue>>[
          const <ExcelCellValue>[
            ExcelCellValue.text('التاريخ والوقت', styleIndex: 1),
            ExcelCellValue.text('نوع الحركة', styleIndex: 1),
            ExcelCellValue.text('المندوب', styleIndex: 1),
            ExcelCellValue.text('الفرع', styleIndex: 1),
            ExcelCellValue.text('كود المخزن (W_CODE)', styleIndex: 1),
            ExcelCellValue.text('العميل', styleIndex: 1),
            ExcelCellValue.text('رقم الصنف (I_CODE)', styleIndex: 1),
            ExcelCellValue.text('اسم الصنف', styleIndex: 1),
            ExcelCellValue.text('الكمية (كرتون)', styleIndex: 1),
            ExcelCellValue.text('الحالة', styleIndex: 1),
          ],
          <ExcelCellValue>[
            const ExcelCellValue.text('2026-12-23  10:00'),
            const ExcelCellValue.text('جرد ميداني'),
            const ExcelCellValue.text('مندوب اختبار'),
            const ExcelCellValue.text('فرع صنعاء'),
            const ExcelCellValue.text('WH-01'),
            const ExcelCellValue.text(outletA),
            ExcelCellValue.text(product.code),
            ExcelCellValue.text(product.name),
            const ExcelCellValue.number(300),
            const ExcelCellValue.text('محفوظ'),
          ],
          <ExcelCellValue>[
            const ExcelCellValue.text('2026-12-23  10:00'),
            const ExcelCellValue.text('جرد ميداني'),
            const ExcelCellValue.text('مندوب اختبار'),
            const ExcelCellValue.text('فرع صنعاء'),
            const ExcelCellValue.text('WH-01'),
            const ExcelCellValue.text(outletA),
            ExcelCellValue.text(product.code),
            ExcelCellValue.text(product.name),
            const ExcelCellValue.number(120),
            const ExcelCellValue.text('محفوظ'),
          ],
        ];

        final detailSheet = ExcelWorksheetData(
          sheetName: 'تفاصيل تواريخ المنافذ',
          rows: <List<ExcelCellValue>>[
            const <ExcelCellValue>[
              ExcelCellValue.text('المنفذ / البقالة', styleIndex: 1),
              ExcelCellValue.text('الفرع', styleIndex: 1),
              ExcelCellValue.text('كود المخزن (W_CODE)', styleIndex: 1),
              ExcelCellValue.text('رقم الصنف (I_CODE)', styleIndex: 1),
              ExcelCellValue.text('اسم الصنف', styleIndex: 1),
              ExcelCellValue.text('تاريخ الصنف / الدفعة', styleIndex: 1),
              ExcelCellValue.text('الكمية (كرتون)', styleIndex: 1),
              ExcelCellValue.text('الكمية (عبوة)', styleIndex: 1),
              ExcelCellValue.text('متابعة الحركة (3-6 أشهر)', styleIndex: 1),
              ExcelCellValue.text('المندوب', styleIndex: 1),
              ExcelCellValue.text('تاريخ الجرد', styleIndex: 1),
            ],
            <ExcelCellValue>[
              const ExcelCellValue.text(outletA),
              const ExcelCellValue.text('فرع صنعاء'),
              const ExcelCellValue.text('WH-01'),
              ExcelCellValue.text(product.code),
              ExcelCellValue.text(product.name),
              const ExcelCellValue.text('2027-02-15'),
              const ExcelCellValue.number(120),
              const ExcelCellValue.number(6),
              const ExcelCellValue.text('متابعة عاجلة (0 - 3 أشهر)'),
              const ExcelCellValue.text('مندوب اختبار'),
              const ExcelCellValue.text('2026-12-23  10:01'),
            ],
            <ExcelCellValue>[
              const ExcelCellValue.text(outletA),
              const ExcelCellValue.text('فرع صنعاء'),
              const ExcelCellValue.text('WH-01'),
              ExcelCellValue.text(product.code),
              ExcelCellValue.text(product.name),
              const ExcelCellValue.text('2027-09-10'),
              const ExcelCellValue.number(300),
              const ExcelCellValue.number(0),
              const ExcelCellValue.text('أكثر من 6 أشهر'),
              const ExcelCellValue.text('مندوب اختبار'),
              const ExcelCellValue.text('2026-12-23  10:00'),
            ],
          ],
        );

        final xlsxBytes = ExcelExporter.buildXlsxBytes(
          sheetName: 'تقرير جلب الميداني',
          rows: mainRows,
          extraSheets: <ExcelWorksheetData>[detailSheet],
        );

        final zipEntries = _readZipStoreEntries(xlsxBytes);
        expect(zipEntries.containsKey('[Content_Types].xml'), isTrue);
        expect(zipEntries.containsKey('xl/workbook.xml'), isTrue);
        expect(zipEntries.containsKey('xl/_rels/workbook.xml.rels'), isTrue);
        expect(zipEntries.containsKey('xl/worksheets/sheet1.xml'), isTrue);
        expect(zipEntries.containsKey('xl/worksheets/sheet2.xml'), isTrue);

        final contentTypes = utf8.decode(zipEntries['[Content_Types].xml']!);
        expect(contentTypes, contains('/xl/worksheets/sheet1.xml'));
        expect(contentTypes, contains('/xl/worksheets/sheet2.xml'));

        final workbookXml = utf8.decode(zipEntries['xl/workbook.xml']!);
        expect(workbookXml, contains('تقرير جلب الميداني'));
        expect(workbookXml, contains('تفاصيل تواريخ المنافذ'));

        final sheet1Xml = utf8.decode(zipEntries['xl/worksheets/sheet1.xml']!);
        expect(sheet1Xml, contains('rightToLeft="1"'));
        expect(sheet1Xml, contains('كود المخزن (W_CODE)'));
        expect(sheet1Xml, contains('رقم الصنف (I_CODE)'));
        expect(sheet1Xml, contains('<v>300</v>'));
        expect(sheet1Xml, contains('<v>120</v>'));

        final sheet2Xml = utf8.decode(zipEntries['xl/worksheets/sheet2.xml']!);
        expect(sheet2Xml, contains('rightToLeft="1"'));
        expect(sheet2Xml, contains('بقالة السعادة'));
        expect(sheet2Xml, contains('2027-02-15'));
        expect(sheet2Xml, contains('2027-09-10'));
        expect(sheet2Xml, contains(product.name));
        expect(sheet2Xml, contains('<v>120</v>'));
        expect(sheet2Xml, contains('<v>300</v>'));
      },
    );
  });

  group('SalesRepFieldPage Multi-Batch UI', () {
    testWidgets(
      'allows adding two dated batches for one product in the same outlet and submits both',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(600, 1400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        SharedPreferences.setMockInitialValues(<String, Object>{});
        await OfflineSyncService.instance.initialize();
        OfflineSyncService.instance.setOfflineMode(true);

        const rep = UserProfileModel(
          id: 'rep-test-1',
          email: 'rep1@jalap.com',
          username: 'rep1',
          fullName: 'مندوب الاختبار',
          role: 'sales_rep',
          branchId: 'فرع صنعاء',
          branchNumber: 1,
          isActive: true,
        );

        await tester.pumpWidget(
          MaterialApp(
            home: SalesRepFieldPage(
              userProfile: rep,
              isSigningOut: false,
              onSignOut: () {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        // إدخال اسم البقالة / المنفذ
        await tester.enterText(
          find.byType(TextField).first,
          'بقالة السعادة',
        );
        await tester.pump();

        // الضغط على "إضافة دفعة/تاريخ" لأول صنف ظاهر لإنشاء دفعتين مستقلتين لنفس الصنف
        final addBatchBtn = find.text('إضافة دفعة/تاريخ').first;
        await tester.ensureVisible(addBatchBtn);
        await tester.tap(addBatchBtn);
        await tester.pumpAndSettle();

        expect(find.text('دفعة 1'), findsOneWidget);
        expect(find.text('دفعة 2'), findsOneWidget);

        // تعيين تاريخ دفعة 1: 10/9/2027 عبر نافذة التاريخ المرنة
        final datePickers = find.text('تحديد تاريخ الصنف');
        await tester.ensureVisible(datePickers.first);
        await tester.pumpAndSettle();
        await tester.tap(datePickers.first);
        await tester.pumpAndSettle();

        await tester.enterText(
          find.widgetWithText(TextField, 'إدخال يدوي سريع للتاريخ (يوم/شهر/سنة)'),
          '10/9/2027',
        );
        await tester.pump();
        await tester.tap(find.textContaining('اعتماد ('));
        await tester.pumpAndSettle();

        // تعيين تاريخ دفعة 2: 15/02/2027
        final secondDateBtn = find.text('تحديد تاريخ الصنف').first;
        await tester.ensureVisible(secondDateBtn);
        await tester.tap(secondDateBtn);
        await tester.pumpAndSettle();

        await tester.enterText(
          find.widgetWithText(TextField, 'إدخال يدوي سريع للتاريخ (يوم/شهر/سنة)'),
          '15/2/2027',
        );
        await tester.pump();
        await tester.tap(find.textContaining('اعتماد ('));
        await tester.pumpAndSettle();

        expect(find.text('10/09/2027'), findsOneWidget);
        expect(find.text('15/02/2027'), findsOneWidget);

        // تمرير القائمة للأعلى لضمان ظهور بطاقة الصنف الأول بالكامل
        await tester.drag(find.byType(ListView).last, const Offset(0, 400));
        await tester.pumpAndSettle();

        // إدخال كمية 300 كرتون للدفعة 1 عبر الحاسبة
        final calcPrompts = find.text('اضغط للحاسبة');
        await tester.ensureVisible(calcPrompts.first);
        await tester.pumpAndSettle();
        await tester.tap(calcPrompts.first);
        await tester.pumpAndSettle();
        await tester.tap(find.text('3').last);
        await tester.pump();
        await tester.tap(find.text('00').last);
        await tester.pump();
        await tester.tap(find.textContaining('اعتماد الكمية ('));
        await tester.pumpAndSettle();

        // إدخال كمية 120 كرتون للدفعة 2 عبر الحاسبة
        final calcPromptsAfter = find.text('اضغط للحاسبة');
        await tester.ensureVisible(calcPromptsAfter.at(1));
        await tester.pumpAndSettle();
        await tester.tap(calcPromptsAfter.at(1));
        await tester.pumpAndSettle();
        for (final key in ['1', '2', '0']) {
          await tester.tap(find.text(key).last);
          await tester.pump();
        }
        await tester.tap(find.textContaining('اعتماد الكمية ('));
        await tester.pumpAndSettle();

        // إرسال الجرد للمشرف والتحقق من حفظ الدفعتين بشكل مستقل في التخزين المحلي وسجل التقارير
        await tester.tap(find.text('إرسال الجرد للمشرف'));
        await tester.pumpAndSettle();

        final savedBatches = OfflineSyncService.instance
            .getCachedAuditBatches()
            .map(AuditProductBatch.fromJson)
            .toList();
        expect(savedBatches.length, 2);
        expect(savedBatches[0].outletName, 'بقالة السعادة');
        expect(savedBatches[0].batchDateIso, '2027-09-10');
        expect(savedBatches[0].cartonQty, 300);
        expect(savedBatches[0].isSubmitted, isTrue);
        expect(savedBatches[1].outletName, 'بقالة السعادة');
        expect(savedBatches[1].batchDateIso, '2027-02-15');
        expect(savedBatches[1].cartonQty, 120);
        expect(savedBatches[1].isSubmitted, isTrue);

        final reportRecords = OfflineSyncService.instance.getCachedReportRecords();
        expect(reportRecords.length, 2);
        expect(
          reportRecords.map((r) => r['batch_date']).toSet(),
          containsAll(<String>['2027-09-10', '2027-02-15']),
        );
      },
    );

    testWidgets(
      'ReportsPage displays both dated batches independently for same product and outlet',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(600, 1400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        SharedPreferences.setMockInitialValues(<String, Object>{});
        final offlineSync = OfflineSyncService.instance;
        await offlineSync.initialize();

        final product = AlRabieCatalog.items.first;
        final now = DateTime.now().toIso8601String();
        await offlineSync.appendReportRecord(<String, dynamic>{
          'record_type': 'audit',
          'reference_no': 'AUD-TEST-1',
          'batch_id': 'BATCH-R1',
          'batch_date': '2027-09-10',
          'rep_id': 'rep-1',
          'rep_name': 'مندوب الاختبار',
          'rep_username': 'rep1',
          'branch_name': 'فرع صنعاء',
          'customer_name': 'بقالة السعادة',
          'product_id': AlRabieCatalog.databaseIdForProduct(product.id),
          'sku': product.code,
          'product_name': product.name,
          'category': product.category,
          'image_asset': product.imageAsset,
          'carton_qty': 300,
          'pack_qty': 0,
          'w_code': 'WH-01',
          'w_name': 'مخزن فرع صنعاء',
          'W_CODE': 'WH-01',
          'W_NAME': 'مخزن فرع صنعاء',
          'created_at': now,
        });
        await offlineSync.appendReportRecord(<String, dynamic>{
          'record_type': 'audit',
          'reference_no': 'AUD-TEST-1',
          'batch_id': 'BATCH-R2',
          'batch_date': '2027-02-15',
          'rep_id': 'rep-1',
          'rep_name': 'مندوب الاختبار',
          'rep_username': 'rep1',
          'branch_name': 'فرع صنعاء',
          'customer_name': 'بقالة السعادة',
          'product_id': AlRabieCatalog.databaseIdForProduct(product.id),
          'sku': product.code,
          'product_name': product.name,
          'category': product.category,
          'image_asset': product.imageAsset,
          'carton_qty': 120,
          'pack_qty': 4,
          'w_code': 'WH-01',
          'w_name': 'مخزن فرع صنعاء',
          'W_CODE': 'WH-01',
          'W_NAME': 'مخزن فرع صنعاء',
          'created_at': now,
        });

        await tester.pumpWidget(
          const MaterialApp(
            home: ReportsPage(),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('300 كرتون'), findsOneWidget);
        expect(find.text('120 كرتون'), findsOneWidget);
        expect(find.text('تاريخ الصنف: 2027-09-10'), findsOneWidget);
        expect(find.text('تاريخ الصنف: 2027-02-15'), findsOneWidget);
        expect(find.text('بقالة السعادة'), findsNWidgets(2));
      },
    );
  });
}

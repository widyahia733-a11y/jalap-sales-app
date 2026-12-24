import 'package:flutter/material.dart';

import '../constants/app_constants.dart';

/// نتيجة اختيار أو مسح التاريخ الحر لدفعة الصنف
class FlexibleBatchDateResult {
  final DateTime? date;
  final bool cleared;

  const FlexibleBatchDateResult({
    this.date,
    this.cleared = false,
  });
}

/// أداة تحليل النصوص المرنة للتواريخ (`10/9/2027` أو `10-9-2027` أو `2027-09-10`)
DateTime? parseFlexibleBatchDateInput(String raw) {
  final normalizedDigits = raw
      .trim()
      .replaceAll('٠', '0')
      .replaceAll('١', '1')
      .replaceAll('٢', '2')
      .replaceAll('٣', '3')
      .replaceAll('٤', '4')
      .replaceAll('٥', '5')
      .replaceAll('٦', '6')
      .replaceAll('٧', '7')
      .replaceAll('٨', '8')
      .replaceAll('٩', '9');

  if (normalizedDigits.isEmpty) return null;

  final parts = normalizedDigits.split(RegExp(r'[/\-\.\s]+'));
  if (parts.length != 3) return null;

  final p0 = int.tryParse(parts[0]);
  final p1 = int.tryParse(parts[1]);
  final p2 = int.tryParse(parts[2]);
  if (p0 == null || p1 == null || p2 == null) return null;

  int year;
  int month;
  int day;

  if (parts[0].length == 4 || p0 >= 1900) {
    // صيغة YYYY-MM-DD أو YYYY/M/D
    year = p0;
    month = p1;
    day = p2;
  } else {
    // صيغة DD/MM/YYYY أو D/M/YYYY المعتمدة محلياً
    day = p0;
    month = p1;
    year = p2 < 100 ? (2000 + p2) : p2;
  }

  if (year < 2020 || year > 2040 || month < 1 || month > 12 || day < 1) {
    return null;
  }

  final candidate = DateTime(year, month, day);
  if (candidate.year != year ||
      candidate.month != month ||
      candidate.day != day) {
    return null;
  }
  return candidate;
}

String formatBatchDateSlash(DateTime date) {
  final d = date.day.toString().padLeft(2, '0');
  final m = date.month.toString().padLeft(2, '0');
  final y = date.year.toString().padLeft(4, '0');
  return '$d/$m/$y';
}

/// نافذة مرنة لاختيار تاريخ الصنف/الدفعة (تقويم حر الحركة + إدخال نصي مباشر مثل 10/9/2027)
Future<FlexibleBatchDateResult?> showFlexibleBatchDatePicker({
  required BuildContext context,
  DateTime? initialDate,
  required String productName,
  required String productCode,
  int? batchNumber,
}) {
  return showModalBottomSheet<FlexibleBatchDateResult>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.white,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
    ),
    builder: (sheetCtx) {
      return _FlexibleBatchDatePickerSheet(
        initialDate: initialDate,
        productName: productName,
        productCode: productCode,
        batchNumber: batchNumber,
      );
    },
  );
}

class _FlexibleBatchDatePickerSheet extends StatefulWidget {
  final DateTime? initialDate;
  final String productName;
  final String productCode;
  final int? batchNumber;

  const _FlexibleBatchDatePickerSheet({
    required this.initialDate,
    required this.productName,
    required this.productCode,
    this.batchNumber,
  });

  @override
  State<_FlexibleBatchDatePickerSheet> createState() =>
      _FlexibleBatchDatePickerSheetState();
}

class _FlexibleBatchDatePickerSheetState
    extends State<_FlexibleBatchDatePickerSheet> {
  static final DateTime _minDate = DateTime(2020, 1, 1);
  static final DateTime _maxDate = DateTime(2040, 12, 31);

  late DateTime _selectedDate;
  late TextEditingController _dateTextController;
  String? _inputError;
  int _calendarEpoch = 0;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    final fallback = DateTime(now.year, now.month, now.day);
    final init = widget.initialDate ?? fallback;
    _selectedDate = _clampDate(init);
    _dateTextController = TextEditingController(
      text: widget.initialDate != null
          ? formatBatchDateSlash(_selectedDate)
          : '',
    );
  }

  @override
  void dispose() {
    _dateTextController.dispose();
    super.dispose();
  }

  DateTime _clampDate(DateTime d) {
    final clean = DateTime(d.year, d.month, d.day);
    if (clean.isBefore(_minDate)) return _minDate;
    if (clean.isAfter(_maxDate)) return _maxDate;
    return clean;
  }

  void _onManualTextChanged(String val) {
    final trimmed = val.trim();
    if (trimmed.isEmpty) {
      setState(() => _inputError = null);
      return;
    }
    final parsed = parseFlexibleBatchDateInput(trimmed);
    if (parsed != null) {
      setState(() {
        _selectedDate = _clampDate(parsed);
        _inputError = null;
        _calendarEpoch++;
      });
    } else {
      setState(() {
        _inputError = 'صيغة مقترحة: 10/9/2027 أو 2027-09-10';
      });
    }
  }

  void _confirmSelection() {
    final manualText = _dateTextController.text.trim();
    if (manualText.isNotEmpty) {
      final parsed = parseFlexibleBatchDateInput(manualText);
      if (parsed == null) {
        setState(() {
          _inputError = 'تأكد من كتابة التاريخ بشكل صحيح (مثال: 10/9/2027)';
        });
        return;
      }
      _selectedDate = _clampDate(parsed);
    }
    Navigator.of(context).pop(
      FlexibleBatchDateResult(date: _selectedDate, cleared: false),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Padding(
        padding: EdgeInsets.only(
          right: 16,
          left: 16,
          top: 12,
          bottom: MediaQuery.of(context).viewInsets.bottom + 16,
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  width: 44,
                  height: 5,
                  decoration: BoxDecoration(
                    color: Colors.grey.shade300,
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: AppConstants.softRoyalGold,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: AppConstants.royalGold),
                    ),
                    child: const Icon(
                      Icons.event_available_rounded,
                      color: AppConstants.deepNavyBlue,
                      size: 20,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          widget.batchNumber != null
                              ? 'تاريخ الصنف — دفعة ${widget.batchNumber}'
                              : 'تحديد تاريخ الصنف / الدفعة',
                          style: const TextStyle(
                            fontSize: 15.5,
                            fontWeight: FontWeight.w900,
                            color: AppConstants.deepNavyBlue,
                          ),
                        ),
                        Text(
                          '[${widget.productCode}] ${widget.productName}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 11.5,
                            color: Colors.black54,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _dateTextController,
                textDirection: TextDirection.ltr,
                textAlign: TextAlign.center,
                keyboardType: TextInputType.datetime,
                onChanged: _onManualTextChanged,
                onSubmitted: (_) => _confirmSelection(),
                style: const TextStyle(
                  fontWeight: FontWeight.w900,
                  fontSize: 15,
                  color: AppConstants.deepNavyBlue,
                ),
                decoration: InputDecoration(
                  labelText: 'إدخال يدوي سريع للتاريخ (يوم/شهر/سنة)',
                  hintText: 'مثال: 10/9/2027 أو 2027-09-10',
                  errorText: _inputError,
                  prefixIcon: const Icon(
                    Icons.edit_calendar_rounded,
                    color: AppConstants.deepNavyBlue,
                  ),
                  suffixIcon: _dateTextController.text.isNotEmpty
                      ? IconButton(
                          tooltip: 'مسح النص',
                          onPressed: () {
                            _dateTextController.clear();
                            setState(() => _inputError = null);
                          },
                          icon: const Icon(Icons.clear_rounded, size: 18),
                        )
                      : null,
                  filled: true,
                  fillColor: AppConstants.cleanLightGrey,
                  isDense: true,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              Container(
                decoration: BoxDecoration(
                  color: AppConstants.cleanLightGrey,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: Colors.grey.shade300),
                ),
                child: CalendarDatePicker(
                  key: ValueKey<int>(_calendarEpoch),
                  initialDate: _selectedDate,
                  firstDate: _minDate,
                  lastDate: _maxDate,
                  onDateChanged: (picked) {
                    setState(() {
                      _selectedDate = picked;
                      _inputError = null;
                      _dateTextController.text = formatBatchDateSlash(picked);
                    });
                  },
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  if (widget.initialDate != null) ...[
                    OutlinedButton.icon(
                      onPressed: () {
                        Navigator.of(context).pop(
                          const FlexibleBatchDateResult(
                            date: null,
                            cleared: true,
                          ),
                        );
                      },
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.red.shade700,
                        side: BorderSide(color: Colors.red.shade200),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      icon: const Icon(Icons.delete_outline_rounded, size: 18),
                      label: const Text('مسح'),
                    ),
                    const SizedBox(width: 8),
                  ],
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () => Navigator.of(context).pop(),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: AppConstants.deepNavyBlue,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      child: const Text('إلغاء'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    flex: 2,
                    child: FilledButton.icon(
                      onPressed: _confirmSelection,
                      style: FilledButton.styleFrom(
                        backgroundColor: AppConstants.deepNavyBlue,
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      icon: const Icon(
                        Icons.check_circle_rounded,
                        color: AppConstants.royalGold,
                        size: 18,
                      ),
                      label: Text(
                        'اعتماد (${formatBatchDateSlash(_selectedDate)})',
                        style: const TextStyle(fontWeight: FontWeight.w800),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// نموذج دفعة جرد الصنف المرتبطة بمنفذ/بقالة وتاريخ حر وكميات مستقلة.
class AuditProductBatch {
  final String id;
  final String outletName;
  final String wCode;
  final String wName;
  final String productId;
  final String productCode;
  final String productName;
  final int cartonQty;
  final int packQty;
  final DateTime? batchDate;
  final DateTime updatedAt;
  final bool isSubmitted;

  const AuditProductBatch({
    required this.id,
    required this.outletName,
    this.wCode = '',
    this.wName = '',
    required this.productId,
    required this.productCode,
    required this.productName,
    required this.cartonQty,
    required this.packQty,
    this.batchDate,
    required this.updatedAt,
    this.isSubmitted = false,
  });

  /// مفتاح تطبيع اسم المنفذ لضمان عزل الجرود والدفعات بين البقالات والمنافذ المختلفة
  static String normalizeOutletKey(String outletName) {
    final trimmed = outletName.trim().replaceAll(RegExp(r'\s+'), ' ');
    return trimmed.isEmpty ? 'عميل عام (بدون تحديد)' : trimmed.toLowerCase();
  }

  /// مفتاح فريد لربط الدفعات بـ (المنفذ + الصنف)
  static String storageGroupKey(String outletName, String productId) {
    return '${normalizeOutletKey(outletName)}::$productId';
  }

  String get groupKey => storageGroupKey(outletName, productId);

  bool get hasQuantity => cartonQty > 0 || packQty > 0;

  String? get batchDateIso {
    final dt = batchDate;
    if (dt == null) return null;
    final y = dt.year.toString().padLeft(4, '0');
    final m = dt.month.toString().padLeft(2, '0');
    final d = dt.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }

  String get batchDateDisplay {
    final dt = batchDate;
    if (dt == null) return '';
    final d = dt.day.toString().padLeft(2, '0');
    final m = dt.month.toString().padLeft(2, '0');
    final y = dt.year.toString().padLeft(4, '0');
    return '$d/$m/$y';
  }

  AuditProductBatch copyWith({
    String? id,
    String? outletName,
    String? wCode,
    String? wName,
    String? productId,
    String? productCode,
    String? productName,
    int? cartonQty,
    int? packQty,
    DateTime? batchDate,
    bool clearBatchDate = false,
    DateTime? updatedAt,
    bool? isSubmitted,
  }) {
    return AuditProductBatch(
      id: id ?? this.id,
      outletName: outletName ?? this.outletName,
      wCode: wCode ?? this.wCode,
      wName: wName ?? this.wName,
      productId: productId ?? this.productId,
      productCode: productCode ?? this.productCode,
      productName: productName ?? this.productName,
      cartonQty: cartonQty ?? this.cartonQty,
      packQty: packQty ?? this.packQty,
      batchDate: clearBatchDate ? null : (batchDate ?? this.batchDate),
      updatedAt: updatedAt ?? this.updatedAt,
      isSubmitted: isSubmitted ?? this.isSubmitted,
    );
  }

  factory AuditProductBatch.fromJson(Map<String, dynamic> json) {
    final rawBatchDate = json['batch_date']?.toString().trim();
    final parsedBatchDate = (rawBatchDate != null && rawBatchDate.isNotEmpty)
        ? DateTime.tryParse(rawBatchDate)
        : null;

    return AuditProductBatch(
      id: json['id']?.toString() ?? '',
      outletName:
          json['outlet_name']?.toString() ?? 'عميل عام (بدون تحديد)',
      wCode: (json['W_CODE'] ?? json['w_code'] ?? '').toString(),
      wName: (json['W_NAME'] ?? json['w_name'] ?? '').toString(),
      productId: json['product_id']?.toString() ?? '',
      productCode:
          (json['product_code'] ?? json['sku'] ?? '').toString(),
      productName: json['product_name']?.toString() ?? '',
      cartonQty: (json['carton_qty'] as num?)?.toInt() ?? 0,
      packQty: (json['pack_qty'] as num?)?.toInt() ?? 0,
      batchDate: parsedBatchDate == null
          ? null
          : DateTime(
              parsedBatchDate.year,
              parsedBatchDate.month,
              parsedBatchDate.day,
            ),
      updatedAt: DateTime.tryParse(json['updated_at']?.toString() ?? '') ??
          DateTime.now(),
      isSubmitted: json['is_submitted'] == true,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'id': id,
      'outlet_name': outletName,
      if (wCode.isNotEmpty) 'w_code': wCode,
      if (wCode.isNotEmpty) 'W_CODE': wCode,
      if (wName.isNotEmpty) 'w_name': wName,
      if (wName.isNotEmpty) 'W_NAME': wName,
      'product_id': productId,
      'product_code': productCode,
      'sku': productCode,
      'product_name': productName,
      'carton_qty': cartonQty,
      'pack_qty': packQty,
      if (batchDateIso != null) 'batch_date': batchDateIso,
      'updated_at': updatedAt.toIso8601String(),
      'is_submitted': isSubmitted,
    };
  }
}

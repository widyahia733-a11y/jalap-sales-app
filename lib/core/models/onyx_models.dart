/// نماذج ومواءمات حقول نظام أونكس (Onyx ERP) المرجعية لتطبيق "جلب الميداني".
/// تحفظ التوافق المزدوج بين حقول Supabase الفعلية وحقول أونكس القياسية:
/// - `WAREHOUSE_DETAILS`
/// - `CUSTOMER`
/// - `SALES_MAN`
/// - `IAS_ITM_MST` / `IAS_ITM_DTL`
library onyx_models;

/// نموذج بيانات المخزن المرتبط بجدول `WAREHOUSE_DETAILS` في نظام أونكس
class OnyxWarehouseModel {
  /// رمز المخزن (`W_CODE`)
  final String wCode;

  /// اسم المخزن (`W_NAME`)
  final String wName;

  /// موقع المخزن (`LOCATION`)
  final String location;

  /// أمين المخزن (`WH_KEEPER`)
  final String whKeeper;

  /// رقم الفرع المرتبط (`CONN_BRN_NO`)
  final int connBrnNo;

  /// حالة تعطيل المخزن (`INACTIVE`: false = نشط، true = غير نشط)
  final bool inactive;

  /// رمز مجموعة العملاء المرتبطة (`C_GROUP_CODE`)
  final String cGroupCode;

  /// رمز العميل المرتبط إن وجد (`C_CODE`)
  final String cCode;

  /// رمز المندوب المرتبط (`REP_CODE`)
  final String repCode;

  const OnyxWarehouseModel({
    required this.wCode,
    required this.wName,
    this.location = '',
    this.whKeeper = '',
    this.connBrnNo = 1,
    this.inactive = false,
    this.cGroupCode = '',
    this.cCode = '',
    this.repCode = '',
  });

  String get displayLabel => '$wCode • $wName';

  factory OnyxWarehouseModel.fromJson(Map<String, dynamic> json) {
    final rawInactive = json['INACTIVE'] ?? json['inactive'];
    final bool parsedInactive = rawInactive is bool
        ? rawInactive
        : (rawInactive is num
            ? rawInactive != 0
            : (rawInactive?.toString().trim() == '1' ||
                rawInactive?.toString().trim().toLowerCase() == 'true'));

    return OnyxWarehouseModel(
      wCode: (json['W_CODE'] ?? json['w_code'] ?? 'WH-01').toString().trim(),
      wName:
          (json['W_NAME'] ?? json['w_name'] ?? 'مخزن فرع صنعاء').toString().trim(),
      location: (json['LOCATION'] ?? json['location'] ?? '').toString().trim(),
      whKeeper:
          (json['WH_KEEPER'] ?? json['wh_keeper'] ?? '').toString().trim(),
      connBrnNo: int.tryParse(
            (json['CONN_BRN_NO'] ??
                    json['conn_brn_no'] ??
                    json['branch_id'] ??
                    1)
                .toString(),
          ) ??
          1,
      inactive: parsedInactive,
      cGroupCode:
          (json['C_GROUP_CODE'] ?? json['c_group_code'] ?? '').toString().trim(),
      cCode: (json['C_CODE'] ?? json['c_code'] ?? '').toString().trim(),
      repCode: (json['REP_CODE'] ?? json['rep_code'] ?? '').toString().trim(),
    );
  }

  Map<String, dynamic> toJson() => toOnyxJson();

  Map<String, dynamic> toOnyxJson() {
    return <String, dynamic>{
      'W_CODE': wCode,
      'W_NAME': wName,
      'LOCATION': location,
      'WH_KEEPER': whKeeper,
      'CONN_BRN_NO': connBrnNo,
      'INACTIVE': inactive ? 1 : 0,
      'C_GROUP_CODE': cGroupCode,
      'C_CODE': cCode,
      'REP_CODE': repCode,
    };
  }

  /// المخازن الافتراضية المرتبطة بالفروع السبعة المعتمدة في `branches`
  static const List<OnyxWarehouseModel> defaultWarehouses = <OnyxWarehouseModel>[
    OnyxWarehouseModel(
      wCode: 'WH-01',
      wName: 'مخزن فرع صنعاء',
      location: 'صنعاء',
      connBrnNo: 1,
    ),
    OnyxWarehouseModel(
      wCode: 'WH-02',
      wName: 'مخزن فرع عدن',
      location: 'عدن',
      connBrnNo: 2,
    ),
    OnyxWarehouseModel(
      wCode: 'WH-03',
      wName: 'مخزن فرع تعز',
      location: 'تعز',
      connBrnNo: 3,
    ),
    OnyxWarehouseModel(
      wCode: 'WH-04',
      wName: 'مخزن فرع إب',
      location: 'إب',
      connBrnNo: 4,
    ),
    OnyxWarehouseModel(
      wCode: 'WH-05',
      wName: 'مخزن فرع الحديدة',
      location: 'الحديدة',
      connBrnNo: 5,
    ),
    OnyxWarehouseModel(
      wCode: 'WH-06',
      wName: 'مخزن فرع المكلا',
      location: 'المكلا',
      connBrnNo: 6,
    ),
    OnyxWarehouseModel(
      wCode: 'WH-07',
      wName: 'مخزن فرع ذمار',
      location: 'ذمار',
      connBrnNo: 7,
    ),
  ];

  static OnyxWarehouseModel resolveDefaultWarehouse({
    String? wCode,
    int? branchNumber,
    String? branchName,
    List<OnyxWarehouseModel> warehouses = defaultWarehouses,
  }) {
    final list = warehouses.isNotEmpty ? warehouses : defaultWarehouses;
    if (wCode != null && wCode.trim().isNotEmpty) {
      final normalized = wCode.trim().toUpperCase();
      for (final w in list) {
        if (w.wCode.toUpperCase() == normalized) return w;
      }
    }
    if (branchNumber != null) {
      for (final w in list) {
        if (w.connBrnNo == branchNumber) return w;
      }
    }
    if (branchName != null && branchName.trim().isNotEmpty) {
      final trimmed = branchName.trim();
      for (final w in list) {
        if (w.location.isNotEmpty && trimmed.contains(w.location)) {
          return w;
        }
      }
    }
    return list.first;
  }
}

/// مجموعات العملاء القياسية الموافقة لحقل `C_GROUP_CODE` في جدول `CUSTOMER`
class OnyxCustomerGroups {
  OnyxCustomerGroups._();

  static const Map<String, String> defaultGroupsByCode = <String, String>{
    'GRP-01': 'مجموعة عملاء الجملة',
    'GRP-02': 'مجموعة السوبر ماركت',
    'GRP-03': 'مجموعة الميني ماركت',
    'GRP-04': 'مجموعة التجزئة والبقالات',
    'GRP-05': 'مجموعة الفنادق والمطاعم (HORECA)',
    'GRP-06': 'مجموعة البهارات والمواد الغذائية',
    'GRP-07': 'مجموعة العملاء المميزين (VIP)',
  };

  static String defaultGroupCodeForChannelId(int? channelId) {
    if (channelId != null && channelId >= 1 && channelId <= 7) {
      return 'GRP-${channelId.toString().padLeft(2, '0')}';
    }
    return 'GRP-02';
  }

  static String labelForGroupCode(String code) {
    final trimmed = code.trim();
    if (trimmed.isEmpty) return 'GRP-02 • ${defaultGroupsByCode['GRP-02']}';
    final desc = defaultGroupsByCode[trimmed];
    return desc != null ? '$trimmed • $desc' : trimmed;
  }
}

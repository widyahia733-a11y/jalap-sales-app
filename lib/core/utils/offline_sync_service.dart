import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../constants/al_rabie_catalog.dart';
import '../constants/app_constants.dart';
import '../models/onyx_models.dart';

/// عنصر عملية ميدانية محفوظة في طابور المزامنة (Sync Queue) عند العمل بدون إنترنت
class SyncQueueOperation {
  final String id;
  final String table;
  final String action; // 'insert', 'upsert', 'update'
  final Map<String, dynamic> payload;
  final DateTime createdAt;

  const SyncQueueOperation({
    required this.id,
    required this.table,
    required this.action,
    required this.payload,
    required this.createdAt,
  });

  factory SyncQueueOperation.fromJson(Map<String, dynamic> json) {
    return SyncQueueOperation(
      id: json['id']?.toString() ?? '',
      table: json['table']?.toString() ?? '',
      action: json['action']?.toString() ?? 'insert',
      payload: json['payload'] is Map
          ? Map<String, dynamic>.from(json['payload'] as Map)
          : <String, dynamic>{},
      createdAt: DateTime.tryParse(json['created_at']?.toString() ?? '') ??
          DateTime.now(),
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'table': table,
      'action': action,
      'payload': payload,
      'created_at': createdAt.toIso8601String(),
    };
  }
}

/// محرك التخزين المحلي والمزامنة الذكية (Offline-First Architecture & Sync Queue)
/// يحفظ بيانات الأصناف الـ 27، والعملاء، والطلبات، وسجلات الجرد محلياً على الجهاز
/// ويحتفظ بكافة العمليات الميدانية في طابور المزامنة لرفعها فور توفر اتصال بـ Supabase.
class OfflineSyncService {
  OfflineSyncService._();

  static final OfflineSyncService instance = OfflineSyncService._();

  static const String _keyProductsCache = 'jalap_cache_products_alrabie_v3_fixed';
  static const String _keyAuditsCache = 'jalap_cache_inventory_audits_alrabie_v3_fixed';
  static const String _keyOrdersCache = 'jalap_cache_orders_clean_v12';
  static const String _keyCustomersCache = 'jalap_cache_customers_clean_v12';
  static const String _keyReportsCache = 'jalap_cache_reports_v13';
  static const String _keyAuditBatchesCache =
      'jalap_cache_inventory_audit_batches_v1';
  static const String _keySyncQueue = 'jalap_sync_queue_v13';
  static const String _keyCatalogSyncedToSupabase = 'jalap_alrabie_supabase_synced_v3';
  static const String _keyCustomerOnyxMeta = 'jalap_onyx_customers_meta_v1';
  static const String _keyRepOnyxMeta = 'jalap_onyx_reps_meta_v1';
  static const String _keyWarehousesCache = 'jalap_onyx_warehouses_v1';

  static const List<String> _legacyCacheKeysToPurge = [
    'jalap_cache_products_v1',
    'jalap_cache_products_alrabie_v2',
    'jalap_cache_inventory_audits_v1',
    'jalap_cache_inventory_audits_alrabie_v2',
    'jalap_cache_orders_v1',
    'jalap_cache_orders_alrabie_v2',
    'jalap_cache_orders_alrabie_v3_fixed',
    'jalap_cache_customers_v1',
    'jalap_sync_queue_v1',
  ];

  SharedPreferences? _prefs;

  /// مؤشر تفاعلي لحالة الاتصال المباشر أو العمل محلياً (Offline)
  final ValueNotifier<bool> isOnlineNotifier = ValueNotifier<bool>(false);

  /// مؤشر تفاعلي لعدد العمليات المنتظرة في طابور المزامنة (Sync Queue)
  final ValueNotifier<int> pendingSyncCountNotifier = ValueNotifier<int>(0);

  int _syncOpSequence = 0;

  bool get isOnline => isOnlineNotifier.value;
  int get pendingSyncCount => pendingSyncCountNotifier.value;

  /// تهيئة التخزين المحلي والتحقق من حالة الشبكة وطابور المزامنة عند بدء التشغيل
  Future<void> initialize() async {
    try {
      _prefs = await SharedPreferences.getInstance();
      for (final legacyKey in _legacyCacheKeysToPurge) {
        if (_prefs!.containsKey(legacyKey)) {
          await _prefs!.remove(legacyKey);
        }
      }
      // تخزين الكتالوج الرسمي الكامل (62 صنفاً) محلياً بشكل مضمون منذ اللحظة الأولى
      await cacheProducts(
        AlRabieCatalog.items.map((p) => p.toJson()).toList(),
      );
      final queue = getPendingQueue();
      pendingSyncCountNotifier.value = queue.length;
    } catch (error) {
      debugPrint('SharedPreferences init warning: $error');
    }

    await checkConnectivityAndFlush();
  }

  /// مزامنة كتالوج الربيع الرسمي (62 صنفاً) إلى جدول `products` في Supabase وتنظيف أي أصناف تجريبية قديمة
  Future<void> syncOfficialCatalogToSupabase() async {
    if (!AppConstants.isSupabaseConfigured) return;
    try {
      final supabase = Supabase.instance.client;
      final List<Map<String, dynamic>> upsertRows = <Map<String, dynamic>>[];
      for (int i = 0; i < AlRabieCatalog.items.length; i++) {
        final item = AlRabieCatalog.items[i];
        upsertRows.add(<String, dynamic>{
          'id': i + 1,
          'item_code': item.code,
          'product_name': item.name,
          'image_url': item.imageAsset,
        });
      }
      await supabase.from(AppConstants.tableProducts).upsert(upsertRows);
      await _prefs?.setBool(_keyCatalogSyncedToSupabase, true);
    } catch (e) {
      debugPrint('Background catalog sync info: $e');
    }
  }

  /// فحص الاتصال الفعلي بـ Supabase ومحاولة تفريغ طابور المزامنة إن وجد
  Future<bool> checkConnectivityAndFlush() async {
    if (!AppConstants.isSupabaseConfigured) {
      isOnlineNotifier.value = false;
      return false;
    }

    try {
      await Supabase.instance.client
          .from(AppConstants.tableBranches)
          .select('id')
          .limit(1);
      isOnlineNotifier.value = true;
      final alreadySynced = _prefs?.getBool(_keyCatalogSyncedToSupabase) ?? false;
      if (!alreadySynced) {
        await syncOfficialCatalogToSupabase();
      }
      await flushSyncQueue();
      return true;
    } catch (_) {
      isOnlineNotifier.value = false;
      return false;
    }
  }

  /// تبديل وضع العمل المحلي يدوياً (للتجربة الميدانية السريعة لوضع Offline)
  void setOfflineMode(bool offline) {
    isOnlineNotifier.value = !offline;
  }

  // ===========================================================================
  // إدارة التخزين المحلي (Local Cache) للأصناف الـ 27، الجرد، الطلبات، والعملاء
  // ===========================================================================

  Future<void> cacheProducts(List<Map<String, dynamic>> products) async {
    await _saveJsonList(_keyProductsCache, products);
  }

  List<Map<String, dynamic>> getCachedProducts() {
    return _readJsonList(_keyProductsCache);
  }

  Future<void> cacheInventoryAudits(
    Map<String, Map<String, dynamic>> auditsByProductId,
  ) async {
    if (_prefs == null) return;
    await _prefs!.setString(_keyAuditsCache, jsonEncode(auditsByProductId));
  }

  Map<String, Map<String, dynamic>> getCachedInventoryAudits() {
    final raw = _prefs?.getString(_keyAuditsCache);
    if (raw == null || raw.isEmpty) return {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return decoded.map(
          (key, value) => MapEntry(
            key.toString(),
            value is Map
                ? Map<String, dynamic>.from(value)
                : <String, dynamic>{},
          ),
        );
      }
    } catch (e) {
      debugPrint('Read audits cache warning: $e');
    }
    return {};
  }

  Future<void> cacheOrders(List<Map<String, dynamic>> orders) async {
    await _saveJsonList(_keyOrdersCache, orders);
  }

  List<Map<String, dynamic>> getCachedOrders() {
    return _readJsonList(_keyOrdersCache);
  }

  Future<void> cacheCustomers(List<Map<String, dynamic>> customers) async {
    await _saveJsonList(_keyCustomersCache, customers);
  }

  List<Map<String, dynamic>> getCachedCustomers() {
    return _readJsonList(_keyCustomersCache);
  }

  Future<void> appendReportRecord(Map<String, dynamic> record) async {
    final current = getCachedReportRecords();
    current.insert(0, record);
    await _saveJsonList(_keyReportsCache, current);
  }

  List<Map<String, dynamic>> getCachedReportRecords() {
    return _readJsonList(_keyReportsCache);
  }

  /// حفظ دفعات الجرد المتعددة حسب (المنفذ + الصنف + التاريخ) محلياً دون استبدال أو دمج
  Future<void> saveAuditBatches(List<Map<String, dynamic>> batches) async {
    await _saveJsonList(_keyAuditBatchesCache, batches);
  }

  /// استرجاع كافة دفعات الجرد المحفوظة محلياً حسب (المنفذ + الصنف)
  List<Map<String, dynamic>> getCachedAuditBatches() {
    return _readJsonList(_keyAuditBatchesCache);
  }

  // ===========================================================================
  // مواءمة وحفظ بيانات أونكس المرجعية محلياً (CUSTOMER, SALES_MAN, WAREHOUSE_DETAILS)
  // ===========================================================================

  Future<void> saveCustomerOnyxMetadata(
    String key,
    Map<String, dynamic> meta,
  ) async {
    final trimmedKey = key.trim();
    if (trimmedKey.isEmpty) return;
    _prefs ??= await SharedPreferences.getInstance();
    final map = getCustomerOnyxMetadataMap();
    map[trimmedKey] = Map<String, dynamic>.from(meta);
    await _prefs!.setString(_keyCustomerOnyxMeta, jsonEncode(map));
  }

  Map<String, Map<String, dynamic>> getCustomerOnyxMetadataMap() {
    return _readNestedStringMap(_keyCustomerOnyxMeta);
  }

  Future<void> saveRepOnyxMetadata(
    String repId,
    Map<String, dynamic> meta,
  ) async {
    final trimmedKey = repId.trim();
    if (trimmedKey.isEmpty) return;
    _prefs ??= await SharedPreferences.getInstance();
    final map = getRepOnyxMetadataMap();
    map[trimmedKey] = Map<String, dynamic>.from(meta);
    await _prefs!.setString(_keyRepOnyxMeta, jsonEncode(map));
  }

  Future<Map<String, Map<String, dynamic>>> getRepOnyxMetadataMapAsync() async {
    _prefs ??= await SharedPreferences.getInstance();
    return getRepOnyxMetadataMap();
  }

  Map<String, Map<String, dynamic>> getRepOnyxMetadataMap() {
    return _readNestedStringMap(_keyRepOnyxMeta);
  }

  List<String> _buildRepPasswordKeys({
    String? repId,
    String? username,
    String? identifier,
    String? reprsCode,
  }) {
    final Set<String> keys = <String>{};

    void addUsernameVariants(String? raw) {
      final clean = (raw ?? '').trim().toLowerCase();
      if (clean.isEmpty) return;
      keys.add('jalap_rep_pwd_$clean');
      if (clean.contains('@')) {
        final localPart = clean.split('@').first.trim();
        if (localPart.isNotEmpty) {
          keys.add('jalap_rep_pwd_$localPart');
        }
      } else {
        keys.add('jalap_rep_pwd_$clean@jalap.com');
      }
    }

    final cleanId = (repId ?? '').trim();
    if (cleanId.isNotEmpty) {
      keys.add('jalap_rep_pwd_id_$cleanId');
    }
    addUsernameVariants(username);
    addUsernameVariants(identifier);

    final cleanCode = (reprsCode ?? '').trim().toLowerCase();
    if (cleanCode.isNotEmpty) {
      keys.add('jalap_rep_pwd_code_$cleanCode');
      keys.add('jalap_rep_pwd_$cleanCode');
    }
    return keys.toList();
  }

  /// حفظ وتوحيد كلمة مرور المندوب عبر المعرف واسم المستخدم ورمز المندوب
  /// مع ترحيل كلمة المرور السابقة تلقائياً إذا تغيّر اسم المستخدم أثناء التعديل بدون إدخال كلمة مرور جديدة.
  Future<void> saveRepPassword({
    required String repId,
    required String username,
    required String password,
    String? reprsCode,
    String? previousUsername,
  }) async {
    _prefs ??= await SharedPreferences.getInstance();

    String effectivePassword = password;
    if (effectivePassword.isEmpty) {
      effectivePassword = await getSavedRepPassword(
            repId: repId,
            username: previousUsername ?? username,
            reprsCode: reprsCode,
          ) ??
          '';
    }
    if (effectivePassword.isEmpty) return;

    final keys = _buildRepPasswordKeys(
      repId: repId,
      username: username,
      reprsCode: reprsCode,
    );
    for (final key in keys) {
      await _prefs!.setString(key, effectivePassword);
    }
  }

  /// استرجاع كلمة مرور المندوب المحفوظة لأي من مفاتيح الربط المعتمدة
  Future<String?> getSavedRepPassword({
    String? repId,
    String? username,
    String? identifier,
    String? reprsCode,
  }) async {
    _prefs ??= await SharedPreferences.getInstance();
    final keys = _buildRepPasswordKeys(
      repId: repId,
      username: username,
      identifier: identifier,
      reprsCode: reprsCode,
    );
    for (final key in keys) {
      final value = _prefs!.getString(key);
      if (value != null && value.isNotEmpty) {
        return value;
      }
    }
    return null;
  }

  /// تنظيف بيانات الاعتماد والبيانات المرجعية المحلية عند حذف المندوب
  Future<void> removeRepCredentials({
    required String repId,
    required String username,
    String? reprsCode,
  }) async {
    _prefs ??= await SharedPreferences.getInstance();
    final keys = _buildRepPasswordKeys(
      repId: repId,
      username: username,
      reprsCode: reprsCode,
    );
    for (final key in keys) {
      if (_prefs!.containsKey(key)) {
        await _prefs!.remove(key);
      }
    }
    final meta = getRepOnyxMetadataMap();
    if (meta.remove(repId.trim()) != null) {
      await _prefs!.setString(_keyRepOnyxMeta, jsonEncode(meta));
    }
  }

  Future<List<OnyxWarehouseModel>> fetchOnyxWarehouses() async {
    final cached = _readJsonList(_keyWarehousesCache);
    List<OnyxWarehouseModel> result = cached.isNotEmpty
        ? cached.map(OnyxWarehouseModel.fromJson).toList()
        : List<OnyxWarehouseModel>.from(OnyxWarehouseModel.defaultWarehouses);

    if (AppConstants.isSupabaseConfigured && isOnlineNotifier.value) {
      try {
        final List<dynamic> rows = await Supabase.instance.client
            .from('warehouse_details')
            .select()
            .limit(50);
        if (rows.isNotEmpty) {
          final loaded = rows
              .whereType<Map>()
              .map((r) => OnyxWarehouseModel.fromJson(Map<String, dynamic>.from(r)))
              .where((w) => !w.inactive)
              .toList();
          if (loaded.isNotEmpty) {
            result = loaded;
            await _saveJsonList(
              _keyWarehousesCache,
              result.map((w) => w.toOnyxJson()).toList(),
            );
          }
        }
      } catch (_) {
        // جدول warehouse_details غير مضاف بعد في Supabase — يتم الاعتماد على المخازن الافتراضية المرتبطة بالفروع
      }
    }

    return result.where((w) => !w.inactive).toList();
  }

  Map<String, Map<String, dynamic>> _readNestedStringMap(String key) {
    final raw = _prefs?.getString(key);
    if (raw == null || raw.isEmpty) return <String, Map<String, dynamic>>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return decoded.map(
          (k, v) => MapEntry(
            k.toString(),
            v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{},
          ),
        );
      }
    } catch (e) {
      debugPrint('Nested map read warning ($key): $e');
    }
    return <String, Map<String, dynamic>>{};
  }

  /// جلب قائمة أسماء العملاء الحقيقيين المسجلين في Supabase والمرتبطين بفرع المندوب (أو جميع الفروع للمشرف)
  /// دون أي بيانات وهمية، مع إعطاء الأولوية لعملاء فرع المندوب الحالي.
  Future<List<String>> fetchBranchPrioritizedCustomers({
    int? branchNumber,
    String? branchName,
    String? repId,
  }) async {
    final List<String> branchMatches = <String>[];
    final List<String> otherBranches = <String>[];

    try {
      if (AppConstants.isSupabaseConfigured) {
        final List<dynamic> rows = await Supabase.instance.client
            .from(AppConstants.tableCustomers)
            .select('id, customer_name, branch_id, governorate, assigned_rep_id')
            .order('created_at', ascending: false)
            .limit(100);

        for (final r in rows) {
          if (r is Map) {
            final name = r['customer_name']?.toString().trim() ?? '';
            if (name.isEmpty || name == 'temp') continue;
            final rowBranchId = int.tryParse(r['branch_id']?.toString() ?? '');
            final rowGov = r['governorate']?.toString() ?? '';
            final rowRep = r['assigned_rep_id']?.toString() ?? '';

            final isSameBranch =
                (branchNumber != null && rowBranchId == branchNumber) ||
                (branchName != null &&
                    branchName.isNotEmpty &&
                    rowGov.contains(branchName.replaceAll('فرع ', ''))) ||
                (repId != null && repId.isNotEmpty && rowRep == repId);

            if (isSameBranch) {
              if (!branchMatches.contains(name)) branchMatches.add(name);
            } else {
              if (!otherBranches.contains(name) &&
                  !branchMatches.contains(name)) {
                otherBranches.add(name);
              }
            }
          }
        }
      }
    } catch (e) {
      debugPrint('Fetch branch customers info: $e');
    }

    // دمج أي عملاء أضافهم المندوب محلياً في نفس الفرع
    for (final c in getCachedCustomers()) {
      final name =
          (c['customer_name'] ?? c['name'] ?? c['store_name'])?.toString().trim() ?? '';
      if (name.isNotEmpty &&
          !branchMatches.contains(name) &&
          !otherBranches.contains(name)) {
        branchMatches.add(name);
      }
    }

    return <String>[...branchMatches, ...otherBranches];
  }

  /// ربط أو تسجيل العميل المدخل يدوياً في جدول `customers` بفرع المندوب وإرجاع `customer_id` الفعلي
  Future<int?> resolveOrCreateCustomerForBranch({
    required String customerName,
    int? branchNumber,
    String? branchName,
    String? repId,
  }) async {
    final trimmed = customerName.trim();
    if (trimmed.isEmpty || trimmed.contains('بدون تحديد')) return null;

    if (!AppConstants.isSupabaseConfigured) return null;

    try {
      final supabase = Supabase.instance.client;
      final existing = await supabase
          .from(AppConstants.tableCustomers)
          .select('id, customer_name, branch_id')
          .eq('customer_name', trimmed)
          .limit(1);

      if (existing.isNotEmpty && existing.first is Map) {
        return int.tryParse(existing.first['id']?.toString() ?? '');
      }

      final inserted = await supabase
          .from(AppConstants.tableCustomers)
          .insert({
            'customer_name': trimmed,
            if (branchNumber != null) 'branch_id': branchNumber,
            if (branchName != null && branchName.isNotEmpty)
              'governorate': branchName,
            if (_isValidUuid(repId)) 'assigned_rep_id': repId,
          })
          .select('id')
          .maybeSingle();

      if (inserted != null) {
        return int.tryParse(inserted['id']?.toString() ?? '');
      }
    } catch (e) {
      debugPrint('Resolve customer_id info: $e');
    }
    return null;
  }

  bool _isValidUuid(String? value) {
    if (value == null || value.trim().isEmpty) return false;
    final regex = RegExp(
      r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
    );
    return regex.hasMatch(value.trim());
  }

  /// تحويل حمولة البيانات (Payload) لتتوافق 100% مع أعمدة جداول Supabase الفعلية
  Map<String, dynamic> _normalizePayloadForSupabase(
    String table,
    Map<String, dynamic> raw,
  ) {
    if (table == AppConstants.tableInventoryAudits) {
      final rawProd = raw['product_id']?.toString() ??
          raw['sku']?.toString() ??
          '43002001';
      final dbProductId = AlRabieCatalog.databaseIdForProduct(rawProd);
      final stockQty =
          ((raw['stock_qty'] ?? raw['carton_qty'] ?? raw['carton_count'])
                  as num?)
              ?.toInt() ??
          0;
      final repId = (raw['rep_id'] ?? raw['audited_by'])?.toString();
      final auditDate = (raw['audit_date'] ?? raw['audited_at'])?.toString() ??
          DateTime.now().toIso8601String();
      final custId = (raw['customer_id'] is int)
          ? raw['customer_id'] as int
          : int.tryParse(raw['customer_id']?.toString() ?? '');

      return <String, dynamic>{
        if (custId != null) 'customer_id': custId,
        if (_isValidUuid(repId)) 'rep_id': repId,
        'product_id': dbProductId,
        'stock_qty': stockQty,
        'week_number': ((DateTime.now().day - 1) ~/ 7) + 1,
        'audit_date': auditDate,
      };
    }

    if (table == AppConstants.tableOrders) {
      final rawProd = raw['product_id']?.toString() ??
          raw['sku']?.toString() ??
          '43002001';
      final dbProductId = AlRabieCatalog.databaseIdForProduct(rawProd);
      final orderQty =
          ((raw['order_qty'] ?? raw['items_count'] ?? raw['carton_qty'])
                  as num?)
              ?.toInt() ??
          0;
      final repId = (raw['rep_id'] ?? raw['created_by'])?.toString();
      final orderDate = (raw['order_date'] ?? raw['created_at'])?.toString() ??
          DateTime.now().toIso8601String();
      final status = raw['status']?.toString() ?? 'pending';
      final custId = (raw['customer_id'] is int)
          ? raw['customer_id'] as int
          : int.tryParse(raw['customer_id']?.toString() ?? '');

      return <String, dynamic>{
        if (custId != null) 'customer_id': custId,
        if (_isValidUuid(repId)) 'rep_id': repId,
        'product_id': dbProductId,
        'order_qty': orderQty,
        'status': status,
        'order_date': orderDate,
      };
    }

    if (table == AppConstants.tableCustomers) {
      final name =
          (raw['customer_name'] ?? raw['name'] ?? raw['store_name'])?.toString() ??
              'عميل ميداني';
      final repId = raw['assigned_rep_id']?.toString();
      return <String, dynamic>{
        'customer_name': name,
        if (raw['governorate'] != null || raw['region'] != null)
          'governorate': (raw['governorate'] ?? raw['region']).toString(),
        if (_isValidUuid(repId)) 'assigned_rep_id': repId,
      };
    }

    return raw;
  }

  // ===========================================================================
  // إدارة طابور المزامنة (Sync Queue) للعمليات المسجلة بدون إنترنت
  // ===========================================================================

  List<SyncQueueOperation> getPendingQueue() {
    final list = _readJsonList(_keySyncQueue);
    return list.map(SyncQueueOperation.fromJson).toList();
  }

  /// إضافة عملية ميدانية (طلب جديد، جرد صنف، إضافة عميل) إلى طابور المزامنة
  /// ومحاولة رفعها مباشرة إذا كان الاتصال متوفراً
  Future<bool> enqueueOrSyncOperation({
    required String table,
    required Map<String, dynamic> payload,
    String action = 'insert',
  }) async {
    final normalizedPayload = _normalizePayloadForSupabase(table, payload);

    if (AppConstants.isSupabaseConfigured && isOnlineNotifier.value) {
      try {
        final client = Supabase.instance.client.from(table);
        await client.insert(normalizedPayload);
        return true;
      } catch (error) {
        debugPrint('Direct sync failed, queuing offline operation: $error');
        isOnlineNotifier.value = false;
      }
    }

    // حفظ العملية في طابور المزامنة المحلي (Sync Queue)
    final currentQueue = getPendingQueue();
    final seq = _syncOpSequence++;
    final newOp = SyncQueueOperation(
      id: 'SYNC-${DateTime.now().millisecondsSinceEpoch}-$seq',
      table: table,
      action: 'insert',
      payload: normalizedPayload,
      createdAt: DateTime.now(),
    );
    currentQueue.add(newOp);

    await _saveJsonList(
      _keySyncQueue,
      currentQueue.map((e) => e.toJson()).toList(),
    );
    pendingSyncCountNotifier.value = currentQueue.length;
    return false;
  }

  /// رفع كافة العمليات المخزنة في طابور المزامنة إلى Supabase فور توفر الإنترنت
  Future<int> flushSyncQueue() async {
    final currentQueue = getPendingQueue();
    if (currentQueue.isEmpty) return 0;

    if (!AppConstants.isSupabaseConfigured) {
      return 0;
    }

    final remaining = <SyncQueueOperation>[];
    int syncedCount = 0;

    for (final op in currentQueue) {
      try {
        final normalized = _normalizePayloadForSupabase(op.table, op.payload);
        final client = Supabase.instance.client.from(op.table);
        await client.insert(normalized);
        syncedCount++;
      } catch (e) {
        remaining.add(op);
      }
    }

    await _saveJsonList(
      _keySyncQueue,
      remaining.map((e) => e.toJson()).toList(),
    );
    pendingSyncCountNotifier.value = remaining.length;

    if (remaining.isEmpty) {
      isOnlineNotifier.value = true;
    }
    return syncedCount;
  }

  /// تفريغ ومزامنة الطابور يدوياً (عند الضغط على زر المزامنة اليدوية)
  Future<int> forceManualSync() async {
    if (AppConstants.isSupabaseConfigured) {
      return flushSyncQueue();
    }
    // في بيئة العرض المحلي نقوم بمحاكاة إتمام مزامنة الطابور بنجاح
    final count = pendingSyncCountNotifier.value;
    await _saveJsonList(_keySyncQueue, []);
    pendingSyncCountNotifier.value = 0;
    return count;
  }

  Future<void> _saveJsonList(
    String key,
    List<Map<String, dynamic>> items,
  ) async {
    _prefs ??= await SharedPreferences.getInstance();
    await _prefs!.setString(key, jsonEncode(items));
  }

  List<Map<String, dynamic>> _readJsonList(String key) {
    final raw = _prefs?.getString(key);
    if (raw == null || raw.isEmpty) return [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        return decoded
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
      }
    } catch (e) {
      debugPrint('JSON cache read warning ($key): $e');
    }
    return [];
  }
}


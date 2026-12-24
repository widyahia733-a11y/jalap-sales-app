import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../core/constants/al_rabie_catalog.dart';
import '../../../../core/constants/app_constants.dart';
import '../../../../core/models/audit_batch_model.dart';
import '../../../../core/models/onyx_models.dart';
import '../../../../core/utils/audit_log_service.dart';
import '../../../../core/utils/offline_sync_service.dart';
import '../../../../core/widgets/flexible_batch_date_picker.dart';
import '../../../../core/widgets/quantity_calculator_sheet.dart';
import '../../../auth/data/models/user_profile_model.dart';

/// واجهة مندوب المبيعات الميدانية السريعة والخفيفة (Sales Rep Field Interface)
/// مرتبطة بالكامل بكتالوج أصناف الربيع الرسمي (اصناف الربيع.xlsx - ورقة ORDER) مع الصور والأكواد الرسمية.
class SalesRepFieldPage extends StatefulWidget {
  final UserProfileModel userProfile;
  final bool isSigningOut;
  final VoidCallback onSignOut;
  final VoidCallback? onSwitchToFullDashboard;

  const SalesRepFieldPage({
    super.key,
    required this.userProfile,
    required this.isSigningOut,
    required this.onSignOut,
    this.onSwitchToFullDashboard,
  });

  @override
  State<SalesRepFieldPage> createState() => _SalesRepFieldPageState();
}

class _SalesRepFieldPageState extends State<SalesRepFieldPage> {
  final OfflineSyncService _offlineSync = OfflineSyncService.instance;

  /// 0 = جرد المخزون | 1 = طلب بضاعة للفرع
  int _activeSection = 0;

  /// قائمة عملاء فرع المندوب الفعليين المسجلين في قاعدة البيانات (تبدأ فارغة دون أي بيانات وهمية)
  List<String> _branchCustomers = <String>[];

  /// المخازن المعتمدة المرتبطة بالفروع (`WAREHOUSE_DETAILS`)
  List<OnyxWarehouseModel> _warehouses =
      List<OnyxWarehouseModel>.from(OnyxWarehouseModel.defaultWarehouses);
  String _selectedWarehouseCode = 'WH-01';

  /// القائمة الرسمية الكاملة لأصناف الربيع المستخرجة مباشرة من `AlRabieCatalog.items` (62 صنفاً)
  final List<AlRabieProduct> _catalogProducts =
      List<AlRabieProduct>.unmodifiable(AlRabieCatalog.items);

  String _selectedCategory = 'الكل';
  String _searchQuery = '';
  final TextEditingController _customerController = TextEditingController();
  final TextEditingController _searchController = TextEditingController();
  final TextEditingController _orderNotesController = TextEditingController();

  String get _effectiveMerchantName {
    final text = _customerController.text.trim();
    return text.isEmpty ? 'عميل عام (بدون تحديد)' : text;
  }

  // بيانات جرد المخزون متعددة التواريخ والدفعات لكل (منفذ + صنف)
  final Map<String, List<AuditProductBatch>> _auditBatchesByGroup =
      <String, List<AuditProductBatch>>{};
  int _batchIdSequence = 0;

  // بيانات طلب البضاعة السريع للفرع (كمية الكراتين المطلوبة لكل صنف)
  final Map<String, int> _orderCartons = <String, int>{};
  final Map<String, TextEditingController> _orderCartonControllers =
      <String, TextEditingController>{};

  bool _isSubmittingAudit = false;
  bool _isSubmittingOrder = false;
  String? _lastAuditSubmissionBanner;
  String? _lastOrderSubmissionBanner;

  @override
  void initState() {
    super.initState();
    _selectedWarehouseCode = OnyxWarehouseModel.resolveDefaultWarehouse(
      wCode: widget.userProfile.effectiveWCode,
      branchNumber: widget.userProfile.branchNumber,
      branchName: widget.userProfile.branchId,
      warehouses: _warehouses,
    ).wCode;
    // 1. تحميل فوري ومضمون (Local-First) لجميع الأصناف الـ 62 من AlRabieCatalog.items بكميات افتراضية (0)
    for (final item in _catalogProducts) {
      _orderCartons[item.id] = 0;
      _orderCartonControllers[item.id] = TextEditingController(text: '0');
    }

    // 2. استرجاع الدفعات المحفوظة محلياً لكل (منفذ + صنف) وجلب المخازن وعملاء الفرع دون مسح الدفعات السابقة
    _loadCachedBatchesLocally();
    _mergeStockQuantitiesBySku();
  }

  void _loadCachedBatchesLocally() {
    final rawBatches = _offlineSync.getCachedAuditBatches();
    _auditBatchesByGroup.clear();
    for (final raw in rawBatches) {
      final batch = AuditProductBatch.fromJson(raw);
      if (batch.productId.isEmpty) continue;
      _auditBatchesByGroup
          .putIfAbsent(batch.groupKey, () => <AuditProductBatch>[])
          .add(batch);
    }
  }

  Future<void> _mergeStockQuantitiesBySku() async {
    try {
      // جلب المخازن المعتمدة (WAREHOUSE_DETAILS) وعملاء فرع المندوب الفعليين
      final warehouses = await _offlineSync.fetchOnyxWarehouses();
      if (mounted && warehouses.isNotEmpty) {
        setState(() {
          _warehouses = warehouses;
          if (!_warehouses.any((w) => w.wCode == _selectedWarehouseCode)) {
            _selectedWarehouseCode = _warehouses.first.wCode;
          }
        });
      }

      // جلب عملاء فرع المندوب الفعليين من Supabase (مع إعطاء الأولوية لفرع المندوب)
      final branchCusts = await _offlineSync.fetchBranchPrioritizedCustomers(
        branchNumber: widget.userProfile.branchNumber,
        branchName: widget.userProfile.branchId,
        repId: widget.userProfile.id,
      );
      if (mounted && branchCusts.isNotEmpty) {
        setState(() => _branchCustomers = branchCusts);
      }
    } catch (e) {
      debugPrint('Local-first catalog active (remote merge skipped): $e');
    }
  }

  @override
  void dispose() {
    _customerController.dispose();
    _searchController.dispose();
    _orderNotesController.dispose();
    for (final c in _orderCartonControllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  List<AlRabieProduct> get _filteredProducts {
    final normalizedQuery = AlRabieCatalog.normalizeArabicSearch(_searchQuery);
    return _catalogProducts.where((p) {
      final matchesCategory =
          _selectedCategory == 'الكل' || p.category == _selectedCategory;
      if (normalizedQuery.isEmpty) return matchesCategory;
      final normalizedName = AlRabieCatalog.normalizeArabicSearch(p.name);
      final normalizedCode = p.code.toLowerCase();
      final normalizedCat = AlRabieCatalog.normalizeArabicSearch(p.category);
      final matchesQuery = normalizedName.contains(normalizedQuery) ||
          normalizedCode.contains(normalizedQuery) ||
          normalizedCat.contains(normalizedQuery);
      return matchesCategory && matchesQuery;
    }).toList();
  }

  String _nextBatchId(String productId) {
    _batchIdSequence++;
    return 'BATCH-$productId-${DateTime.now().millisecondsSinceEpoch}-$_batchIdSequence';
  }

  String _groupKeyForProduct(String productId) {
    return AuditProductBatch.storageGroupKey(
      _effectiveMerchantName,
      productId,
    );
  }

  List<AuditProductBatch> _batchesForProduct(String productId) {
    return _auditBatchesByGroup[_groupKeyForProduct(productId)] ??
        const <AuditProductBatch>[];
  }

  Future<void> _persistAuditBatches() async {
    final allSerialized = <Map<String, dynamic>>[];
    for (final groupList in _auditBatchesByGroup.values) {
      for (final batch in groupList) {
        allSerialized.add(batch.toJson());
      }
    }
    await _offlineSync.saveAuditBatches(allSerialized);
  }

  AuditProductBatch _newEmptyBatch(AlRabieProduct product) {
    final selectedWh = OnyxWarehouseModel.resolveDefaultWarehouse(
      wCode: _selectedWarehouseCode,
      branchNumber: widget.userProfile.branchNumber,
      branchName: widget.userProfile.branchId,
      warehouses: _warehouses,
    );
    return AuditProductBatch(
      id: _nextBatchId(product.id),
      outletName: _effectiveMerchantName,
      wCode: selectedWh.wCode,
      wName: selectedWh.wName,
      productId: product.id,
      productCode: product.code,
      productName: product.name,
      cartonQty: 0,
      packQty: 0,
      batchDate: null,
      updatedAt: DateTime.now(),
      isSubmitted: false,
    );
  }

  void _updateOrCreateBatchQty(
    AlRabieProduct product, {
    int? batchIndex,
    int? newCartons,
    int? newPacks,
  }) {
    final key = _groupKeyForProduct(product.id);
    final currentList = List<AuditProductBatch>.from(
      _auditBatchesByGroup[key] ?? const <AuditProductBatch>[],
    );
    final idx = batchIndex ?? 0;

    while (currentList.length <= idx) {
      currentList.add(_newEmptyBatch(product));
    }

    final target = currentList[idx];
    final nextCartons =
        (newCartons ?? target.cartonQty).clamp(0, 99999);
    final nextPacks = (newPacks ?? target.packQty).clamp(0, 99999);

    currentList[idx] = target.copyWith(
      outletName: _effectiveMerchantName,
      cartonQty: nextCartons,
      packQty: nextPacks,
      updatedAt: DateTime.now(),
      isSubmitted: false,
    );

    setState(() {
      _auditBatchesByGroup[key] = currentList;
    });
    _persistAuditBatches();
  }

  Future<void> _pickDateForBatch(
    AlRabieProduct product, {
    int batchIndex = 0,
  }) async {
    final key = _groupKeyForProduct(product.id);
    final existingList = _auditBatchesByGroup[key] ?? const <AuditProductBatch>[];
    final DateTime? initialDate =
        batchIndex < existingList.length ? existingList[batchIndex].batchDate : null;

    final result = await showFlexibleBatchDatePicker(
      context: context,
      initialDate: initialDate,
      productName: product.name,
      productCode: product.code,
      batchNumber: existingList.length > 1 ? batchIndex + 1 : null,
    );
    if (result == null || !mounted) return;

    final currentList = List<AuditProductBatch>.from(
      _auditBatchesByGroup[key] ?? const <AuditProductBatch>[],
    );
    while (currentList.length <= batchIndex) {
      currentList.add(_newEmptyBatch(product));
    }

    final target = currentList[batchIndex];
    currentList[batchIndex] = target.copyWith(
      outletName: _effectiveMerchantName,
      batchDate: result.date,
      clearBatchDate: result.cleared,
      updatedAt: DateTime.now(),
      isSubmitted: false,
    );

    setState(() {
      _auditBatchesByGroup[key] = currentList;
    });
    await _persistAuditBatches();
  }

  void _addBatchRowForProduct(AlRabieProduct product) {
    final key = _groupKeyForProduct(product.id);
    final currentList = List<AuditProductBatch>.from(
      _auditBatchesByGroup[key] ?? const <AuditProductBatch>[],
    );
    if (currentList.isEmpty) {
      currentList.add(_newEmptyBatch(product));
    }
    currentList.add(_newEmptyBatch(product));

    setState(() {
      _auditBatchesByGroup[key] = currentList;
    });
    _persistAuditBatches();
  }

  void _removeBatchRowForProduct(AlRabieProduct product, int batchIndex) {
    final key = _groupKeyForProduct(product.id);
    final currentList = List<AuditProductBatch>.from(
      _auditBatchesByGroup[key] ?? const <AuditProductBatch>[],
    );
    if (batchIndex < 0 || batchIndex >= currentList.length) return;

    currentList.removeAt(batchIndex);
    setState(() {
      if (currentList.isEmpty) {
        _auditBatchesByGroup.remove(key);
      } else {
        _auditBatchesByGroup[key] = currentList;
      }
    });
    _persistAuditBatches();
  }

  void _setOrderCarton(String productId, int newValue) {
    final clamped = newValue.clamp(0, 99999);
    setState(() {
      _orderCartons[productId] = clamped;
    });
    final ctrl = _orderCartonControllers[productId];
    if (ctrl != null && ctrl.text != '$clamped') {
      ctrl.text = '$clamped';
      ctrl.selection = TextSelection.fromPosition(
        TextPosition(offset: ctrl.text.length),
      );
    }
  }

  int get _auditedItemsCount {
    int count = 0;
    for (final p in _catalogProducts) {
      final batches = _batchesForProduct(p.id);
      if (batches.any((b) => b.hasQuantity)) {
        count++;
      }
    }
    return count;
  }

  int get _totalAuditCartons {
    int sum = 0;
    for (final p in _catalogProducts) {
      for (final b in _batchesForProduct(p.id)) {
        sum += b.cartonQty;
      }
    }
    return sum;
  }

  int get _totalAuditPacks {
    int sum = 0;
    for (final p in _catalogProducts) {
      for (final b in _batchesForProduct(p.id)) {
        sum += b.packQty;
      }
    }
    return sum;
  }

  List<AuditProductBatch> get _pendingSubmitBatchesForCurrentOutlet {
    final List<AuditProductBatch> pending = <AuditProductBatch>[];
    for (final p in _catalogProducts) {
      for (final b in _batchesForProduct(p.id)) {
        if (!b.isSubmitted && b.hasQuantity) {
          pending.add(b);
        }
      }
    }
    return pending;
  }

  int get _totalOrderCartons =>
      _orderCartons.values.fold<int>(0, (sum, v) => sum + v);

  int get _orderedDistinctProductsCount =>
      _orderCartons.values.where((v) => v > 0).length;

  double get _totalOrderAmount {
    double total = 0;
    for (final p in _catalogProducts) {
      final qty = _orderCartons[p.id] ?? 0;
      if (qty > 0) {
        total += qty * p.cartonPrice;
      }
    }
    return total;
  }

  /// إرسال الجرد الأسبوعي للمشرف (يحفظ كل دفعة وتاريخ بشكل مستقل محلياً ويرفعها لـ Supabase / Sync Queue)
  Future<void> _submitInventoryToSupervisor() async {
    FocusScope.of(context).unfocus();

    if (_auditedItemsCount == 0) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            behavior: SnackBarBehavior.floating,
            backgroundColor: Colors.red.shade700,
            content: const Directionality(
              textDirection: TextDirection.rtl,
              child: Text(
                'يرجى إدخال كمية صنف واحد على الأقل قبل إرسال الجرد للمشرف.',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
            ),
          ),
        );
      return;
    }

    final pendingBatches = _pendingSubmitBatchesForCurrentOutlet;
    if (pendingBatches.isEmpty) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          const SnackBar(
            behavior: SnackBarBehavior.floating,
            backgroundColor: AppConstants.deepNavyBlue,
            content: Directionality(
              textDirection: TextDirection.rtl,
              child: Text(
                'جميع الدفعات الحالية مرسلة ومحفوظة بالفعل. أضف دفعة/تاريخاً جديداً للإرسال.',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
            ),
          ),
        );
      return;
    }

    setState(() => _isSubmittingAudit = true);

    try {
      final now = DateTime.now();
      final batchRef =
          'AUD-${now.month}${now.day}-${now.millisecondsSinceEpoch.toString().substring(9)}';
      bool syncedOnline = false;

      final Map<String, Map<String, dynamic>> localAuditCache =
          _offlineSync.getCachedInventoryAudits();

      // ربط العميل المدخل بفرع المندوب في جدول customers وإرجاع customer_id
      final int? resolvedCustomerId =
          await _offlineSync.resolveOrCreateCustomerForBranch(
        customerName: _customerController.text,
        branchNumber: widget.userProfile.branchNumber,
        branchName: widget.userProfile.branchId,
        repId: widget.userProfile.id,
      );
      if (_customerController.text.trim().isNotEmpty &&
          !_branchCustomers.contains(_customerController.text.trim())) {
        _branchCustomers.insert(0, _customerController.text.trim());
      }

      final selectedWh = OnyxWarehouseModel.resolveDefaultWarehouse(
        wCode: _selectedWarehouseCode,
        branchNumber: widget.userProfile.branchNumber,
        branchName: widget.userProfile.branchId,
        warehouses: _warehouses,
      );

      final Set<String> submittedBatchIds = <String>{};
      int sentCartons = 0;
      int sentPacks = 0;

      for (final product in _catalogProducts) {
        final productBatches = _batchesForProduct(product.id);
        final toSubmit = productBatches
            .where((b) => !b.isSubmitted && b.hasQuantity)
            .toList();
        if (toSubmit.isEmpty) continue;

        final totalProductCartons =
            productBatches.fold<int>(0, (s, b) => s + b.cartonQty);
        final totalProductPacks =
            productBatches.fold<int>(0, (s, b) => s + b.packQty);

        localAuditCache[product.id] = <String, dynamic>{
          'product_id': product.id,
          'sku': product.code,
          'product_name': product.name,
          'category': product.category,
          'carton_qty': totalProductCartons,
          'pack_qty': totalProductPacks,
          'carton_count': totalProductCartons,
          'pack_count': totalProductPacks,
          'damaged_qty': 0,
          'returned_qty': 0,
          'w_code': selectedWh.wCode,
          'w_name': selectedWh.wName,
          'W_CODE': selectedWh.wCode,
          'W_NAME': selectedWh.wName,
          'notes':
              'جرد ميداني مرسل للمشرف ($batchRef) - المخزن: ${selectedWh.wCode} - التاجر: $_effectiveMerchantName - [${product.code}] ${product.name}',
          'audited_at': now.toIso8601String(),
        };

        for (final batch in toSubmit) {
          sentCartons += batch.cartonQty;
          sentPacks += batch.packQty;

          await _offlineSync.appendReportRecord(<String, dynamic>{
            'record_type': 'audit',
            'reference_no': batchRef,
            'batch_id': batch.id,
            if (batch.batchDateIso != null) 'batch_date': batch.batchDateIso,
            'rep_id': widget.userProfile.id,
            'rep_name': widget.userProfile.fullName,
            'rep_username': widget.userProfile.username,
            'branch_name':
                widget.userProfile.branchId ?? 'فرع صنعاء',
            'customer_name': _effectiveMerchantName,
            'product_id': AlRabieCatalog.databaseIdForProduct(product.id),
            'sku': product.code,
            'product_name': product.name,
            'category': product.category,
            'image_asset': product.imageAsset,
            'carton_qty': batch.cartonQty,
            'pack_qty': batch.packQty,
            'w_code': selectedWh.wCode,
            'w_name': selectedWh.wName,
            'W_CODE': selectedWh.wCode,
            'W_NAME': selectedWh.wName,
            'created_at': now.toIso8601String(),
          });

          syncedOnline = await _offlineSync.enqueueOrSyncOperation(
            table: AppConstants.tableInventoryAudits,
            action: 'insert',
            payload: <String, dynamic>{
              if (resolvedCustomerId != null)
                'customer_id': resolvedCustomerId,
              'product_id': product.id,
              'stock_qty': batch.cartonQty,
              'carton_qty': batch.cartonQty,
              'pack_qty': batch.packQty,
              if (batch.batchDateIso != null) 'batch_date': batch.batchDateIso,
              'batch_id': batch.id,
              'rep_id': widget.userProfile.id,
              'audited_by': widget.userProfile.id,
              'audit_date': now.toIso8601String(),
            },
          );
          submittedBatchIds.add(batch.id);
        }
      }

      // تحديث حالة الدفعات المرسلة دون حذف أي دفعة أو تاريخ سابق
      for (final key in _auditBatchesByGroup.keys.toList()) {
        final list = _auditBatchesByGroup[key]!;
        _auditBatchesByGroup[key] = list
            .map(
              (b) => submittedBatchIds.contains(b.id)
                  ? b.copyWith(
                      isSubmitted: true,
                      wCode: selectedWh.wCode,
                      wName: selectedWh.wName,
                    )
                  : b,
            )
            .toList();
      }
      await _persistAuditBatches();

      await AuditLogService.instance.logAction(
        userId: widget.userProfile.id,
        userName: widget.userProfile.fullName,
        userRole: widget.userProfile.role,
        branchName: widget.userProfile.branchId ?? 'فرع صنعاء',
        actionType: 'submit_inventory_audit',
        targetEntity: batchRef,
        details:
            'إرسال جرد مخزون للمشرف (${submittedBatchIds.length} دفعة • $sentCartons كرتون • $sentPacks عبوة) - المخزن: ${selectedWh.wCode} - العميل: $_effectiveMerchantName',
      );

      await _offlineSync.cacheInventoryAudits(localAuditCache);

      final summaryText =
          'تم إرسال الجرد ($batchRef) بنجاح • العميل: $_effectiveMerchantName • الدفعات المرسلة: ${submittedBatchIds.length} ($sentCartons كرتون و $sentPacks عبوة)';

      if (mounted) {
        setState(() {
          _lastAuditSubmissionBanner = summaryText;
        });

        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              behavior: SnackBarBehavior.floating,
              backgroundColor: Colors.green.shade800,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
              ),
              content: Directionality(
                textDirection: TextDirection.rtl,
                child: Row(
                  children: [
                    const Icon(
                      Icons.check_circle_rounded,
                      color: Colors.white,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        syncedOnline
                            ? 'تم إرسال جرد أصناف الربيع للمشرف ومزامنته مباشرة ($batchRef)'
                            : 'تم اعتماد الجرد ($batchRef) وحفظه للإرسال للمشرف فور توفر الشبكة',
                        style: const TextStyle(fontWeight: FontWeight.bold),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
      }
    } finally {
      if (mounted) {
        setState(() => _isSubmittingAudit = false);
      }
    }
  }

  /// إرسال طلب البضاعة السريع للفرع
  Future<void> _submitOrderToBranch() async {
    FocusScope.of(context).unfocus();

    if (_totalOrderCartons <= 0) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            behavior: SnackBarBehavior.floating,
            backgroundColor: Colors.red.shade700,
            content: const Directionality(
              textDirection: TextDirection.rtl,
              child: Text(
                'يرجى تحديد كمية صنف واحد على الأقل لإرسال طلب البضاعة للفرع.',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
            ),
          ),
        );
      return;
    }

    setState(() => _isSubmittingOrder = true);

    try {
      final now = DateTime.now();
      final orderNumber =
          'ORD-${now.month}${now.day}-${now.millisecondsSinceEpoch.toString().substring(9)}';
      final branchName =
          widget.userProfile.branchId ?? 'الفرع الرئيسي - صنعاء';
      final totalAmount = _totalOrderAmount;
      final totalCartons = _totalOrderCartons;

      final List<String> summaryItems = <String>[];
      for (final p in _catalogProducts) {
        final qty = _orderCartons[p.id] ?? 0;
        if (qty > 0) {
          summaryItems.add('[${p.code}] ${p.name} ($qty كرتون)');
        }
      }

      // تحديث الكاش المحلي للطلبات
      final selectedWh = OnyxWarehouseModel.resolveDefaultWarehouse(
        wCode: _selectedWarehouseCode,
        branchNumber: widget.userProfile.branchNumber,
        branchName: branchName,
        warehouses: _warehouses,
      );
      final merchantLabel = _effectiveMerchantName;
      final cachedOrders = _offlineSync.getCachedOrders();
      final newOrderJson = <String, dynamic>{
        'id': orderNumber,
        'order_number': orderNumber,
        'customer_name': merchantLabel,
        'branch_name': branchName,
        'status': 'pending',
        'items_count': totalCartons,
        'total_amount': totalAmount,
        'created_at': now.toIso8601String(),
        'summary_items': summaryItems,
        'W_CODE': selectedWh.wCode,
        'W_NAME': selectedWh.wName,
      };
      cachedOrders.insert(0, newOrderJson);
      await _offlineSync.cacheOrders(cachedOrders);

      // ربط العميل المدخل بفرع المندوب في جدول customers وإرجاع customer_id
      final int? resolvedCustomerId =
          await _offlineSync.resolveOrCreateCustomerForBranch(
        customerName: _customerController.text,
        branchNumber: widget.userProfile.branchNumber,
        branchName: branchName,
        repId: widget.userProfile.id,
      );
      if (_customerController.text.trim().isNotEmpty &&
          !_branchCustomers.contains(_customerController.text.trim())) {
        _branchCustomers.insert(0, _customerController.text.trim());
      }

      bool syncedOnline = false;
      for (final p in _catalogProducts) {
        final qty = _orderCartons[p.id] ?? 0;
        if (qty > 0) {
          await _offlineSync.appendReportRecord(<String, dynamic>{
            'record_type': 'order',
            'reference_no': orderNumber,
            'rep_id': widget.userProfile.id,
            'rep_name': widget.userProfile.fullName,
            'rep_username': widget.userProfile.username,
            'branch_name': branchName,
            'customer_name': merchantLabel,
            'product_id': AlRabieCatalog.databaseIdForProduct(p.id),
            'sku': p.code,
            'product_name': p.name,
            'category': p.category,
            'image_asset': p.imageAsset,
            'carton_qty': qty,
            'pack_qty': 0,
            'w_code': selectedWh.wCode,
            'w_name': selectedWh.wName,
            'W_CODE': selectedWh.wCode,
            'W_NAME': selectedWh.wName,
            'created_at': now.toIso8601String(),
          });

          syncedOnline = await _offlineSync.enqueueOrSyncOperation(
            table: AppConstants.tableOrders,
            action: 'insert',
            payload: <String, dynamic>{
              if (resolvedCustomerId != null)
                'customer_id': resolvedCustomerId,
              'product_id': p.id,
              'order_qty': qty,
              'items_count': qty,
              'status': 'pending',
              'rep_id': widget.userProfile.id,
              'created_by': widget.userProfile.id,
              'order_date': now.toIso8601String(),
            },
          );
        }
      }

      await AuditLogService.instance.logAction(
        userId: widget.userProfile.id,
        userName: widget.userProfile.fullName,
        userRole: widget.userProfile.role,
        branchName: branchName,
        actionType: 'create_order',
        targetEntity: orderNumber,
        details:
            'إنشاء طلب بضاعة للفرع ($_orderedDistinctProductsCount أصناف • $totalCartons كرتون) - المخزن: ${selectedWh.wCode} - العميل: $merchantLabel',
      );

      if (mounted) {
        setState(() {
          _lastOrderSubmissionBanner =
              'تم إرسال الطلب ($orderNumber) للفرع • العميل: $merchantLabel • الإجمالي: $totalCartons كرتون';
          for (final p in _catalogProducts) {
            _orderCartons[p.id] = 0;
            _orderCartonControllers[p.id]?.text = '0';
          }
          _orderNotesController.clear();
        });

        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              behavior: SnackBarBehavior.floating,
              backgroundColor: AppConstants.deepNavyBlue,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
              ),
              content: Directionality(
                textDirection: TextDirection.rtl,
                child: Row(
                  children: [
                    const Icon(
                      Icons.local_shipping_rounded,
                      color: AppConstants.royalGold,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        syncedOnline
                            ? 'تم إرسال طلب أصناف الربيع ($orderNumber) للفرع بنجاح ($totalCartons كرتون)'
                            : 'تم حفظ طلب البضاعة ($orderNumber) محلياً وسيتم إرساله للفرع فور توفر الشبكة ($totalCartons كرتون)',
                        style: const TextStyle(fontWeight: FontWeight.bold),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
      }
    } finally {
      if (mounted) {
        setState(() => _isSubmittingOrder = false);
      }
    }
  }

  void _resetCurrentAuditQuantities() {
    setState(() {
      for (final p in _catalogProducts) {
        final key = _groupKeyForProduct(p.id);
        final list = _auditBatchesByGroup[key];
        if (list == null) continue;
        final keptSubmitted = list.where((b) => b.isSubmitted).toList();
        if (keptSubmitted.isEmpty) {
          _auditBatchesByGroup.remove(key);
        } else {
          _auditBatchesByGroup[key] = keptSubmitted;
        }
      }
    });
    _persistAuditBatches();
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colorScheme = theme.colorScheme;
    final filtered = _filteredProducts;
    final totalCatalogCount = _catalogProducts.length;

    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: AppConstants.cleanLightGrey,
        appBar: AppBar(
          backgroundColor: AppConstants.deepNavyBlue,
          foregroundColor: Colors.white,
          titleSpacing: 12,
          title: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(
                  color: AppConstants.royalGold,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Icon(
                  Icons.storefront_rounded,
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
                      widget.userProfile.fullName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                        color: Colors.white,
                      ),
                    ),
                    Text(
                      'مندوب مبيعات الربيع • ${widget.userProfile.branchId ?? "الفرع الرئيسي"}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 11,
                        color: Colors.white70,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          actions: [
            ValueListenableBuilder<bool>(
              valueListenable: _offlineSync.isOnlineNotifier,
              builder: (context, isOnline, _) {
                return Container(
                  margin: const EdgeInsets.symmetric(vertical: 12),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: isOnline
                        ? Colors.green.shade600
                        : AppConstants.royalGold,
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        isOnline
                            ? Icons.cloud_done_rounded
                            : Icons.offline_bolt_rounded,
                        size: 13,
                        color: isOnline
                            ? Colors.white
                            : AppConstants.deepNavyBlue,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        isOnline ? 'متصل' : 'محلي',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.bold,
                          color: isOnline
                              ? Colors.white
                              : AppConstants.deepNavyBlue,
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
            if (widget.onSwitchToFullDashboard != null)
              IconButton(
                tooltip: 'اللوحة الكاملة',
                onPressed: widget.onSwitchToFullDashboard,
                icon: const Icon(
                  Icons.dashboard_customize_outlined,
                  color: AppConstants.royalGold,
                ),
              ),
            IconButton(
              tooltip: 'تسجيل الخروج',
              onPressed: widget.isSigningOut ? null : widget.onSignOut,
              icon: const Icon(Icons.logout_rounded),
            ),
          ],
        ),
        body: SafeArea(
          child: Column(
            children: [
              // ===============================================================
              // 1. شريط اختيار التاجر + الخيارين الرئيسيين + البحث والفئات
              // ===============================================================
              Container(
                color: Colors.white,
                padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // حقل اختياري ومرن للعميل / التاجر مرتبط بفرع المندوب
                    FlexibleCustomerField(
                      controller: _customerController,
                      suggestedCustomers: _branchCustomers,
                      branchName: widget.userProfile.branchId,
                      labelText: 'اسم العميل / التاجر',
                      hintText:
                          'اكتب اسم العميل يدوياً لربطه بـ ${widget.userProfile.branchId ?? "الفرع"}...',
                      onChanged: (_) => setState(() {}),
                    ),
                    const SizedBox(height: 8),
                    DropdownButtonFormField<String>(
                      value: _warehouses
                              .any((w) => w.wCode == _selectedWarehouseCode)
                          ? _selectedWarehouseCode
                          : (_warehouses.isNotEmpty
                              ? _warehouses.first.wCode
                              : null),
                      isExpanded: true,
                      decoration: InputDecoration(
                        labelText: 'المخزن المرتبط (W_CODE / W_NAME)',
                        prefixIcon: const Icon(
                          Icons.warehouse_outlined,
                          color: AppConstants.deepNavyBlue,
                          size: 20,
                        ),
                        filled: true,
                        fillColor: AppConstants.cleanLightGrey,
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 10,
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                          borderSide: BorderSide(color: Colors.grey.shade300),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                          borderSide: BorderSide(color: Colors.grey.shade300),
                        ),
                      ),
                      items: _warehouses.map((wh) {
                        return DropdownMenuItem<String>(
                          value: wh.wCode,
                          child: Text(
                            wh.displayLabel,
                            style: const TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 13,
                              color: AppConstants.deepNavyBlue,
                            ),
                          ),
                        );
                      }).toList(),
                      onChanged: (val) {
                        if (val != null) {
                          setState(() => _selectedWarehouseCode = val);
                        }
                      },
                    ),
                    const SizedBox(height: 8),

                    // الخياران الرئيسيان للمندوب عند زيارة التاجر:
                    // 1) جرد المخزون  |  2) طلب بضاعة للفرع
                    Row(
                      children: [
                        Expanded(
                          child: _MainRepOptionButton(
                            isSelected: _activeSection == 0,
                            icon: Icons.fact_check_rounded,
                            title: 'جرد المخزون',
                            subtitle: 'كتالوج الربيع + إرسال للمشرف',
                            badgeText: '$_auditedItemsCount/$totalCatalogCount',
                            onTap: () => setState(() => _activeSection = 0),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: _MainRepOptionButton(
                            isSelected: _activeSection == 1,
                            icon: Icons.add_shopping_cart_rounded,
                            title: 'طلب بضاعة',
                            subtitle: 'إرسال طلب سريع للفرع',
                            badgeText: _totalOrderCartons > 0
                                ? '$_totalOrderCartons كرتون'
                                : 'ORDER',
                            onTap: () => setState(() => _activeSection = 1),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),

                    // شريط البحث السريع بالاسم أو رقم الصنف الرسمي (43002001 / JLP-3001)
                    TextField(
                      controller: _searchController,
                      onChanged: (val) => setState(() => _searchQuery = val),
                      decoration: InputDecoration(
                        hintText:
                            'ابحث بالاسم أو رقم الصنف (43002001 أو JLP-3001)...',
                        prefixIcon: const Icon(Icons.search_rounded, size: 20),
                        suffixIcon: _searchQuery.isNotEmpty
                            ? IconButton(
                                icon: const Icon(Icons.clear_rounded, size: 18),
                                onPressed: () {
                                  _searchController.clear();
                                  setState(() => _searchQuery = '');
                                },
                              )
                            : (_activeSection == 0 && _auditedItemsCount > 0
                                ? TextButton(
                                    onPressed: _resetCurrentAuditQuantities,
                                    child: const Text(
                                      'تصفير',
                                      style: TextStyle(fontSize: 12),
                                    ),
                                  )
                                : null),
                        filled: true,
                        fillColor: AppConstants.cleanLightGrey,
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 10,
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                          borderSide: BorderSide.none,
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),

                    // شريط تصنيفات أصناف الربيع (عصير 185، 330، 1 لتر، برازما، حليب، شراب...)
                    SizedBox(
                      height: 36,
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        itemCount: AlRabieCatalog.categories.length,
                        separatorBuilder: (_, __) => const SizedBox(width: 6),
                        itemBuilder: (context, index) {
                          final cat = AlRabieCatalog.categories[index];
                          final isSelected = _selectedCategory == cat;
                          return ChoiceChip(
                            label: Text(cat),
                            selected: isSelected,
                            visualDensity: VisualDensity.compact,
                            onSelected: (_) {
                              setState(() => _selectedCategory = cat);
                            },
                            selectedColor: AppConstants.softRoyalGold,
                            backgroundColor: AppConstants.cleanLightGrey,
                            side: BorderSide(
                              color: isSelected
                                  ? AppConstants.royalGold
                                  : Colors.grey.shade300,
                            ),
                            labelStyle: TextStyle(
                              fontSize: 11.5,
                              color: AppConstants.deepNavyBlue,
                              fontWeight: isSelected
                                  ? FontWeight.w800
                                  : FontWeight.w600,
                            ),
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),

              // شريط تأكيد آخر عملية إرسال (إن وجد)
              if (_activeSection == 0 &&
                  _lastAuditSubmissionBanner != null) ...[
                Container(
                  width: double.infinity,
                  color: Colors.green.shade50,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 8,
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.verified_rounded,
                        size: 18,
                        color: Colors.green.shade800,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _lastAuditSubmissionBanner!,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: Colors.green.shade900,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              if (_activeSection == 1 &&
                  _lastOrderSubmissionBanner != null) ...[
                Container(
                  width: double.infinity,
                  color: AppConstants.softRoyalGold,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 8,
                  ),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.local_shipping_rounded,
                        size: 18,
                        color: AppConstants.deepNavyBlue,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _lastOrderSubmissionBanner!,
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: AppConstants.deepNavyBlue,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],

              // ===============================================================
              // 2. قائمة أصناف الربيع (جرد المخزون أو طلب البضاعة) مع الصور الرسمية
              // ===============================================================
              Expanded(
                child: _activeSection == 0
                    ? _buildInventoryAuditList(filtered)
                    : _buildQuickOrderList(filtered),
              ),

              // ===============================================================
              // 3. الشريط السفلي الثابت للإرسال الفوري (للمشرف أو للفرع)
              // ===============================================================
              _activeSection == 0
                  ? _buildAuditBottomActionBar()
                  : _buildOrderBottomActionBar(),
            ],
          ),
        ),
      ),
    );
  }

  /// قائمة جرد أصناف الربيع مع الصورة الرسمية وإدخال الكمية السريع والدفعات متعددة التواريخ لكل منفذ
  Widget _buildInventoryAuditList(List<AlRabieProduct> products) {
    if (products.isEmpty) {
      return const Center(
        child: Text('لا توجد أصناف مطابقة لبحثك.'),
      );
    }

    return ListView.builder(
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 16),
      itemCount: products.length,
      itemBuilder: (context, index) {
        final product = products[index];
        final batches = _batchesForProduct(product.id);
        final totalCartons =
            batches.fold<int>(0, (sum, b) => sum + b.cartonQty);
        final totalPacks = batches.fold<int>(0, (sum, b) => sum + b.packQty);
        final isEntered = totalCartons > 0 || totalPacks > 0;
        final hasMultipleBatches = batches.length > 1;
        final primaryBatch = batches.isNotEmpty ? batches.first : null;

        return Card(
          margin: const EdgeInsets.only(bottom: 10),
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: BorderSide(
              color: isEntered ? AppConstants.royalGold : Colors.grey.shade300,
              width: isEntered ? 1.5 : 1.0,
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    AlRabieProductThumbnail(
                      imageAsset: product.imageAsset,
                      category: product.category,
                      size: 54,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 7,
                                  vertical: 2.5,
                                ),
                                decoration: BoxDecoration(
                                  color: AppConstants.deepNavyBlue,
                                  borderRadius: BorderRadius.circular(7),
                                ),
                                child: Text(
                                  product.code,
                                  textDirection: TextDirection.ltr,
                                  style: const TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.bold,
                                    color: AppConstants.royalGold,
                                  ),
                                ),
                              ),
                              const Spacer(),
                              if (isEntered)
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: AppConstants.softRoyalGold,
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                  child: Text(
                                    hasMultipleBatches
                                        ? '${batches.length} دفعات • $totalCartons كرتون'
                                        : 'مجرود',
                                    style: const TextStyle(
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.bold,
                                      color: AppConstants.deepNavyBlue,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                          const SizedBox(height: 5),
                          Text(
                            product.name,
                            style: const TextStyle(
                              fontWeight: FontWeight.w800,
                              fontSize: 14,
                              color: AppConstants.deepNavyBlue,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '${product.itmUnt} (${product.pSize} × ${product.itemSize}) • ${product.gCode}',
                            style: const TextStyle(
                              fontSize: 11,
                              color: Colors.black54,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                if (!hasMultipleBatches) ...[
                  Row(
                    children: [
                      Expanded(
                        child: InteractiveQuantityCalculatorBox(
                          label: 'كرتون',
                          value: primaryBatch?.cartonQty ?? 0,
                          productName: product.name,
                          productCode: product.code,
                          imageAsset: product.imageAsset,
                          category: product.category,
                          primaryColor: AppConstants.deepNavyBlue,
                          onQuantitySaved: (val) => _updateOrCreateBatchQty(
                            product,
                            batchIndex: 0,
                            newCartons: val,
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: InteractiveQuantityCalculatorBox(
                          label: 'عبوة (فرط)',
                          value: primaryBatch?.packQty ?? 0,
                          productName: product.name,
                          productCode: product.code,
                          imageAsset: product.imageAsset,
                          category: product.category,
                          primaryColor: Colors.blueGrey.shade800,
                          onQuantitySaved: (val) => _updateOrCreateBatchQty(
                            product,
                            batchIndex: 0,
                            newPacks: val,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: _BatchDateSelectorButton(
                          batchDate: primaryBatch?.batchDate,
                          isSubmitted: primaryBatch?.isSubmitted ?? false,
                          onTap: () => _pickDateForBatch(
                            product,
                            batchIndex: 0,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      OutlinedButton.icon(
                        onPressed: () => _addBatchRowForProduct(product),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: AppConstants.deepNavyBlue,
                          backgroundColor: AppConstants.softRoyalGold,
                          side: const BorderSide(color: AppConstants.royalGold),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 8,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(11),
                          ),
                        ),
                        icon: const Icon(Icons.add_circle_outline_rounded, size: 16),
                        label: const Text(
                          'إضافة دفعة/تاريخ',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                    ],
                  ),
                ] else ...[
                  for (int bIdx = 0; bIdx < batches.length; bIdx++) ...[
                    _AuditBatchRowCard(
                      batchNumber: bIdx + 1,
                      batch: batches[bIdx],
                      product: product,
                      onPickDate: () => _pickDateForBatch(
                        product,
                        batchIndex: bIdx,
                      ),
                      onCartonsChanged: (val) => _updateOrCreateBatchQty(
                        product,
                        batchIndex: bIdx,
                        newCartons: val,
                      ),
                      onPacksChanged: (val) => _updateOrCreateBatchQty(
                        product,
                        batchIndex: bIdx,
                        newPacks: val,
                      ),
                      onRemove: () => _removeBatchRowForProduct(product, bIdx),
                    ),
                    const SizedBox(height: 8),
                  ],
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: OutlinedButton.icon(
                      onPressed: () => _addBatchRowForProduct(product),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: AppConstants.deepNavyBlue,
                        backgroundColor: AppConstants.softRoyalGold,
                        side: const BorderSide(color: AppConstants.royalGold),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 8,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(11),
                        ),
                      ),
                      icon: const Icon(Icons.add_circle_outline_rounded, size: 16),
                      label: const Text(
                        'إضافة دفعة بتاريخ آخر',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  /// قائمة طلب البضاعة السريع للفرع مع الصور الرسمية
  Widget _buildQuickOrderList(List<AlRabieProduct> products) {
    if (products.isEmpty) {
      return const Center(
        child: Text('لا توجد أصناف مطابقة لبحثك.'),
      );
    }

    return ListView.builder(
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 16),
      itemCount: products.length + 1,
      itemBuilder: (context, index) {
        if (index == 0) {
          return Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: TextField(
              controller: _orderNotesController,
              decoration: InputDecoration(
                hintText: 'ملاحظات سريعة للفرع (مثل: توصيل مستعجل للتاجر)...',
                prefixIcon: const Icon(Icons.edit_note_rounded),
                filled: true,
                fillColor: Colors.white,
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 12,
                ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide(color: Colors.grey.shade300),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide(color: Colors.grey.shade300),
                ),
              ),
            ),
          );
        }

        final product = products[index - 1];
        final qty = _orderCartons[product.id] ?? 0;
        final isSelected = qty > 0;

        return Card(
          margin: const EdgeInsets.only(bottom: 10),
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: BorderSide(
              color: isSelected ? AppConstants.royalGold : Colors.grey.shade300,
              width: isSelected ? 1.5 : 1.0,
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                AlRabieProductThumbnail(
                  imageAsset: product.imageAsset,
                  category: product.category,
                  size: 52,
                ),
                const SizedBox(width: 10),
                Expanded(
                  flex: 6,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: AppConstants.deepNavyBlue,
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          product.code,
                          textDirection: TextDirection.ltr,
                          style: const TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.bold,
                            color: AppConstants.royalGold,
                          ),
                        ),
                      ),
                      const SizedBox(height: 5),
                      Text(
                        product.name,
                        style: const TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 13.5,
                          color: AppConstants.deepNavyBlue,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${product.itmUnt} (${product.pSize} × ${product.itemSize}) • ${product.gCode}',
                        style: const TextStyle(
                          fontSize: 11,
                          color: Colors.black54,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  flex: 5,
                  child: InteractiveQuantityCalculatorBox(
                    label: 'كرتون مطلوب',
                    value: qty,
                    productName: product.name,
                    productCode: product.code,
                    imageAsset: product.imageAsset,
                    category: product.category,
                    primaryColor: AppConstants.deepNavyBlue,
                    onQuantitySaved: (val) => _setOrderCarton(product.id, val),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  /// الشريط السفلي لإرسال الجرد للمشرف
  Widget _buildAuditBottomActionBar() {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
      decoration: BoxDecoration(
        color: Colors.white,
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.06),
            blurRadius: 10,
            offset: const Offset(0, -3),
          ),
        ],
      ),
      child: Row(
        children: [
          Expanded(
            flex: 4,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'المجرود: $_auditedItemsCount / ${_catalogProducts.length}',
                  style: const TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 13,
                    color: AppConstants.deepNavyBlue,
                  ),
                ),
                Text(
                  '$_totalAuditCartons كرتون • $_totalAuditPacks عبوة',
                  style: const TextStyle(
                    fontSize: 11.5,
                    color: Colors.black54,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            flex: 5,
            child: SizedBox(
              height: 48,
              child: FilledButton.icon(
                onPressed:
                    _isSubmittingAudit ? null : _submitInventoryToSupervisor,
                style: FilledButton.styleFrom(
                  backgroundColor: AppConstants.deepNavyBlue,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
                icon: _isSubmittingAudit
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Icon(
                        Icons.send_rounded,
                        color: AppConstants.royalGold,
                        size: 18,
                      ),
                label: const Text(
                  'إرسال الجرد للمشرف',
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontWeight: FontWeight.w900,
                    fontSize: 13.5,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// الشريط السفلي لإرسال طلب البضاعة للفرع
  Widget _buildOrderBottomActionBar() {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
      decoration: BoxDecoration(
        color: Colors.white,
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.06),
            blurRadius: 10,
            offset: const Offset(0, -3),
          ),
        ],
      ),
      child: Row(
        children: [
          Expanded(
            flex: 4,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'الأصناف المحددة: $_orderedDistinctProductsCount',
                  style: const TextStyle(
                    fontSize: 12,
                    color: Colors.black54,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                Text(
                  '$_totalOrderCartons كرتون مطلوب',
                  style: const TextStyle(
                    fontWeight: FontWeight.w900,
                    fontSize: 15,
                    color: AppConstants.deepNavyBlue,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            flex: 5,
            child: SizedBox(
              height: 48,
              child: FilledButton.icon(
                onPressed: _isSubmittingOrder ? null : _submitOrderToBranch,
                style: FilledButton.styleFrom(
                  backgroundColor: AppConstants.royalGold,
                  foregroundColor: AppConstants.deepNavyBlue,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
                icon: _isSubmittingOrder
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: AppConstants.deepNavyBlue,
                        ),
                      )
                    : const Icon(
                        Icons.local_shipping_rounded,
                        color: AppConstants.deepNavyBlue,
                        size: 19,
                      ),
                label: const Text(
                  'إرسال الطلب للفرع',
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontWeight: FontWeight.w900,
                    fontSize: 14,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// زر الخيار الرئيسي للمندوب (جرد المخزون / طلب بضاعة)
class _MainRepOptionButton extends StatelessWidget {
  final bool isSelected;
  final IconData icon;
  final String title;
  final String subtitle;
  final String badgeText;
  final VoidCallback onTap;

  const _MainRepOptionButton({
    required this.isSelected,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.badgeText,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(16),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: isSelected ? AppConstants.deepNavyBlue : Colors.white,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: isSelected ? AppConstants.royalGold : Colors.grey.shade300,
            width: isSelected ? 1.8 : 1.0,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  icon,
                  size: 20,
                  color: isSelected
                      ? AppConstants.royalGold
                      : AppConstants.deepNavyBlue,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontWeight: FontWeight.w900,
                      fontSize: 14,
                      color:
                          isSelected ? Colors.white : AppConstants.deepNavyBlue,
                    ),
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: isSelected
                        ? AppConstants.royalGold
                        : AppConstants.softRoyalGold,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    badgeText,
                    style: const TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w900,
                      color: AppConstants.deepNavyBlue,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              subtitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11,
                color: isSelected ? Colors.white70 : Colors.black54,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// أداة إدخال كميات مزدوجة: تدعم أزرار (+ / -) والإدخال الرقمي المباشر بالكيبورد معاً
class _DirectNumericStepper extends StatelessWidget {
  final String label;
  final TextEditingController controller;
  final Color primaryColor;
  final VoidCallback onDecrement;
  final VoidCallback onIncrement;
  final ValueChanged<String> onChanged;

  const _DirectNumericStepper({
    required this.label,
    required this.controller,
    required this.primaryColor,
    required this.onDecrement,
    required this.onIncrement,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      decoration: BoxDecoration(
        color: AppConstants.cleanLightGrey,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.grey.shade300),
      ),
      child: Row(
        children: [
          InkWell(
            onTap: onDecrement,
            borderRadius: BorderRadius.circular(8),
            child: Container(
              width: 32,
              height: 32,
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: Colors.grey.shade300),
              ),
              child: Icon(Icons.remove_rounded, size: 18, color: primaryColor),
            ),
          ),
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  height: 24,
                  child: TextField(
                    controller: controller,
                    keyboardType: TextInputType.number,
                    textAlign: TextAlign.center,
                    inputFormatters: [
                      FilteringTextInputFormatter.digitsOnly,
                    ],
                    onChanged: onChanged,
                    onTap: () {
                      controller.selection = TextSelection(
                        baseOffset: 0,
                        extentOffset: controller.text.length,
                      );
                    },
                    style: TextStyle(
                      fontWeight: FontWeight.w900,
                      fontSize: 15,
                      color: primaryColor,
                    ),
                    decoration: const InputDecoration(
                      border: InputBorder.none,
                      isDense: true,
                      contentPadding: EdgeInsets.zero,
                    ),
                  ),
                ),
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w600,
                    color: Colors.black54,
                  ),
                ),
              ],
            ),
          ),
          InkWell(
            onTap: onIncrement,
            borderRadius: BorderRadius.circular(8),
            child: Container(
              width: 32,
              height: 32,
              decoration: BoxDecoration(
                color: primaryColor,
                borderRadius: BorderRadius.circular(8),
              ),
              child: const Icon(
                Icons.add_rounded,
                size: 18,
                color: Colors.white,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// زر اختيار التاريخ الحر لدفعة الصنف
class _BatchDateSelectorButton extends StatelessWidget {
  final DateTime? batchDate;
  final bool isSubmitted;
  final VoidCallback onTap;

  const _BatchDateSelectorButton({
    required this.batchDate,
    required this.isSubmitted,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final bool hasDate = batchDate != null;
    final String dateText =
        hasDate ? formatBatchDateSlash(batchDate!) : 'تحديد تاريخ الصنف';

    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(11),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: hasDate
              ? AppConstants.deepNavyBlue.withOpacity(0.06)
              : AppConstants.cleanLightGrey,
          borderRadius: BorderRadius.circular(11),
          border: Border.all(
            color: hasDate ? AppConstants.deepNavyBlue : Colors.grey.shade300,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              hasDate ? Icons.event_available_rounded : Icons.date_range_rounded,
              size: 16,
              color: hasDate ? AppConstants.deepNavyBlue : Colors.black54,
            ),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                dateText,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textDirection: hasDate ? TextDirection.ltr : TextDirection.rtl,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: hasDate ? FontWeight.w900 : FontWeight.w700,
                  color: hasDate ? AppConstants.deepNavyBlue : Colors.black54,
                ),
              ),
            ),
            if (isSubmitted) ...[
              const SizedBox(width: 6),
              Icon(
                Icons.check_circle_rounded,
                size: 14,
                color: Colors.green.shade700,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// بطاقة دفعة مستقلة داخل بطاقة الصنف (تاريخ حر + كمية كرتون وعبوة + حذف)
class _AuditBatchRowCard extends StatelessWidget {
  final int batchNumber;
  final AuditProductBatch batch;
  final AlRabieProduct product;
  final VoidCallback onPickDate;
  final ValueChanged<int> onCartonsChanged;
  final ValueChanged<int> onPacksChanged;
  final VoidCallback onRemove;

  const _AuditBatchRowCard({
    required this.batchNumber,
    required this.batch,
    required this.product,
    required this.onPickDate,
    required this.onCartonsChanged,
    required this.onPacksChanged,
    required this.onRemove,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: AppConstants.cleanLightGrey,
        borderRadius: BorderRadius.circular(13),
        border: Border.all(
          color: batch.isSubmitted
              ? Colors.green.shade300
              : (batch.hasQuantity ? AppConstants.royalGold : Colors.grey.shade300),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: AppConstants.deepNavyBlue,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  'دفعة $batchNumber',
                  style: const TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w900,
                    color: AppConstants.royalGold,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _BatchDateSelectorButton(
                  batchDate: batch.batchDate,
                  isSubmitted: batch.isSubmitted,
                  onTap: onPickDate,
                ),
              ),
              const SizedBox(width: 4),
              if (batch.isSubmitted)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.green.shade50,
                    borderRadius: BorderRadius.circular(7),
                    border: Border.all(color: Colors.green.shade300),
                  ),
                  child: Text(
                    'مرسلة',
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w800,
                      color: Colors.green.shade800,
                    ),
                  ),
                ),
              IconButton(
                tooltip: 'حذف الدفعة',
                visualDensity: VisualDensity.compact,
                onPressed: onRemove,
                icon: Icon(
                  Icons.delete_outline_rounded,
                  size: 18,
                  color: Colors.red.shade700,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: InteractiveQuantityCalculatorBox(
                  label: 'كرتون',
                  value: batch.cartonQty,
                  productName: product.name,
                  productCode: product.code,
                  imageAsset: product.imageAsset,
                  category: product.category,
                  primaryColor: AppConstants.deepNavyBlue,
                  onQuantitySaved: onCartonsChanged,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: InteractiveQuantityCalculatorBox(
                  label: 'عبوة (فرط)',
                  value: batch.packQty,
                  productName: product.name,
                  productCode: product.code,
                  imageAsset: product.imageAsset,
                  category: product.category,
                  primaryColor: Colors.blueGrey.shade800,
                  onQuantitySaved: onPacksChanged,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

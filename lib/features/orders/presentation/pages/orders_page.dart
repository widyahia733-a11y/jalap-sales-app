import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../../core/constants/al_rabie_catalog.dart';
import '../../../../core/constants/app_constants.dart';
import '../../../../core/models/onyx_models.dart';
import '../../../../core/utils/audit_log_service.dart';
import '../../../../core/utils/offline_sync_service.dart';
import '../../../../core/widgets/quantity_calculator_sheet.dart';

/// حالات الطلب الميداني
enum OrderStatus {
  pending,
  completed,
  cancelled,
}

extension OrderStatusExtension on OrderStatus {
  String get arabicLabel {
    switch (this) {
      case OrderStatus.pending:
        return 'قيد الانتظار';
      case OrderStatus.completed:
        return 'مكتمل';
      case OrderStatus.cancelled:
        return 'ملغى';
    }
  }

  String get dbValue {
    switch (this) {
      case OrderStatus.pending:
        return 'pending';
      case OrderStatus.completed:
        return 'completed';
      case OrderStatus.cancelled:
        return 'cancelled';
    }
  }

  MaterialColor get badgeColor {
    switch (this) {
      case OrderStatus.pending:
        return Colors.amber;
      case OrderStatus.completed:
        return Colors.green;
      case OrderStatus.cancelled:
        return Colors.red;
    }
  }

  IconData get icon {
    switch (this) {
      case OrderStatus.pending:
        return Icons.hourglass_top_rounded;
      case OrderStatus.completed:
        return Icons.check_circle_rounded;
      case OrderStatus.cancelled:
        return Icons.cancel_rounded;
    }
  }

  static OrderStatus fromString(String? raw) {
    final normalized = (raw ?? '').trim().toLowerCase();
    if (normalized == 'completed' || normalized == 'مكتمل') {
      return OrderStatus.completed;
    }
    if (normalized == 'cancelled' ||
        normalized == 'canceled' ||
        normalized == 'ملغى') {
      return OrderStatus.cancelled;
    }
    return OrderStatus.pending;
  }
}

/// عنصر سطر داخل الفاتورة / الطلب متوافق مع حقول الصنف في أونكس (`IAS_ITM_MST` / `IAS_ITM_DTL`)
class OrderLineItem {
  final String code;
  final String productName;
  final String category;
  final String imageAsset;
  final double unitPrice;
  final String gCode;
  final String itemSize;
  final String itmUnt;
  final int pSize;
  int quantity;

  OrderLineItem({
    required this.code,
    required this.productName,
    required this.category,
    required this.imageAsset,
    required this.unitPrice,
    this.gCode = '',
    this.itemSize = '',
    this.itmUnt = 'كرتون',
    this.pSize = 18,
    this.quantity = 0,
  });

  double get lineTotal => unitPrice * quantity;
}

/// نموذج الطلب الميداني المرتبط بجدول `orders` وبالمخزن (`WAREHOUSE_DETAILS`)
class FieldOrderModel {
  final String id;
  final String orderNumber;
  final String customerName;
  final String branchName;
  final OrderStatus status;
  final int itemsCount;
  final double totalAmount;
  final DateTime createdAt;
  final List<String> summaryItems;
  final String wCode;
  final String wName;

  const FieldOrderModel({
    required this.id,
    required this.orderNumber,
    required this.customerName,
    required this.branchName,
    required this.status,
    required this.itemsCount,
    required this.totalAmount,
    required this.createdAt,
    this.summaryItems = const [],
    this.wCode = '',
    this.wName = '',
  });

  factory FieldOrderModel.fromJson(
    Map<String, dynamic> json,
    int index, {
    Map<int, String>? customersById,
    Map<String, String>? branchByRepId,
    String? fallbackBranch,
  }) {
    final int qty = _parseInt(json['order_qty'] ?? json['items_count'], 0);
    final AlRabieProduct? product =
        AlRabieCatalog.findBySkuOrId(json['product_id']?.toString());
    final rawSummary = json['summary_items'];
    final List<String> parsedSummary = (rawSummary is List &&
            rawSummary.isNotEmpty)
        ? rawSummary.map((e) => e.toString()).toList()
        : (product != null && qty > 0
            ? <String>['[${product.code}] ${product.name} ($qty كرتون)']
            : const <String>[]);

    final int? custId = int.tryParse(json['customer_id']?.toString() ?? '');
    final String? repId = json['rep_id']?.toString();
    final String resolvedCustomer = (json['customer_name'] ??
            json['customer'] ??
            (custId != null && customersById != null
                ? customersById[custId]
                : null) ??
            'عميل عام (بدون تحديد)')
        .toString();
    final String resolvedBranch = (json['branch_name'] ??
            json['branch'] ??
            (repId != null && branchByRepId != null
                ? branchByRepId[repId]
                : null) ??
            fallbackBranch ??
            'فرع صنعاء')
        .toString();
    final double resolvedTotal =
        (json['total_amount'] ?? json['total']) != null
            ? _parseDouble(json['total_amount'] ?? json['total'], 0.0)
            : (product != null ? product.cartonPrice * qty : 0.0);

    return FieldOrderModel(
      id: json['id']?.toString() ?? 'ORD-${1000 + index}',
      orderNumber: (json['order_number'] ??
              json['code'] ??
              (json['id'] != null
                  ? 'INV-${json['id']}'
                  : 'INV-${202600 + index + 1}'))
          .toString(),
      customerName: resolvedCustomer,
      branchName: resolvedBranch,
      status: OrderStatusExtension.fromString(json['status']?.toString()),
      itemsCount: qty,
      totalAmount: resolvedTotal,
      createdAt: DateTime.tryParse(
            (json['order_date'] ?? json['created_at'])?.toString() ?? '',
          ) ??
          DateTime.now(),
      summaryItems: parsedSummary,
      wCode: (json['W_CODE'] ?? json['w_code'] ?? '').toString(),
      wName: (json['W_NAME'] ?? json['w_name'] ?? '').toString(),
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'order_number': orderNumber,
      'customer_name': customerName,
      'branch_name': branchName,
      'status': status.dbValue,
      'items_count': itemsCount,
      'total_amount': totalAmount,
      'created_at': createdAt.toIso8601String(),
      'summary_items': summaryItems,
      if (wCode.isNotEmpty) 'W_CODE': wCode,
      if (wName.isNotEmpty) 'W_NAME': wName,
    };
  }

  static int _parseInt(dynamic val, int fallback) {
    if (val is int) return val;
    if (val is num) return val.toInt();
    if (val is String) return int.tryParse(val) ?? fallback;
    return fallback;
  }

  static double _parseDouble(dynamic val, double fallback) {
    if (val is num) return val.toDouble();
    if (val is String) return double.tryParse(val) ?? fallback;
    return fallback;
  }
}

/// شاشة إدارة الطلبات والمبيعات الميدانية المرتبطة بجدول `orders`
/// تدعم العمل بدون إنترنت (Offline-First) والعملة الديناميكية (ر.ي).
class OrdersPage extends StatefulWidget {
  final String? currentUserId;
  final String? currentBranchId;

  const OrdersPage({
    super.key,
    this.currentUserId,
    this.currentBranchId,
  });

  @override
  State<OrdersPage> createState() => _OrdersPageState();
}

class _OrdersPageState extends State<OrdersPage> {
  final OfflineSyncService _offlineSync = OfflineSyncService.instance;

  List<FieldOrderModel> _orders = [];
  List<String> _availableCustomers = <String>[];
  List<OnyxWarehouseModel> _warehouses =
      List<OnyxWarehouseModel>.from(OnyxWarehouseModel.defaultWarehouses);
  OrderStatus? _selectedFilter;
  bool _isLoading = false;

  bool _isValidUuid(String? value) {
    if (value == null || value.trim().isEmpty) return false;
    return RegExp(
      r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
    ).hasMatch(value.trim());
  }

  String _friendlyErrorMessage(Object error) {
    if (error is PostgrestException) {
      if (error.message.trim().isNotEmpty) {
        return error.message;
      }
    }
    final raw = error.toString();
    if (raw.contains('SocketException') ||
        raw.contains('Failed host lookup') ||
        raw.contains('ClientException')) {
      return 'تعذر الاتصال بالخادم، يرجى التحقق من اتصال الإنترنت';
    }
    return raw.length > 120 ? '${raw.substring(0, 120)}...' : raw;
  }

  void _showOrderSnackBar(
    String message, {
    required IconData icon,
    bool isError = false,
  }) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          behavior: SnackBarBehavior.floating,
          backgroundColor:
              isError ? Colors.red.shade700 : AppConstants.deepNavyBlue,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
          content: Directionality(
            textDirection: TextDirection.rtl,
            child: Row(
              children: [
                Icon(
                  icon,
                  color: isError ? Colors.white : AppConstants.royalGold,
                  size: 20,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    message,
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
  }

  @override
  void initState() {
    super.initState();
    _loadOrders();
  }

  Future<void> _loadOrders({bool showLoader = true}) async {
    if (showLoader && mounted) {
      setState(() => _isLoading = true);
    }

    // 1. قراءة الطلبات المخزنة محلياً (Offline Cache)
    final cachedOrdersJson = _offlineSync.getCachedOrders();
    if (cachedOrdersJson.isNotEmpty) {
      _orders = List<FieldOrderModel>.generate(
        cachedOrdersJson.length,
        (i) => FieldOrderModel.fromJson(cachedOrdersJson[i], i),
      );
    } else if (_orders.isEmpty) {
      _orders = _defaultFieldOrders();
      await _persistOrdersLocally();
    }

    // 2. تحديث قائمة المخازن المعتمدة ومحاولة التحديث من Supabase إذا كان متصلاً
    try {
      _warehouses = await _offlineSync.fetchOnyxWarehouses();
    } catch (_) {}

    if (AppConstants.isSupabaseConfigured) {
      final supabase = Supabase.instance.client;
      final Map<int, String> customersById = <int, String>{};
      final Map<int, String> branchesById = <int, String>{};
      final Map<String, String> branchByRepId = <String, String>{};

      try {
        final custRows = await supabase
            .from(AppConstants.tableCustomers)
            .select('id, customer_name')
            .order('created_at', ascending: false)
            .limit(100);
        final List<String> names = <String>[];
        for (final row in custRows) {
          final cId = int.tryParse(row['id']?.toString() ?? '');
          final cName = row['customer_name']?.toString().trim() ?? '';
          if (cId != null && cName.isNotEmpty) {
            customersById[cId] = cName;
          }
          if (cName.isNotEmpty && !names.contains(cName)) {
            names.add(cName);
          }
        }
        _availableCustomers = names;
      } catch (error) {
        debugPrint('Orders customers lookup info: $error');
      }

      try {
        final branchRows = await supabase
            .from(AppConstants.tableBranches)
            .select('id, branch_name');
        for (final row in branchRows) {
          final bId = int.tryParse(row['id']?.toString() ?? '');
          final bName = row['branch_name']?.toString().trim() ?? '';
          if (bId != null && bName.isNotEmpty) {
            branchesById[bId] = bName;
          }
        }
        final userRows = await supabase
            .from(AppConstants.tableUsersProfiles)
            .select('id, branch_id');
        for (final row in userRows) {
          final uId = row['id']?.toString() ?? '';
          final bId = int.tryParse(row['branch_id']?.toString() ?? '');
          if (uId.isNotEmpty && bId != null && branchesById.containsKey(bId)) {
            branchByRepId[uId] = branchesById[bId]!;
          }
        }
      } catch (error) {
        debugPrint('Orders branch lookup info: $error');
      }

      try {
        final rows = await supabase
            .from(AppConstants.tableOrders)
            .select(
              'id, customer_id, rep_id, product_id, order_qty, status, order_date',
            )
            .order('order_date', ascending: false)
            .limit(30);

        if (rows.isNotEmpty) {
          final loaded = <FieldOrderModel>[];
          for (int i = 0; i < rows.length; i++) {
            loaded.add(
              FieldOrderModel.fromJson(
                rows[i],
                i,
                customersById: customersById,
                branchByRepId: branchByRepId,
                fallbackBranch: widget.currentBranchId,
              ),
            );
          }
          if (loaded.isNotEmpty) {
            _orders = loaded;
            await _persistOrdersLocally();
          }
        }
      } catch (error) {
        debugPrint('Orders offline cache active: $error');
      }
    }

    if (mounted) {
      setState(() => _isLoading = false);
    }
  }

  Future<void> _persistOrdersLocally() async {
    await _offlineSync.cacheOrders(_orders.map((o) => o.toJson()).toList());
  }

  List<FieldOrderModel> _defaultFieldOrders() {
    return <FieldOrderModel>[];
  }

  List<FieldOrderModel> get _filteredOrders {
    if (_selectedFilter == null) return _orders;
    return _orders.where((o) => o.status == _selectedFilter).toList();
  }

  /// تحديث حالة الطلب وحفظها محلياً وفي طابور المزامنة
  Future<void> _updateOrderStatus(
    FieldOrderModel order,
    OrderStatus newStatus,
  ) async {
    setState(() {
      final index = _orders.indexWhere((o) => o.id == order.id);
      if (index != -1) {
        _orders[index] = FieldOrderModel(
          id: order.id,
          orderNumber: order.orderNumber,
          customerName: order.customerName,
          branchName: order.branchName,
          status: newStatus,
          itemsCount: order.itemsCount,
          totalAmount: order.totalAmount,
          createdAt: order.createdAt,
          summaryItems: order.summaryItems,
        );
      }
    });

    await _persistOrdersLocally();

    if (!mounted) return;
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
            child: Text(
              'تم تحديث حالة الفاتورة (${order.orderNumber}) إلى: ${newStatus.arabicLabel}',
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
          ),
        ),
      );
  }

  /// فتح نافذة إضافة طلب ميداني جديد (Create Order Sheet) مع حقل عميل مرن/اختياري وحاسبة كميات رقمية
  Future<void> _openCreateOrderSheet() async {
    final TextEditingController customerController = TextEditingController();
    final List<OrderLineItem> catalogLines = List<OrderLineItem>.generate(
      AlRabieCatalog.items.length,
      (idx) {
        final p = AlRabieCatalog.items[idx];
        return OrderLineItem(
          code: p.code,
          productName: p.name,
          category: p.category,
          imageAsset: p.imageAsset,
          unitPrice: p.cartonPrice,
          gCode: p.gCode,
          itemSize: p.itemSize,
          itmUnt: p.itmUnt,
          pSize: p.pSize,
          quantity: 0,
        );
      },
    );

    String selectedWCode = OnyxWarehouseModel.resolveDefaultWarehouse(
      branchName: widget.currentBranchId,
      warehouses: _warehouses,
    ).wCode;
    if (!_warehouses.any((w) => w.wCode == selectedWCode) &&
        _warehouses.isNotEmpty) {
      selectedWCode = _warehouses.first.wCode;
    }
    bool isSubmitting = false;
    String? submitError;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (sheetContext) {
        return StatefulBuilder(
          builder: (context, setSheetState) {
            final colorScheme = Theme.of(context).colorScheme;

            final int totalCartons = catalogLines.fold<int>(
              0,
              (sum, item) => sum + item.quantity,
            );
            final double grandTotal = catalogLines.fold<double>(
              0.0,
              (sum, item) => sum + item.lineTotal,
            );
            final bool canSubmit = !isSubmitting && totalCartons > 0;

            Future<void> submitOrder() async {
              if (isSubmitting) return;
              if (totalCartons <= 0) {
                _showOrderSnackBar(
                  'يرجى تحديد كمية صنف واحد على الأقل.',
                  icon: Icons.warning_amber_rounded,
                  isError: true,
                );
                return;
              }

              setSheetState(() {
                isSubmitting = true;
                submitError = null;
              });

              try {
                final now = DateTime.now();
                final newOrderNum = 'INV-${202682 + _orders.length}';
                final selectedLines =
                    catalogLines.where((l) => l.quantity > 0).toList();
                final selectedSummaries = selectedLines
                    .map((l) =>
                        '[${l.code}] ${l.productName} (${l.quantity} كرتون)')
                    .toList();
                final rawCustomer = customerController.text.trim();
                final effectiveCustomer = rawCustomer.isEmpty
                    ? 'عميل عام (بدون تحديد)'
                    : rawCustomer;
                final branchName = widget.currentBranchId ?? 'فرع صنعاء';
                final selectedWh = OnyxWarehouseModel.resolveDefaultWarehouse(
                  wCode: selectedWCode,
                  branchName: branchName,
                  warehouses: _warehouses,
                );

                String? validRepUuid;
                if (_isValidUuid(widget.currentUserId)) {
                  validRepUuid = widget.currentUserId!.trim();
                } else if (AppConstants.isSupabaseConfigured) {
                  try {
                    final authId =
                        Supabase.instance.client.auth.currentUser?.id;
                    if (_isValidUuid(authId)) {
                      validRepUuid = authId;
                    }
                  } catch (_) {}
                }

                int? resolvedCustId;
                if (rawCustomer.isNotEmpty) {
                  resolvedCustId =
                      await _offlineSync.resolveOrCreateCustomerForBranch(
                    customerName: rawCustomer,
                    branchName: branchName,
                    repId: validRepUuid,
                  );
                }

                final List<Map<String, dynamic>> orderPayloads =
                    selectedLines.map((line) {
                  return <String, dynamic>{
                    if (resolvedCustId != null) 'customer_id': resolvedCustId,
                    if (validRepUuid != null) 'rep_id': validRepUuid,
                    'product_id': AlRabieCatalog.databaseIdForProduct(line.code),
                    'order_qty': line.quantity,
                    'status': OrderStatus.pending.dbValue,
                    'order_date': now.toIso8601String(),
                  };
                }).toList();

                if (AppConstants.isSupabaseConfigured) {
                  await Supabase.instance.client
                      .from(AppConstants.tableOrders)
                      .insert(orderPayloads);
                }

                final newOrder = FieldOrderModel(
                  id: 'ORD-${now.millisecondsSinceEpoch}',
                  orderNumber: newOrderNum,
                  customerName: effectiveCustomer,
                  branchName: branchName,
                  status: OrderStatus.pending,
                  itemsCount: totalCartons,
                  totalAmount: grandTotal,
                  createdAt: now,
                  summaryItems: selectedSummaries,
                  wCode: selectedWh.wCode,
                  wName: selectedWh.wName,
                );

                if (mounted) {
                  setState(() {
                    _orders = <FieldOrderModel>[newOrder, ..._orders];
                  });
                }

                await _persistOrdersLocally();

                for (final line in selectedLines) {
                  await _offlineSync.appendReportRecord(<String, dynamic>{
                    'record_type': 'order',
                    'reference_no': newOrder.orderNumber,
                    'rep_id': widget.currentUserId ?? '',
                    'rep_name': 'إدارة المبيعات / المشرف',
                    'rep_username': 'admin_master',
                    'branch_name': newOrder.branchName,
                    'customer_name': newOrder.customerName,
                    'product_id': AlRabieCatalog.databaseIdForProduct(line.code),
                    'sku': line.code,
                    'product_name': line.productName,
                    'category': line.category,
                    'image_asset': line.imageAsset,
                    'carton_qty': line.quantity,
                    'pack_qty': 0,
                    'w_code': selectedWh.wCode,
                    'w_name': selectedWh.wName,
                    'W_CODE': selectedWh.wCode,
                    'W_NAME': selectedWh.wName,
                    'created_at': newOrder.createdAt.toIso8601String(),
                  });
                }

                await AuditLogService.instance.logAction(
                  userId: widget.currentUserId ?? 'admin_master',
                  userName: 'إدارة المبيعات / المشرف',
                  userRole: 'admin',
                  branchName: newOrder.branchName,
                  actionType: 'create_order',
                  targetEntity: newOrder.orderNumber,
                  details:
                      'إنشاء طلب بضاعة (${newOrder.itemsCount} كرتون) - العميل: ${newOrder.customerName} - المخزن: ${selectedWh.wCode}',
                );

                await _loadOrders(showLoader: false);

                if (sheetContext.mounted) {
                  Navigator.of(sheetContext).pop();
                }

                if (mounted) {
                  _showOrderSnackBar(
                    'تم اعتماد وإصدار الفاتورة ($newOrderNum) بنجاح ($totalCartons كرتون)',
                    icon: Icons.verified_rounded,
                  );
                }
              } catch (error) {
                debugPrint('Submit order error: $error');
                final friendly = _friendlyErrorMessage(error);
                if (sheetContext.mounted) {
                  setSheetState(() {
                    submitError = 'تعذر اعتماد وإصدار الفاتورة: $friendly';
                  });
                }
                if (mounted) {
                  _showOrderSnackBar(
                    'فشل اعتماد وإصدار الفاتورة: $friendly',
                    icon: Icons.error_outline_rounded,
                    isError: true,
                  );
                }
              } finally {
                if (sheetContext.mounted) {
                  setSheetState(() => isSubmitting = false);
                }
              }
            }

            return Directionality(
              textDirection: TextDirection.rtl,
              child: Padding(
                padding: EdgeInsets.only(
                  right: 20,
                  left: 20,
                  top: 16,
                  bottom: MediaQuery.of(context).viewInsets.bottom + 20,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Center(
                      child: Container(
                        width: 44,
                        height: 5,
                        decoration: BoxDecoration(
                          color: colorScheme.outlineVariant,
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                    ),
                    const SizedBox(height: 14),
                    const Row(
                      children: [
                        CircleAvatar(
                          backgroundColor: AppConstants.softRoyalGold,
                          foregroundColor: AppConstants.deepNavyBlue,
                          child: Icon(Icons.add_shopping_cart_rounded),
                        ),
                        SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                               Text(
                                'إنشاء طلب توريد أصناف الربيع',
                                style: TextStyle(
                                  fontSize: 17,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                              Text(
                                'يعرض اسم الصنف ورقم الصنف الرسمي (SKU) وصورة الصنف مباشرة',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: Colors.black54,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    FlexibleCustomerField(
                      controller: customerController,
                      suggestedCustomers: _availableCustomers,
                      labelText: 'اسم العميل / نقطة البيع (اختياري)',
                      hintText:
                          'اكتب اسم العميل يدوياً أو اختر من القائمة (اختياري)...',
                      onChanged: (_) => setSheetState(() {}),
                    ),
                    const SizedBox(height: 10),
                    DropdownButtonFormField<String>(
                      value: selectedWCode,
                      isExpanded: true,
                      decoration: InputDecoration(
                        labelText: 'المخزن المربوط بالطلب (W_CODE / W_NAME)',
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
                          vertical: 11,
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
                          setSheetState(() => selectedWCode = val);
                        }
                      },
                    ),
                    const SizedBox(height: 12),
                    const Text(
                      'اضغط على خانة الكمية لفتح الحاسبة الرقمية وإدخال الكراتين:',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 13.5,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Flexible(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxHeight: 280),
                        child: ListView.separated(
                          shrinkWrap: true,
                          itemCount: catalogLines.length,
                          separatorBuilder: (_, __) =>
                               const Divider(height: 1),
                          itemBuilder: (context, idx) {
                            final line = catalogLines[idx];
                            final isSelected = line.quantity > 0;
                            return Container(
                              color: isSelected
                                  ? AppConstants.softRoyalGold.withOpacity(0.6)
                                  : null,
                              padding: const EdgeInsets.symmetric(
                                vertical: 8,
                                horizontal: 6,
                              ),
                              child: Row(
                                children: [
                                  AlRabieProductThumbnail(
                                    imageAsset: line.imageAsset,
                                    category: line.category,
                                    size: 44,
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    flex: 6,
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 6,
                                            vertical: 2,
                                          ),
                                          decoration: BoxDecoration(
                                            color: AppConstants.deepNavyBlue,
                                            borderRadius:
                                                BorderRadius.circular(6),
                                          ),
                                          child: Text(
                                            line.code,
                                            textDirection: TextDirection.ltr,
                                            style: const TextStyle(
                                              fontSize: 10.5,
                                              fontWeight: FontWeight.bold,
                                              color: AppConstants.royalGold,
                                            ),
                                          ),
                                        ),
                                        const SizedBox(height: 3),
                                        Text(
                                          line.productName,
                                          style: TextStyle(
                                            fontWeight: isSelected
                                                ? FontWeight.bold
                                                : FontWeight.w600,
                                            fontSize: 13.5,
                                            color: AppConstants.deepNavyBlue,
                                          ),
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          '${line.itmUnt} (${line.pSize} × ${line.itemSize})',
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
                                      label: 'كرتون',
                                      value: line.quantity,
                                      productName: line.productName,
                                      productCode: line.code,
                                      imageAsset: line.imageAsset,
                                      category: line.category,
                                      onQuantitySaved: (val) {
                                        setSheetState(() {
                                          line.quantity = val;
                                        });
                                      },
                                    ),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                      ),
                    ),
                    const SizedBox(height: 14),
                    Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: AppConstants.softRoyalGold,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: AppConstants.royalGold),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          const Text(
                            'إجمالي الكميات المطلوبة:',
                            style: TextStyle(
                              fontSize: 13,
                              color: AppConstants.deepNavyBlue,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          Text(
                            '$totalCartons كرتون',
                            style: const TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w900,
                              color: AppConstants.deepNavyBlue,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (submitError != null) ...[
                      const SizedBox(height: 12),
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: Colors.red.shade50,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: Colors.red.shade300),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.error_outline_rounded,
                              color: Colors.red.shade700,
                              size: 20,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                submitError!,
                                style: TextStyle(
                                  color: Colors.red.shade900,
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                    const SizedBox(height: 16),
                    SizedBox(
                      height: 54,
                      child: FilledButton.icon(
                        onPressed: canSubmit ? submitOrder : null,
                        style: FilledButton.styleFrom(
                          backgroundColor: AppConstants.deepNavyBlue,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(16),
                          ),
                        ),
                        icon: isSubmitting
                            ? const SizedBox(
                                width: 20,
                                height: 20,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Colors.white,
                                ),
                              )
                            : const Icon(
                                Icons.verified_rounded,
                                color: AppConstants.royalGold,
                              ),
                        label: const Text(
                          'اعتماد وإصدار الفاتورة الآن',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;

    final int pendingCount =
        _orders.where((o) => o.status == OrderStatus.pending).length;
    final int completedCount =
        _orders.where((o) => o.status == OrderStatus.completed).length;

    final displayedOrders = _filteredOrders;

    return Scaffold(
      backgroundColor: AppConstants.cleanLightGrey,
      appBar: AppBar(
        title: const Text(
          'إدارة الطلبات والمبيعات الميدانية',
          style: TextStyle(fontWeight: FontWeight.w800, fontSize: 18),
        ),
        backgroundColor: AppConstants.deepNavyBlue,
        foregroundColor: Colors.white,
        actions: [
          IconButton(
            tooltip: 'تحديث الطلبات',
            onPressed: _loadOrders,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        heroTag: 'orders_fab',
        onPressed: _openCreateOrderSheet,
        backgroundColor: AppConstants.royalGold,
        foregroundColor: AppConstants.deepNavyBlue,
        icon: const Icon(Icons.add_shopping_cart_rounded),
        label: const Text(
          'طلب جديد',
          style: TextStyle(fontWeight: FontWeight.w900),
        ),
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : Column(
              children: [
                // ملخص إحصائي للطلبات بالعملة الديناميكية (ر.ي)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
                  child: Row(
                    children: [
                      Expanded(
                        child: _OrderMetricTile(
                          title: 'إجمالي الطلبات',
                          value: '${_orders.length} طلب',
                          color: Colors.indigo,
                          icon: Icons.inventory_2_outlined,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: _OrderMetricTile(
                          title: 'قيد الانتظار',
                          value: '$pendingCount طلب',
                          color: Colors.amber,
                          icon: Icons.hourglass_top_rounded,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: _OrderMetricTile(
                          title: 'مكتمل',
                          value: '$completedCount طلب',
                          color: Colors.green,
                          icon: Icons.task_alt_rounded,
                        ),
                      ),
                    ],
                  ),
                ),

                // شريط فلترة حالات الطلب
                SizedBox(
                  height: 44,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    children: [
                      ChoiceChip(
                        label: Text('الكل (${_orders.length})'),
                        selected: _selectedFilter == null,
                        selectedColor: AppConstants.softRoyalGold,
                        onSelected: (_) =>
                            setState(() => _selectedFilter = null),
                      ),
                      const SizedBox(width: 8),
                      ...OrderStatus.values.map((status) {
                        final isSelected = _selectedFilter == status;
                        return Padding(
                          padding: const EdgeInsets.only(left: 8),
                          child: ChoiceChip(
                            avatar: Icon(
                              status.icon,
                              size: 16,
                              color: status.badgeColor.shade700,
                            ),
                            label: Text(status.arabicLabel),
                            selected: isSelected,
                            selectedColor: status.badgeColor.shade100,
                            onSelected: (_) {
                              setState(() => _selectedFilter = status);
                            },
                          ),
                        );
                      }),
                    ],
                  ),
                ),
                const SizedBox(height: 8),

                // قائمة الطلبات
                Expanded(
                  child: displayedOrders.isEmpty
                      ? const Center(
                          child: Text('لا توجد طلبات ضمن هذا التصنيف حالياً.'),
                        )
                      : ListView.builder(
                          padding: const EdgeInsets.fromLTRB(16, 4, 16, 90),
                          itemCount: displayedOrders.length,
                          itemBuilder: (context, index) {
                            final order = displayedOrders[index];
                            final badgeColor = order.status.badgeColor;

                            return Card(
                              elevation: 0,
                              margin: const EdgeInsets.only(bottom: 12),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(20),
                                side: BorderSide(
                                  color: badgeColor.shade200,
                                ),
                              ),
                              child: Padding(
                                padding: const EdgeInsets.all(16),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 10,
                                            vertical: 4,
                                          ),
                                          decoration: BoxDecoration(
                                            color: AppConstants.deepNavyBlue,
                                            borderRadius:
                                                BorderRadius.circular(10),
                                          ),
                                          child: Text(
                                            order.orderNumber,
                                            textDirection: TextDirection.ltr,
                                            style: const TextStyle(
                                              fontWeight: FontWeight.w900,
                                              fontSize: 12,
                                              color: AppConstants.royalGold,
                                            ),
                                          ),
                                        ),
                                        const Spacer(),
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 12,
                                            vertical: 5,
                                          ),
                                          decoration: BoxDecoration(
                                            color: badgeColor.shade50,
                                            borderRadius:
                                                BorderRadius.circular(14),
                                            border: Border.all(
                                              color: badgeColor.shade300,
                                            ),
                                          ),
                                          child: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Icon(
                                                order.status.icon,
                                                size: 15,
                                                color: badgeColor.shade800,
                                              ),
                                              const SizedBox(width: 5),
                                              Text(
                                                order.status.arabicLabel,
                                                style: TextStyle(
                                                  fontSize: 12,
                                                  fontWeight: FontWeight.bold,
                                                  color: badgeColor.shade900,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 10),
                                    Text(
                                      order.customerName,
                                      style: const TextStyle(
                                        fontWeight: FontWeight.w800,
                                        fontSize: 16,
                                        color: AppConstants.deepNavyBlue,
                                      ),
                                    ),
                                    const SizedBox(height: 4),
                                    Row(
                                      children: [
                                        Icon(
                                          Icons.location_on_outlined,
                                          size: 15,
                                          color: colorScheme.onSurfaceVariant,
                                        ),
                                        const SizedBox(width: 4),
                                        Text(
                                          order.branchName,
                                          style: TextStyle(
                                            fontSize: 12.5,
                                            color: colorScheme.onSurfaceVariant,
                                          ),
                                        ),
                                        const SizedBox(width: 14),
                                        Icon(
                                          Icons.inventory_2_outlined,
                                          size: 15,
                                          color: colorScheme.onSurfaceVariant,
                                        ),
                                        const SizedBox(width: 4),
                                        Text(
                                          '${order.itemsCount} كرتون',
                                          style: TextStyle(
                                            fontSize: 12.5,
                                            color: colorScheme.onSurfaceVariant,
                                          ),
                                        ),
                                      ],
                                    ),
                                    if (order.summaryItems.isNotEmpty) ...[
                                      const SizedBox(height: 10),
                                      Container(
                                        width: double.infinity,
                                        padding: const EdgeInsets.all(10),
                                        decoration: BoxDecoration(
                                          color: AppConstants.cleanLightGrey,
                                          borderRadius:
                                              BorderRadius.circular(12),
                                        ),
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: order.summaryItems
                                              .map(
                                                (line) => Padding(
                                                  padding:
                                                      const EdgeInsets.only(
                                                    bottom: 2,
                                                  ),
                                                  child: Text(
                                                    '• $line',
                                                    style: const TextStyle(
                                                      fontSize: 12,
                                                    ),
                                                  ),
                                                ),
                                              )
                                              .toList(),
                                        ),
                                      ),
                                    ],
                                    const Divider(height: 22),
                                    Row(
                                      children: [
                                        Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              'إجمالي الكميات المطلوبة',
                                              style: TextStyle(
                                                fontSize: 11.5,
                                                color: colorScheme
                                                    .onSurfaceVariant,
                                              ),
                                            ),
                                            Text(
                                              '${order.itemsCount} كرتون',
                                              style: const TextStyle(
                                                fontSize: 17,
                                                fontWeight: FontWeight.w900,
                                                color:
                                                    AppConstants.deepNavyBlue,
                                              ),
                                            ),
                                          ],
                                        ),
                                        const Spacer(),
                                        if (order.status == OrderStatus.pending)
                                          FilledButton.tonalIcon(
                                            onPressed: () => _updateOrderStatus(
                                              order,
                                              OrderStatus.completed,
                                            ),
                                            style: FilledButton.styleFrom(
                                              backgroundColor:
                                                  AppConstants.softRoyalGold,
                                              foregroundColor:
                                                  AppConstants.deepNavyBlue,
                                            ),
                                            icon: const Icon(
                                              Icons.check_circle_outline,
                                              size: 18,
                                            ),
                                            label: const Text(
                                              'تأكيد التسليم',
                                              style: TextStyle(
                                                fontWeight: FontWeight.bold,
                                              ),
                                            ),
                                          ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                ),
              ],
            ),
    );
  }
}

class _OrderMetricTile extends StatelessWidget {
  final String title;
  final String value;
  final MaterialColor color;
  final IconData icon;

  const _OrderMetricTile({
    required this.title,
    required this.value,
    required this.color,
    required this.icon,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: color.shade200),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: AppConstants.deepNavyBlue),
          const SizedBox(height: 6),
          Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 11,
              color: Colors.black54,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w900,
              color: AppConstants.deepNavyBlue,
            ),
          ),
        ],
      ),
    );
  }
}

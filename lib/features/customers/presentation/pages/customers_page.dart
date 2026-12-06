import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../../core/constants/app_constants.dart';
import '../../../../core/models/onyx_models.dart';
import '../../../../core/utils/offline_sync_service.dart';

/// نموذج بيانات العميل المرتبط بجدول `customers` و `channels` و `branches`
/// ومتوافق مع حقول جدول `CUSTOMER` في نظام أونكس (`C_CODE`, `C_A_NAME`, `C_MOBILE`, `C_PHONE`, `REP_CODE`, `C_GROUP_CODE`).
class FieldCustomerModel {
  final String id;
  final String storeName;
  final int? branchId;
  final String branchName;
  final String region;
  final String phone;
  final int? channelId;
  final String channel;
  final double latitude;
  final double longitude;
  final bool isActive;
  final String cCode;
  final String cPhone;
  final String repCode;
  final String cGroupCode;

  const FieldCustomerModel({
    required this.id,
    required this.storeName,
    this.branchId,
    required this.branchName,
    required this.region,
    required this.phone,
    this.channelId,
    required this.channel,
    this.latitude = 15.3694,
    this.longitude = 44.1910,
    this.isActive = true,
    this.cCode = '',
    this.cPhone = '',
    this.repCode = '',
    this.cGroupCode = '',
  });

  /// اسم العميل المرجعي (`C_A_NAME`)
  String get cAName => storeName;

  /// رقم الجوال المرجعي (`C_MOBILE`)
  String get cMobile => phone;

  /// رمز العميل المعتمد (`C_CODE`)
  String get effectiveCCode => cCode.trim().isNotEmpty ? cCode.trim() : id;

  /// مجموعة العميل المعتمدة (`C_GROUP_CODE`)
  String get effectiveCGroupCode => cGroupCode.trim().isNotEmpty
      ? cGroupCode.trim()
      : OnyxCustomerGroups.defaultGroupCodeForChannelId(channelId);

  factory FieldCustomerModel.fromJson(
    Map<String, dynamic> json,
    int index, {
    Map<int, String>? branchesById,
    Map<int, String>? channelsById,
  }) {
    final int? parsedBranchId = int.tryParse(json['branch_id']?.toString() ?? '');
    final int? parsedChannelId =
        int.tryParse(json['channel_id']?.toString() ?? '');
    final String resolvedBranchName = (parsedBranchId != null &&
            branchesById != null
            ? branchesById[parsedBranchId]
            : null) ??
        (json['branch_name'] ?? json['branch'] ?? 'فرع صنعاء').toString();
    final String resolvedChannelName = (parsedChannelId != null &&
            channelsById != null
            ? channelsById[parsedChannelId]
            : null) ??
        (json['channel'] ?? json['channel_name'] ?? 'سوبر ماركت').toString();
    final String parsedId = json['id']?.toString() ?? 'CUST-${100 + index}';
    final String parsedGroup = (json['C_GROUP_CODE'] ??
            json['c_group_code'] ??
            OnyxCustomerGroups.defaultGroupCodeForChannelId(parsedChannelId))
        .toString()
        .trim();

    return FieldCustomerModel(
      id: parsedId,
      storeName: (json['customer_name'] ??
              json['C_A_NAME'] ??
              json['c_a_name'] ??
              json['name'] ??
              json['store_name'] ??
              'عميل جلب ${index + 1}')
          .toString(),
      branchId: parsedBranchId,
      branchName: resolvedBranchName,
      region: (json['governorate'] ?? json['region'] ?? json['address'] ?? '')
          .toString(),
      phone: (json['C_MOBILE'] ??
              json['c_mobile'] ??
              json['phone'] ??
              json['mobile'] ??
              '')
          .toString(),
      channelId: parsedChannelId,
      channel: resolvedChannelName,
      latitude: _toDouble(json['latitude'] ?? json['lat'], 15.3694),
      longitude: _toDouble(json['longitude'] ?? json['lng'], 44.1910),
      isActive: json['is_active'] != false,
      cCode: (json['C_CODE'] ?? json['c_code'] ?? '').toString().trim(),
      cPhone: (json['C_PHONE'] ?? json['c_phone'] ?? '').toString().trim(),
      repCode: (json['REP_CODE'] ??
              json['rep_code'] ??
              json['assigned_rep_id'] ??
              '')
          .toString()
          .trim(),
      cGroupCode: parsedGroup,
    );
  }

  Map<String, dynamic> toOnyxJson() {
    return {
      'C_CODE': effectiveCCode,
      'C_A_NAME': cAName,
      'C_MOBILE': cMobile,
      'C_PHONE': cPhone,
      'REP_CODE': repCode,
      'C_GROUP_CODE': effectiveCGroupCode,
    };
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'customer_name': storeName,
      if (branchId != null) 'branch_id': branchId,
      'branch_name': branchName,
      'governorate': region,
      'phone': phone,
      if (channelId != null) 'channel_id': channelId,
      'channel': channel,
      'latitude': latitude,
      'longitude': longitude,
      'is_active': isActive,
      'C_CODE': cCode,
      'C_A_NAME': storeName,
      'C_MOBILE': phone,
      'C_PHONE': cPhone,
      'REP_CODE': repCode,
      'C_GROUP_CODE': effectiveCGroupCode,
    };
  }

  static double _toDouble(dynamic val, double fallback) {
    if (val is num) return val.toDouble();
    if (val is String) return double.tryParse(val) ?? fallback;
    return fallback;
  }
}

/// شاشة دليل العملاء والفروع وقنوات التوزيع (`customers`, `channels`, `branches`)
/// تدعم التخزين المحلي (Offline-First) وطابور المزامنة.
class CustomersPage extends StatefulWidget {
  final String? currentBranchId;

  const CustomersPage({
    super.key,
    this.currentBranchId,
  });

  @override
  State<CustomersPage> createState() => _CustomersPageState();
}

class _CustomersPageState extends State<CustomersPage> {
  final TextEditingController _searchController = TextEditingController();
  final OfflineSyncService _offlineSync = OfflineSyncService.instance;

  List<FieldCustomerModel> _customers = [];
  Map<int, String> _branchesById = Map<int, String>.from(_defaultBranchesById);
  Map<int, String> _channelsById = Map<int, String>.from(_defaultChannelsById);
  String _selectedChannel = 'الكل';
  String _searchQuery = '';
  bool _isLoading = false;

  /// قنوات البيع المعتمدة في جدول `channels` بقاعدة بيانات Supabase
  static const Map<int, String> _defaultChannelsById = {
    1: 'جملة',
    2: 'سوبر ماركت',
    3: 'ميني ماركت',
    4: 'تجزئة',
    5: 'مطاعم',
    6: 'بهارات',
    7: 'عملاء مميزون (VIP)',
  };

  /// الفروع الفعلية المعتمدة في جدول `branches` بقاعدة بيانات Supabase
  static const Map<int, String> _defaultBranchesById = {
    1: 'فرع صنعاء',
    2: 'فرع عدن',
    3: 'فرع تعز',
    4: 'فرع إب',
    5: 'فرع الحديدة',
    6: 'فرع المكلا',
    7: 'فرع ذمار',
  };

  List<String> get _salesChannels => <String>['الكل', ..._channelsById.values];

  int? _resolveBranchId(String? rawBranch) {
    if (rawBranch == null || rawBranch.trim().isEmpty) return null;
    final trimmed = rawBranch.trim();
    final asInt = int.tryParse(trimmed);
    if (asInt != null && _branchesById.containsKey(asInt)) return asInt;
    for (final entry in _branchesById.entries) {
      final keyword = entry.value.replaceAll('فرع ', '').trim();
      if (trimmed == entry.value || trimmed.contains(keyword)) {
        return entry.key;
      }
    }
    if (trimmed.contains('حضرموت')) return 6;
    return null;
  }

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

  @override
  void initState() {
    super.initState();
    _loadCustomers();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _loadCustomers({bool showLoader = true}) async {
    if (showLoader && mounted) {
      setState(() => _isLoading = true);
    }

    // 1. استرجاع العملاء من الذاكرة المحلية (Offline Cache)
    final cachedCustomersJson = _offlineSync.getCachedCustomers();
    if (cachedCustomersJson.isNotEmpty) {
      _customers = List<FieldCustomerModel>.generate(
        cachedCustomersJson.length,
        (i) => FieldCustomerModel.fromJson(
          cachedCustomersJson[i],
          i,
          branchesById: _branchesById,
          channelsById: _channelsById,
        ),
      );
    } else if (_customers.isEmpty) {
      _customers = _defaultCustomers();
      await _persistCustomersLocally();
    }

    // 2. محاولة المزامنة مع Supabase في حال توفر اتصال
    if (AppConstants.isSupabaseConfigured) {
      final supabase = Supabase.instance.client;
      try {
        final branchRows = await supabase
            .from(AppConstants.tableBranches)
            .select('id, branch_name')
            .order('id', ascending: true);
        if (branchRows.isNotEmpty) {
          final loadedBranches = <int, String>{};
          for (final row in branchRows) {
            final bId = int.tryParse(row['id']?.toString() ?? '');
            final bName = row['branch_name']?.toString().trim() ?? '';
            if (bId != null && bName.isNotEmpty) {
              loadedBranches[bId] = bName;
            }
          }
          if (loadedBranches.isNotEmpty) {
            _branchesById = loadedBranches;
          }
        }
      } catch (error) {
        debugPrint('Branches lookup info: $error');
      }

      try {
        final channelRows = await supabase
            .from(AppConstants.tableChannels)
            .select('id, channel_name')
            .order('id', ascending: true);
        if (channelRows.isNotEmpty) {
          final loadedChannels = <int, String>{};
          for (final row in channelRows) {
            final cId = int.tryParse(row['id']?.toString() ?? '');
            final cName = row['channel_name']?.toString().trim() ?? '';
            if (cId != null && cName.isNotEmpty) {
              loadedChannels[cId] = cName;
            }
          }
          if (loadedChannels.isNotEmpty) {
            _channelsById = loadedChannels;
          }
        }
      } catch (error) {
        debugPrint('Channels lookup info: $error');
      }

      try {
        final Map<String, String> localPhonesById = <String, String>{};
        final Map<String, Map<String, dynamic>> onyxMetaByKey =
            _offlineSync.getCustomerOnyxMetadataMap();
        for (final c in _customers) {
          if (c.phone.trim().isNotEmpty) {
            localPhonesById[c.id] = c.phone.trim();
          }
        }
        for (final cached in cachedCustomersJson) {
          final cId = cached['id']?.toString() ?? '';
          final cPhone =
              (cached['phone'] ?? cached['C_MOBILE'] ?? cached['mobile'])
                      ?.toString()
                      .trim() ??
                  '';
          if (cId.isNotEmpty && cPhone.isNotEmpty) {
            localPhonesById.putIfAbsent(cId, () => cPhone);
          }
        }

        final rows = await supabase
            .from(AppConstants.tableCustomers)
            .select(
              'id, customer_name, branch_id, channel_id, governorate, assigned_rep_id, created_at',
            )
            .order('created_at', ascending: false)
            .limit(40);

        if (rows.isNotEmpty) {
          final fetched = <FieldCustomerModel>[];
          for (int i = 0; i < rows.length; i++) {
            final rowMap = Map<String, dynamic>.from(rows[i]);
            final rowId = rowMap['id']?.toString() ?? '';
            final rowName = rowMap['customer_name']?.toString().trim() ?? '';
            final meta = onyxMetaByKey[rowId] ?? onyxMetaByKey[rowName];
            if (meta != null) {
              rowMap.addAll(meta);
            }
            final bool hasExplicitMobileMeta =
                meta != null && meta.containsKey('C_MOBILE');
            if (!hasExplicitMobileMeta &&
                rowId.isNotEmpty &&
                (rowMap['C_MOBILE']?.toString().trim().isEmpty ?? true) &&
                localPhonesById.containsKey(rowId)) {
              rowMap['phone'] = localPhonesById[rowId];
            }
            fetched.add(
              FieldCustomerModel.fromJson(
                rowMap,
                i,
                branchesById: _branchesById,
                channelsById: _channelsById,
              ),
            );
          }
          if (fetched.isNotEmpty) {
            _customers = fetched;
            await _persistCustomersLocally();
          }
        }
      } catch (error) {
        debugPrint('Customers offline cache active: $error');
      }
    }

    if (mounted) {
      setState(() => _isLoading = false);
    }
  }

  Future<void> _persistCustomersLocally() async {
    await _offlineSync.cacheCustomers(
      _customers.map((c) => c.toJson()).toList(),
    );
  }

  /// تبدأ قائمة العملاء فارغة تماماً بدون أي عملاء تجريبيين مسبقين لإتاحة الإضافة اليدوية الحرة
  List<FieldCustomerModel> _defaultCustomers() {
    return <FieldCustomerModel>[];
  }

  List<FieldCustomerModel> get _filteredCustomers {
    return _customers.where((customer) {
      final matchesChannel = _selectedChannel == 'الكل' ||
          customer.channel == _selectedChannel;
      final q = _searchQuery.trim().toLowerCase();
      final matchesSearch = q.isEmpty ||
          customer.storeName.toLowerCase().contains(q) ||
          customer.branchName.toLowerCase().contains(q) ||
          customer.region.toLowerCase().contains(q) ||
          customer.phone.contains(q);
      return matchesChannel && matchesSearch;
    }).toList();
  }

  /// الاتصال السريع بالعميل عبر الهاتف
  Future<void> _callCustomer(FieldCustomerModel customer) async {
    final effectivePhone = customer.phone.trim().isNotEmpty
        ? customer.phone.trim()
        : customer.cPhone.trim();
    if (effectivePhone.isEmpty) {
      if (mounted) {
        _showInfoSnackBar(
          'لا يوجد رقم هاتف مسجل للعميل "${customer.storeName}"',
          icon: Icons.phone_disabled_rounded,
        );
      }
      return;
    }
    final uri = Uri(scheme: 'tel', path: effectivePhone);
    try {
      final launched = await launchUrl(uri);
      if (!launched && mounted) {
        _showInfoSnackBar(
          'جاري الاتصال بـ ${customer.storeName} على الرقم: $effectivePhone',
          icon: Icons.phone_in_talk_rounded,
        );
      }
    } catch (_) {
      if (mounted) {
        _showInfoSnackBar(
          'رقم الاتصال بـ "${customer.storeName}": $effectivePhone',
          icon: Icons.phone_in_talk_rounded,
        );
      }
    }
  }

  /// فتح الموقع الجغرافي للعميل على الخرائط (Google Maps)
  Future<void> _openCustomerLocation(FieldCustomerModel customer) async {
    final mapUrl = Uri.parse(
      'https://www.google.com/maps/search/?api=1&query=${customer.latitude},${customer.longitude}',
    );
    try {
      final launched = await launchUrl(
        mapUrl,
        mode: LaunchMode.externalApplication,
      );
      if (!launched && mounted) {
        _showInfoSnackBar(
          'الموقع الجغرافي لـ "${customer.storeName}": ${customer.region}',
          icon: Icons.map_rounded,
        );
      }
    } catch (_) {
      if (mounted) {
        _showInfoSnackBar(
          'الموقع الجغرافي لـ "${customer.storeName}": ${customer.region}',
          icon: Icons.map_rounded,
        );
      }
    }
  }

  /// تأكيد وحذف العميل من جدول `customers` والكاش المحلي والقائمة الحالية
  Future<void> _confirmAndDeleteCustomer(FieldCustomerModel customer) async {
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        return Directionality(
          textDirection: TextDirection.rtl,
          child: AlertDialog(
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(20),
            ),
            title: const Row(
              children: [
                Icon(Icons.warning_amber_rounded, color: Colors.red),
                SizedBox(width: 8),
                Text(
                  'تأكيد حذف العميل',
                  style: TextStyle(fontWeight: FontWeight.w800, fontSize: 17),
                ),
              ],
            ),
            content: Text(
              'هل أنت متأكد من حذف العميل "${customer.storeName}"؟ لا يمكن التراجع عن هذا الإجراء.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: const Text('إلغاء'),
              ),
              FilledButton(
                onPressed: () => Navigator.of(dialogContext).pop(true),
                style: FilledButton.styleFrom(
                  backgroundColor: Colors.red.shade700,
                ),
                child: const Text('تأكيد الحذف'),
              ),
            ],
          ),
        );
      },
    );

    if (confirmed != true) return;

    try {
      if (AppConstants.isSupabaseConfigured) {
        final int? dbId = int.tryParse(customer.id);
        if (dbId != null) {
          await Supabase.instance.client
              .from(AppConstants.tableCustomers)
              .delete()
              .eq('id', dbId);
        } else if (!customer.id.startsWith('CUST-')) {
          await Supabase.instance.client
              .from(AppConstants.tableCustomers)
              .delete()
              .eq('id', customer.id);
        }
      }

      if (mounted) {
        setState(() {
          _customers = _customers
              .where((c) => c.id != customer.id)
              .toList();
        });
      }
      await _persistCustomersLocally();

      if (mounted) {
        _showInfoSnackBar(
          'تم حذف العميل "${customer.storeName}" بنجاح',
          icon: Icons.delete_sweep_rounded,
        );
      }
    } catch (error) {
      debugPrint('Delete customer error: $error');
      if (mounted) {
        _showInfoSnackBar(
          'فشل حذف العميل: ${_friendlyErrorMessage(error)}',
          icon: Icons.error_outline_rounded,
          isError: true,
        );
      }
    }
  }

  void _showInfoSnackBar(
    String message, {
    required IconData icon,
    bool isError = false,
  }) {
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

  /// فتح نموذج إضافة أو تعديل عميل ميداني مع الحفظ المباشر في `customers` ومواءمة حقول أونكس (`CUSTOMER`)
  Future<void> _openAddCustomerSheet({
    FieldCustomerModel? existingCustomer,
  }) async {
    final bool isEditing = existingCustomer != null;
    final formKey = GlobalKey<FormState>();
    final nameCtrl = TextEditingController(
      text: existingCustomer?.storeName ?? '',
    );
    final regionCtrl = TextEditingController(
      text: existingCustomer?.region ?? '',
    );
    final phoneCtrl = TextEditingController(
      text: existingCustomer?.phone ?? '',
    );
    final cPhoneCtrl = TextEditingController(
      text: existingCustomer?.cPhone ?? '',
    );
    final cCodeCtrl = TextEditingController(
      text: existingCustomer?.cCode ?? '',
    );
    final repCodeCtrl = TextEditingController(
      text: existingCustomer?.repCode ?? '',
    );
    int? selectedBranchId = existingCustomer?.branchId ??
        _resolveBranchId(existingCustomer?.branchName) ??
        _resolveBranchId(widget.currentBranchId) ??
        (_branchesById.isNotEmpty ? _branchesById.keys.first : 1);
    int? selectedChannelId = existingCustomer?.channelId ??
        (_channelsById.containsKey(2)
            ? 2
            : (_channelsById.isNotEmpty ? _channelsById.keys.first : 2));
    String selectedGroupCode = existingCustomer != null &&
            existingCustomer.effectiveCGroupCode.isNotEmpty
        ? existingCustomer.effectiveCGroupCode
        : OnyxCustomerGroups.defaultGroupCodeForChannelId(selectedChannelId);
    bool groupManuallyEdited = isEditing;
    bool isSaving = false;
    String? saveError;

    final Map<String, String> groupOptions = <String, String>{
      ...OnyxCustomerGroups.defaultGroupsByCode,
      if (selectedGroupCode.isNotEmpty &&
          !OnyxCustomerGroups.defaultGroupsByCode.containsKey(selectedGroupCode))
        selectedGroupCode: selectedGroupCode,
    };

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
            final bool canSaveCustomer = nameCtrl.text.trim().isNotEmpty &&
                selectedBranchId != null &&
                !isSaving;

            Future<void> saveNewCustomer() async {
              if (!canSaveCustomer) return;
              if (!formKey.currentState!.validate()) return;

              setSheetState(() {
                isSaving = true;
                saveError = null;
              });

              try {
                final storeName = nameCtrl.text.trim();
                final region = regionCtrl.text.trim();
                final phone = phoneCtrl.text.trim();
                final cPhone = cPhoneCtrl.text.trim();
                final cCode = cCodeCtrl.text.trim();
                final repCode = repCodeCtrl.text.trim();
                final groupCode = selectedGroupCode.trim();
                final branchId = selectedBranchId!;
                final channelId = selectedChannelId ?? 2;
                final branchName = _branchesById[branchId] ??
                    _defaultBranchesById[branchId] ??
                    'فرع صنعاء';
                final channelName = _channelsById[channelId] ??
                    _defaultChannelsById[channelId] ??
                    'سوبر ماركت';

                String? validRepUuid;
                if (AppConstants.isSupabaseConfigured) {
                  try {
                    final authUserId =
                        Supabase.instance.client.auth.currentUser?.id;
                    if (_isValidUuid(authUserId)) {
                      validRepUuid = authUserId;
                    }
                  } catch (_) {}
                }

                final dbPayload = <String, dynamic>{
                  'customer_name': storeName,
                  'branch_id': branchId,
                  'channel_id': channelId,
                  if (region.isNotEmpty) 'governorate': region,
                  if (validRepUuid != null) 'assigned_rep_id': validRepUuid,
                };

                Map<String, dynamic>? syncedRow;
                if (AppConstants.isSupabaseConfigured) {
                  if (isEditing) {
                    final int? existingDbId = int.tryParse(existingCustomer.id);
                    if (existingDbId != null) {
                      syncedRow = await Supabase.instance.client
                          .from(AppConstants.tableCustomers)
                          .update(dbPayload)
                          .eq('id', existingDbId)
                          .select(
                            'id, customer_name, branch_id, channel_id, governorate, assigned_rep_id, created_at',
                          )
                          .maybeSingle();
                    }
                  } else {
                    syncedRow = await Supabase.instance.client
                        .from(AppConstants.tableCustomers)
                        .insert(dbPayload)
                        .select(
                          'id, customer_name, branch_id, channel_id, governorate, assigned_rep_id, created_at',
                        )
                        .maybeSingle();
                  }
                }

                final String effectiveId = syncedRow?['id']?.toString() ??
                    existingCustomer?.id ??
                    'CUST-${DateTime.now().millisecondsSinceEpoch}';
                final String effectiveRepCode =
                    repCode.isNotEmpty ? repCode : (validRepUuid ?? '');
                final Map<String, dynamic> onyxMeta = <String, dynamic>{
                  'C_CODE': cCode.isNotEmpty ? cCode : effectiveId,
                  'C_A_NAME': storeName,
                  'C_MOBILE': phone,
                  'C_PHONE': cPhone,
                  'REP_CODE': effectiveRepCode,
                  'C_GROUP_CODE': groupCode,
                  'phone': phone,
                };

                await _offlineSync.saveCustomerOnyxMetadata(
                  effectiveId,
                  onyxMeta,
                );
                await _offlineSync.saveCustomerOnyxMetadata(
                  storeName,
                  onyxMeta,
                );

                final savedCustomer = syncedRow != null
                    ? FieldCustomerModel.fromJson(
                        <String, dynamic>{
                          ...syncedRow,
                          ...onyxMeta,
                        },
                        0,
                        branchesById: _branchesById,
                        channelsById: _channelsById,
                      )
                    : FieldCustomerModel(
                        id: effectiveId,
                        storeName: storeName,
                        branchId: branchId,
                        branchName: branchName,
                        region: region,
                        phone: phone,
                        channelId: channelId,
                        channel: channelName,
                        cCode: cCode,
                        cPhone: cPhone,
                        repCode: effectiveRepCode,
                        cGroupCode: groupCode,
                      );

                if (mounted) {
                  setState(() {
                    _customers = <FieldCustomerModel>[
                      savedCustomer,
                      ..._customers.where((c) => c.id != savedCustomer.id),
                    ];
                  });
                }

                await _persistCustomersLocally();
                await _loadCustomers(showLoader: false);

                if (sheetContext.mounted) {
                  Navigator.of(sheetContext).pop();
                }

                if (mounted) {
                  _showInfoSnackBar(
                    isEditing
                        ? 'تم تحديث بيانات العميل "$storeName" ومجموعته ($groupCode) بنجاح'
                        : 'تم حفظ واعتماد بيانات العميل "$storeName" بنجاح',
                    icon: isEditing
                        ? Icons.edit_note_rounded
                        : Icons.person_add_alt_1_rounded,
                  );
                }
              } catch (error) {
                debugPrint('Save customer error: $error');
                final friendly = _friendlyErrorMessage(error);
                if (sheetContext.mounted) {
                  setSheetState(() {
                    saveError = 'تعذر حفظ بيانات العميل: $friendly';
                  });
                }
                if (mounted) {
                  _showInfoSnackBar(
                    'فشل حفظ بيانات العميل: $friendly',
                    icon: Icons.error_outline_rounded,
                    isError: true,
                  );
                }
              } finally {
                if (sheetContext.mounted) {
                  setSheetState(() => isSaving = false);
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
                child: Form(
                  key: formKey,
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
                              color: colorScheme.outlineVariant,
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                        ),
                        const SizedBox(height: 16),
                        Row(
                          children: [
                            CircleAvatar(
                              backgroundColor: AppConstants.softRoyalGold,
                              foregroundColor: AppConstants.deepNavyBlue,
                              child: Icon(
                                isEditing
                                    ? Icons.edit_note_rounded
                                    : Icons.person_add_alt_1_rounded,
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    isEditing
                                        ? 'تعديل بيانات العميل ومجموعته'
                                        : 'إضافة عميل / منفذ بيع جديد',
                                    style: const TextStyle(
                                      fontSize: 17,
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                                  const Text(
                                    'ربط العميل بجدول العملاء (customers) والفرع ومجموعة العملاء (C_GROUP_CODE)',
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
                        const SizedBox(height: 18),
                        TextFormField(
                          controller: nameCtrl,
                          onChanged: (_) => setSheetState(() {}),
                          decoration: InputDecoration(
                            labelText: 'اسم المحل / المنشأة التجارية (C_A_NAME)',
                            hintText: 'مثال: سوبرماركت الجند الحديث',
                            prefixIcon: const Icon(Icons.storefront_rounded),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(16),
                            ),
                          ),
                          validator: (v) => (v == null || v.trim().isEmpty)
                              ? 'يرجى إدخال اسم المحل أو العميل'
                              : null,
                        ),
                        const SizedBox(height: 14),
                        DropdownButtonFormField<int>(
                          value: selectedBranchId,
                          isExpanded: true,
                          decoration: InputDecoration(
                            labelText: 'الفرع التابع (branches)',
                            prefixIcon: const Icon(
                              Icons.store_mall_directory_outlined,
                            ),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(16),
                            ),
                          ),
                          items: _branchesById.entries.map((entry) {
                            return DropdownMenuItem<int>(
                              value: entry.key,
                              child: Text(entry.value),
                            );
                          }).toList(),
                          validator: (v) =>
                              v == null ? 'يرجى اختيار الفرع' : null,
                          onChanged: (val) {
                            setSheetState(() => selectedBranchId = val);
                          },
                        ),
                        const SizedBox(height: 14),
                        TextFormField(
                          controller: regionCtrl,
                          decoration: InputDecoration(
                            labelText: 'المنطقة / الشارع والعنوان الميداني',
                            hintText: 'مثال: صنعاء - شارع حدة',
                            prefixIcon: const Icon(Icons.location_on_outlined),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(16),
                            ),
                          ),
                        ),
                        const SizedBox(height: 14),
                        TextFormField(
                          controller: phoneCtrl,
                          keyboardType: TextInputType.phone,
                          inputFormatters: [
                            FilteringTextInputFormatter.digitsOnly,
                          ],
                          textDirection: TextDirection.ltr,
                          textAlign: TextAlign.right,
                          decoration: InputDecoration(
                            labelText: 'رقم الجوال للتواصل (C_MOBILE)',
                            hintText: '77XXXXXXX',
                            prefixIcon: const Icon(Icons.phone_iphone_rounded),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(16),
                            ),
                          ),
                        ),
                        const SizedBox(height: 14),
                        TextFormField(
                          controller: cPhoneCtrl,
                          keyboardType: TextInputType.phone,
                          inputFormatters: [
                            FilteringTextInputFormatter.digitsOnly,
                          ],
                          textDirection: TextDirection.ltr,
                          textAlign: TextAlign.right,
                          decoration: InputDecoration(
                            labelText: 'رقم الهاتف الثابت / الإضافي (C_PHONE - اختياري)',
                            hintText: '01XXXXXX',
                            prefixIcon: const Icon(Icons.call_outlined),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(16),
                            ),
                          ),
                        ),
                        const SizedBox(height: 14),
                        DropdownButtonFormField<int>(
                          value: selectedChannelId,
                          isExpanded: true,
                          decoration: InputDecoration(
                            labelText: 'قناة التوزيع والبيع (channels)',
                            prefixIcon: const Icon(Icons.hub_outlined),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(16),
                            ),
                          ),
                          items: _channelsById.entries.map((entry) {
                            return DropdownMenuItem<int>(
                              value: entry.key,
                              child: Text(entry.value),
                            );
                          }).toList(),
                          onChanged: (val) {
                            if (val != null) {
                              setSheetState(() {
                                selectedChannelId = val;
                                if (!groupManuallyEdited) {
                                  selectedGroupCode = OnyxCustomerGroups
                                      .defaultGroupCodeForChannelId(val);
                                }
                              });
                            }
                          },
                        ),
                        const SizedBox(height: 14),
                        DropdownButtonFormField<String>(
                          value: selectedGroupCode,
                          isExpanded: true,
                          decoration: InputDecoration(
                            labelText: 'مجموعة العملاء (C_GROUP_CODE)',
                            prefixIcon: const Icon(Icons.group_work_outlined),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(16),
                            ),
                          ),
                          items: groupOptions.entries.map((entry) {
                            return DropdownMenuItem<String>(
                              value: entry.key,
                              child: Text('${entry.key} • ${entry.value}'),
                            );
                          }).toList(),
                          onChanged: (val) {
                            if (val != null) {
                              setSheetState(() {
                                selectedGroupCode = val;
                                groupManuallyEdited = true;
                              });
                            }
                          },
                        ),
                        const SizedBox(height: 14),
                        Row(
                          children: [
                            Expanded(
                              child: TextFormField(
                                controller: cCodeCtrl,
                                textDirection: TextDirection.ltr,
                                textAlign: TextAlign.right,
                                decoration: InputDecoration(
                                  labelText: 'رمز العميل (C_CODE)',
                                  hintText: 'اختياري',
                                  prefixIcon: const Icon(Icons.qr_code_rounded),
                                  border: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(16),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: TextFormField(
                                controller: repCodeCtrl,
                                textDirection: TextDirection.ltr,
                                textAlign: TextAlign.right,
                                decoration: InputDecoration(
                                  labelText: 'رمز المندوب (REP_CODE)',
                                  hintText: 'اختياري',
                                  prefixIcon: const Icon(Icons.badge_outlined),
                                  border: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(16),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                        if (saveError != null) ...[
                          const SizedBox(height: 14),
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
                                    saveError!,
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
                        const SizedBox(height: 22),
                        SizedBox(
                          height: 54,
                          child: FilledButton.icon(
                            onPressed: canSaveCustomer ? saveNewCustomer : null,
                            style: FilledButton.styleFrom(
                              backgroundColor: AppConstants.deepNavyBlue,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(16),
                              ),
                            ),
                            icon: isSaving
                                ? const SizedBox(
                                    width: 20,
                                    height: 20,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: Colors.white,
                                    ),
                                  )
                                : const Icon(
                                    Icons.save_rounded,
                                    color: AppConstants.royalGold,
                                  ),
                            label: const Text(
                              'حفظ واعتماد بيانات العميل',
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
    final filtered = _filteredCustomers;

    return Scaffold(
      backgroundColor: AppConstants.cleanLightGrey,
      appBar: AppBar(
        title: const Text(
          'دليل العملاء والفروع وقنوات البيع',
          style: TextStyle(fontWeight: FontWeight.w800, fontSize: 18),
        ),
        backgroundColor: AppConstants.deepNavyBlue,
        foregroundColor: Colors.white,
        actions: [
          IconButton(
            tooltip: 'تحديث العملاء',
            onPressed: _loadCustomers,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        heroTag: 'customers_fab',
        onPressed: _openAddCustomerSheet,
        backgroundColor: AppConstants.royalGold,
        foregroundColor: AppConstants.deepNavyBlue,
        icon: const Icon(Icons.person_add_alt_1_rounded),
        label: const Text(
          'إضافة عميل',
          style: TextStyle(fontWeight: FontWeight.w900),
        ),
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : Column(
              children: [
                // شريط البحث
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
                  child: TextField(
                    controller: _searchController,
                    onChanged: (val) => setState(() => _searchQuery = val),
                    decoration: InputDecoration(
                      hintText: 'ابحث باسم المحل، الفرع، المنطقة، أو الجوال...',
                      prefixIcon: const Icon(Icons.search_rounded),
                      suffixIcon: _searchQuery.isNotEmpty
                          ? IconButton(
                              onPressed: () {
                                _searchController.clear();
                                setState(() => _searchQuery = '');
                              },
                              icon: const Icon(Icons.clear_rounded),
                            )
                          : null,
                      filled: true,
                      fillColor: Colors.white,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 12,
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(16),
                        borderSide: BorderSide(
                          color: colorScheme.outlineVariant,
                        ),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(16),
                        borderSide: BorderSide(
                          color: colorScheme.outlineVariant,
                        ),
                      ),
                    ),
                  ),
                ),

                // شريط فلترة قنوات البيع (channels)
                SizedBox(
                  height: 42,
                  child: ListView.separated(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    scrollDirection: Axis.horizontal,
                    itemCount: _salesChannels.length,
                    separatorBuilder: (_, __) => const SizedBox(width: 8),
                    itemBuilder: (context, index) {
                      final channel = _salesChannels[index];
                      final isSelected = _selectedChannel == channel;
                      return ChoiceChip(
                        label: Text(channel),
                        selected: isSelected,
                        selectedColor: AppConstants.softRoyalGold,
                        side: BorderSide(
                          color: isSelected
                              ? AppConstants.royalGold
                              : colorScheme.outlineVariant,
                        ),
                        labelStyle: TextStyle(
                          color: AppConstants.deepNavyBlue,
                          fontWeight:
                              isSelected ? FontWeight.bold : FontWeight.normal,
                        ),
                        onSelected: (_) {
                          setState(() => _selectedChannel = channel);
                        },
                      );
                    },
                  ),
                ),
                const SizedBox(height: 8),

                // قائمة العملاء
                Expanded(
                  child: filtered.isEmpty
                      ? const Center(
                          child: Text('لا يوجد عملاء مطابقون لمعايير البحث.'),
                        )
                      : ListView.builder(
                          padding: const EdgeInsets.fromLTRB(16, 4, 16, 90),
                          itemCount: filtered.length,
                          itemBuilder: (context, index) {
                            final customer = filtered[index];
                            return Card(
                              elevation: 0,
                              margin: const EdgeInsets.only(bottom: 12),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(20),
                                side: BorderSide(
                                  color: colorScheme.outlineVariant,
                                ),
                              ),
                              child: Padding(
                                padding: const EdgeInsets.all(16),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        const CircleAvatar(
                                          radius: 22,
                                          backgroundColor:
                                              AppConstants.deepNavyBlue,
                                          foregroundColor:
                                              AppConstants.royalGold,
                                          child: Icon(
                                            Icons.storefront_rounded,
                                          ),
                                        ),
                                        const SizedBox(width: 12),
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Text(
                                                customer.storeName,
                                                style: const TextStyle(
                                                  fontWeight: FontWeight.w800,
                                                  fontSize: 16,
                                                  color:
                                                      AppConstants.deepNavyBlue,
                                                ),
                                              ),
                                              const SizedBox(height: 4),
                                              Wrap(
                                                spacing: 6,
                                                runSpacing: 4,
                                                children: [
                                                  Container(
                                                    padding: const EdgeInsets
                                                        .symmetric(
                                                      horizontal: 8,
                                                      vertical: 2,
                                                    ),
                                                    decoration: BoxDecoration(
                                                      color: AppConstants
                                                          .softRoyalGold,
                                                      borderRadius:
                                                          BorderRadius.circular(
                                                        8,
                                                      ),
                                                      border: Border.all(
                                                        color: AppConstants
                                                            .royalGold,
                                                      ),
                                                    ),
                                                    child: Text(
                                                      customer.channel,
                                                      style: const TextStyle(
                                                        fontSize: 11,
                                                        fontWeight:
                                                            FontWeight.bold,
                                                        color: AppConstants
                                                            .deepNavyBlue,
                                                      ),
                                                    ),
                                                  ),
                                                  Container(
                                                    padding: const EdgeInsets
                                                        .symmetric(
                                                      horizontal: 8,
                                                      vertical: 2,
                                                    ),
                                                    decoration: BoxDecoration(
                                                      color: AppConstants
                                                          .cleanLightGrey,
                                                      borderRadius:
                                                          BorderRadius.circular(
                                                        8,
                                                      ),
                                                    ),
                                                    child: Text(
                                                      customer.branchName,
                                                      style: const TextStyle(
                                                        fontSize: 11,
                                                        fontWeight:
                                                            FontWeight.w600,
                                                        color: Colors.black87,
                                                      ),
                                                    ),
                                                  ),
                                                  Container(
                                                    padding: const EdgeInsets
                                                        .symmetric(
                                                      horizontal: 8,
                                                      vertical: 2,
                                                    ),
                                                    decoration: BoxDecoration(
                                                      color: AppConstants
                                                          .cleanLightGrey,
                                                      borderRadius:
                                                          BorderRadius.circular(
                                                        8,
                                                      ),
                                                    ),
                                                    child: Text(
                                                      customer
                                                          .effectiveCGroupCode,
                                                      textDirection:
                                                          TextDirection.ltr,
                                                      style: const TextStyle(
                                                        fontSize: 11,
                                                        fontWeight:
                                                            FontWeight.bold,
                                                        color: AppConstants
                                                            .deepNavyBlue,
                                                      ),
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            ],
                                          ),
                                        ),
                                        IconButton(
                                          tooltip: 'تعديل بيانات العميل',
                                          onPressed: () =>
                                              _openAddCustomerSheet(
                                            existingCustomer: customer,
                                          ),
                                          icon: const Icon(
                                            Icons.edit_outlined,
                                            color: AppConstants.deepNavyBlue,
                                          ),
                                        ),
                                        IconButton(
                                          tooltip: 'حذف العميل',
                                          onPressed: () =>
                                              _confirmAndDeleteCustomer(
                                            customer,
                                          ),
                                          icon: Icon(
                                            Icons.delete_outline_rounded,
                                            color: Colors.red.shade700,
                                          ),
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 12),
                                    Row(
                                      children: [
                                        Icon(
                                          Icons.location_on_outlined,
                                          size: 16,
                                          color: colorScheme.onSurfaceVariant,
                                        ),
                                        const SizedBox(width: 6),
                                        Expanded(
                                          child: Text(
                                            customer.region.isEmpty
                                                ? 'غير محدد'
                                                : customer.region,
                                            style: TextStyle(
                                              fontSize: 13,
                                              color:
                                                  colorScheme.onSurfaceVariant,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 6),
                                    Row(
                                      children: [
                                        Icon(
                                          Icons.phone_outlined,
                                          size: 16,
                                          color: colorScheme.onSurfaceVariant,
                                        ),
                                        const SizedBox(width: 6),
                                        Builder(
                                          builder: (context) {
                                            final displayPhone = customer.phone
                                                    .trim()
                                                    .isNotEmpty
                                                ? customer.phone.trim()
                                                : customer.cPhone.trim();
                                            final bool hasPhone =
                                                displayPhone.isNotEmpty;
                                            return Text(
                                              hasPhone
                                                  ? displayPhone
                                                  : 'غير مسجل',
                                              textDirection: hasPhone
                                                  ? TextDirection.ltr
                                                  : TextDirection.rtl,
                                              style: TextStyle(
                                                fontSize: 13.5,
                                                fontWeight: FontWeight.bold,
                                                color: hasPhone
                                                    ? null
                                                    : Colors.black54,
                                              ),
                                            );
                                          },
                                        ),
                                      ],
                                    ),
                                    const Divider(height: 22),
                                    Row(
                                      children: [
                                        Expanded(
                                          child: FilledButton.tonalIcon(
                                            onPressed: () =>
                                                _callCustomer(customer),
                                            style: FilledButton.styleFrom(
                                              backgroundColor:
                                                  AppConstants.softRoyalGold,
                                              foregroundColor:
                                                  AppConstants.deepNavyBlue,
                                              shape: RoundedRectangleBorder(
                                                borderRadius:
                                                    BorderRadius.circular(14),
                                              ),
                                            ),
                                            icon: const Icon(
                                              Icons.call_rounded,
                                              size: 18,
                                            ),
                                            label: const Text(
                                              'اتصال سريع',
                                              style: TextStyle(
                                                fontWeight: FontWeight.bold,
                                              ),
                                            ),
                                          ),
                                        ),
                                        const SizedBox(width: 10),
                                        Expanded(
                                          child: OutlinedButton.icon(
                                            onPressed: () =>
                                                _openCustomerLocation(customer),
                                            style: OutlinedButton.styleFrom(
                                              foregroundColor:
                                                  AppConstants.deepNavyBlue,
                                              shape: RoundedRectangleBorder(
                                                borderRadius:
                                                    BorderRadius.circular(14),
                                              ),
                                            ),
                                            icon: const Icon(
                                              Icons.location_searching_rounded,
                                              size: 18,
                                            ),
                                            label: const Text(
                                              'الموقع الجغرافي',
                                              style: TextStyle(
                                                fontWeight: FontWeight.bold,
                                              ),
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

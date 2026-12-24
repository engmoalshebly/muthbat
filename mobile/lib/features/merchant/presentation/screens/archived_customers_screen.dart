import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../app/router/app_routes.dart';
import '../../../../app/theme/app_colors.dart';
import '../../../../app/theme/app_scale.dart';
import '../../../../app/theme/app_typography.dart';
import '../../../../core/sync/sync_engine.dart';
import '../../../../shared/widgets/customer_balance_row.dart';
import '../../../../shared/widgets/top_notice.dart';
import '../../data/models/business_customer_model.dart';
import '../controllers/merchant_controller.dart';
import '../widgets/customer_sync_notice.dart';

/// Customers taken off the active list, with what each still owes and a way
/// back.
class ArchivedCustomersScreen extends ConsumerStatefulWidget {
  const ArchivedCustomersScreen({super.key});

  static Future<void> open(BuildContext context) => Navigator.of(context).push(
    MaterialPageRoute<void>(builder: (_) => const ArchivedCustomersScreen()),
  );

  @override
  ConsumerState<ArchivedCustomersScreen> createState() =>
      _ArchivedCustomersScreenState();
}

class _ArchivedCustomersScreenState
    extends ConsumerState<ArchivedCustomersScreen> {
  List<BusinessCustomerModel>? _customers;
  bool _failed = false;
  String? _restoring;
  StreamSubscription<SyncProgress>? _syncSubscription;

  @override
  void initState() {
    super.initState();
    _load();
    _syncSubscription = SyncEngine.instance.progressStream.listen((progress) {
      if (progress.state != SyncState.syncing || progress.dataChanged) _load();
    });
  }

  @override
  void dispose() {
    _syncSubscription?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final customers = await ref
          .read(merchantRepositoryProvider)
          .getCustomers(
            ref.read(merchantControllerProvider).businessId,
            archived: true,
          );
      if (!mounted) return;
      setState(() {
        _customers = customers;
        _failed = false;
      });
    } catch (error) {
      debugPrint('[ArchivedCustomersScreen] Load failed: $error');
      if (mounted) setState(() => _failed = true);
    }
  }

  Future<void> _restore(BusinessCustomerModel customer) async {
    setState(() => _restoring = customer.id);
    final ok = await ref
        .read(merchantControllerProvider.notifier)
        .restoreCustomer(customer.id);
    if (!mounted) return;
    setState(() => _restoring = null);
    TopNotice.of(context).showSnackBar(
      SnackBar(
        content: Text(
          ok
              ? 'عاد «${customer.localDisplayName}» إلى قائمة العملاء'
              : ref.read(merchantControllerProvider).lastError ??
                    'تعذرت استعادة العميل',
        ),
        backgroundColor: ok ? AppColors.success : AppColors.error,
      ),
    );
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(merchantControllerProvider);
    final customers = _customers;
    return Scaffold(
      backgroundColor: AppColors.backgroundLight,
      appBar: AppBar(title: const Text('العملاء المؤرشفون')),
      body: customers == null
          ? Center(
              child: _failed
                  ? TextButton(
                      onPressed: _load,
                      child: const Text(
                        'تعذر تحميل القائمة. اضغط لإعادة المحاولة',
                      ),
                    )
                  : const CircularProgressIndicator(),
            )
          : customers.isEmpty
          ? Center(
              child: Text(
                'لا يوجد عملاء مؤرشفون',
                style: AppTypography.bodyMedium(),
              ),
            )
          : ListView.builder(
              padding: const EdgeInsets.all(AppSpace.lg),
              itemCount: customers.length + 1,
              itemBuilder: (context, index) {
                if (index == 0) {
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Text(
                      'أرصدة هؤلاء العملاء لا تدخل في إجماليات الرئيسية '
                      'وأرصدة التقارير حتى تستعيدهم.',
                      style: AppTypography.caption(),
                    ),
                  );
                }
                final customer = customers[index - 1];
                return Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: CustomerBalanceRow(
                    name: customer.localDisplayName,
                    phone: customer.phone,
                    balances: customer.currencyBalances.isEmpty
                        ? {state.currencyCode: customer.currentBalance}
                        : customer.currencyBalances,
                    onTap: () async {
                      await Navigator.pushNamed(
                        context,
                        AppRoutes.customerLedger,
                        arguments: customer,
                      );
                      if (mounted) await _load();
                    },
                    footer: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        CustomerSyncNotice(customer: customer, compact: true),
                        // Only the owner may archive or restore a customer.
                        if (state.isBusinessOwner)
                          TextButton.icon(
                            style: TextButton.styleFrom(
                              padding: EdgeInsets.zero,
                            ),
                            onPressed: _restoring == null
                                ? () => _restore(customer)
                                : null,
                            icon: const Icon(
                              Icons.unarchive_outlined,
                              size: 18,
                            ),
                            label: const Text('استعادة'),
                          ),
                      ],
                    ),
                  ),
                );
              },
            ),
    );
  }
}

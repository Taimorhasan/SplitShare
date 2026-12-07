import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../controllers/payment_request_controller.dart';
import '../../../core/ui.dart';

/// Two-sided settle up, as the user sees it:
/// - money someone says they sent me → **Confirm** / **Not received**;
/// - money I said I sent → "Waiting for … to confirm" with **Withdraw**.
///
/// Shows nothing when there's nothing pending. [withUid] limits it to one
/// person (friend page).
class PaymentRequestsPanel extends StatelessWidget {
  final String? withUid;
  final EdgeInsetsGeometry padding;

  const PaymentRequestsPanel({
    super.key,
    this.withUid,
    this.padding = const EdgeInsets.fromLTRB(
        AppSpacing.page, AppSpacing.lg, AppSpacing.page, 0),
  });

  @override
  Widget build(BuildContext context) {
    final ctrl = PaymentRequestController.to;
    return Obx(() {
      final incoming = ctrl.incoming
          .where((r) => withUid == null || r.fromUid == withUid)
          .toList();
      final outgoing = ctrl.outgoing
          .where((r) => withUid == null || r.toUid == withUid)
          .toList();
      ctrl.busy.length;
      if (incoming.isEmpty && outgoing.isEmpty) return const SizedBox.shrink();
      return Padding(
        padding: padding,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final r in incoming) ...[
              _IncomingCard(request: r, busy: ctrl.busy.contains(r.id)),
              const SizedBox(height: AppSpacing.md),
            ],
            if (outgoing.isNotEmpty)
              AppCard(
                padding: EdgeInsets.zero,
                child: Column(
                  children: [
                    for (var i = 0; i < outgoing.length; i++) ...[
                      if (i > 0) const Divider(height: 1),
                      _OutgoingRow(request: outgoing[i]),
                    ],
                  ],
                ),
              ),
          ],
        ),
      );
    });
  }
}

class _IncomingCard extends StatelessWidget {
  final PaymentRequest request;
  final bool busy;
  const _IncomingCard({required this.request, required this.busy});

  Future<void> _approve() async {
    try {
      await PaymentRequestController.to.approve(request);
      AppToast.success(
        '${Fmt.firstName(request.fromName)} will see you confirmed it.',
        title: 'Payment confirmed',
      );
    } catch (e) {
      AppToast.error(e is PaymentRequestException ? e.message : AppToast.friendly(e));
    }
  }

  Future<void> _decline() async {
    final first = Fmt.firstName(request.fromName);
    final ok = await AppDialogs.confirm(
      title: "Didn't get it?",
      message: "Nothing will be recorded and $first will be told you haven't "
          'received ${request.money} yet.',
      confirmLabel: 'Not received',
      destructive: true,
    );
    if (!ok) return;
    try {
      await PaymentRequestController.to.decline(request);
      AppToast.info('$first has been told.');
    } catch (e) {
      AppToast.error(AppToast.friendly(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final first = Fmt.firstName(request.fromName);
    final settleAll = request.kind == PaymentRequestKind.settleAll;
    return Semantics(
      container: true,
      label: '$first says they paid you ${request.money}, ${request.where}.',
      child: Container(
        padding: const EdgeInsets.all(AppSpacing.lg),
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(AppRadius.lg),
          border: Border.all(color: AppColors.accent, width: 1.6),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                AppAvatar(name: request.fromName, radius: 20),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        settleAll
                            ? '$first says you\'re all settled'
                            : '$first says they paid you',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          color: AppColors.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        [
                          request.where,
                          if (request.createdAt != null)
                            Fmt.relative(request.createdAt),
                        ].join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 12.5, color: AppColors.textSecondary),
                      ),
                    ],
                  ),
                ),
                if (!settleAll || request.amount > 0)
                  Text(
                    Fmt.money(request.amount, currencyCode: request.currencyCode),
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w800,
                      color: AppColors.positive,
                    ),
                  ),
              ],
            ),
            if (request.note.isNotEmpty) ...[
              const SizedBox(height: 10),
              Text(
                '"${request.note}"',
                style: TextStyle(
                  fontSize: 13.5,
                  fontStyle: FontStyle.italic,
                  color: AppColors.textSecondary,
                ),
              ),
            ],
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: AppButton.outline(
                    label: 'Not received',
                    height: 44,
                    onPressed: busy ? null : _decline,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: AppButton(
                    label: 'Confirm',
                    icon: Icons.check_rounded,
                    height: 44,
                    loading: busy,
                    onPressed: busy ? null : _approve,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _OutgoingRow extends StatelessWidget {
  final PaymentRequest request;
  const _OutgoingRow({required this.request});

  Future<void> _withdraw() async {
    final ok = await AppDialogs.confirm(
      title: 'Withdraw this request?',
      message: '${Fmt.firstName(request.toName)} won\'t be asked to confirm '
          '${request.money} any more.',
      confirmLabel: 'Withdraw',
    );
    if (!ok) return;
    try {
      await PaymentRequestController.to.cancel(request);
    } catch (e) {
      AppToast.error(AppToast.friendly(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final first = Fmt.firstName(request.toName);
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 12, 6, 12),
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: AppColors.warningLight,
              shape: BoxShape.circle,
            ),
            child: Icon(Icons.hourglass_top_rounded,
                size: 18, color: AppColors.warning),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Waiting for $first to confirm',
                  style: TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w700,
                    color: AppColors.textPrimary,
                  ),
                ),
                Text(
                  '${request.money} · ${request.where}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12.5, color: AppColors.textSecondary),
                ),
              ],
            ),
          ),
          TextButton(onPressed: _withdraw, child: const Text('Withdraw')),
        ],
      ),
    );
  }
}

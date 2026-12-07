import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:get/get.dart';

import '../core/formatters.dart';
import 'expense_controller.dart';
import 'notification_controller.dart';
import 'profile_controller.dart';
import 'trip_controller.dart';

/// What a payment request settles.
enum PaymentRequestKind {
  /// A payment between two friends (shared expenses).
  friend,

  /// "Settle everything" between two friends (all open shared expenses).
  settleAll,

  /// A pay-back inside one group.
  group,
}

enum PaymentRequestStatus { pending, approved, declined, cancelled }

/// "I paid you" — waiting for the person who received the money to confirm.
///
/// Firestore: `paymentRequests/{id}` {fromUid, fromName, toUid, toName,
/// participants[2], kind, amount, currencyCode, note, status, createdAt,
/// decidedAt?, tripId?, tripTitle?, fromPersonId?, toPersonId?, cents?}.
class PaymentRequest {
  final String id;
  final String fromUid;
  final String fromName;
  final String toUid;
  final String toName;
  final PaymentRequestKind kind;
  final double amount;
  final String currencyCode;
  final String note;
  final PaymentRequestStatus status;
  final DateTime? createdAt;
  final String? tripId;
  final String? tripTitle;
  final String? fromPersonId;
  final String? toPersonId;
  final int? cents;

  PaymentRequest({
    required this.id,
    required this.fromUid,
    required this.fromName,
    required this.toUid,
    required this.toName,
    required this.kind,
    required this.amount,
    required this.currencyCode,
    required this.note,
    required this.status,
    this.createdAt,
    this.tripId,
    this.tripTitle,
    this.fromPersonId,
    this.toPersonId,
    this.cents,
  });

  factory PaymentRequest.fromDoc(String id, Map<String, dynamic> d) {
    T pick<T extends Enum>(List<T> values, Object? raw, T fallback) =>
        values.firstWhereOrNull((v) => v.name == raw) ?? fallback;
    return PaymentRequest(
      id: id,
      fromUid: (d['fromUid'] ?? '').toString(),
      fromName: (d['fromName'] ?? 'Someone').toString(),
      toUid: (d['toUid'] ?? '').toString(),
      toName: (d['toName'] ?? 'Someone').toString(),
      kind: pick(PaymentRequestKind.values, d['kind'], PaymentRequestKind.friend),
      amount: (d['amount'] as num?)?.toDouble() ?? 0,
      currencyCode: (d['currencyCode'] ?? 'PKR').toString(),
      note: (d['note'] ?? '').toString(),
      status: pick(PaymentRequestStatus.values, d['status'], PaymentRequestStatus.pending),
      createdAt: Fmt.toDate(d['createdAt']),
      tripId: d['tripId'] as String?,
      tripTitle: d['tripTitle'] as String?,
      fromPersonId: d['fromPersonId'] as String?,
      toPersonId: d['toPersonId'] as String?,
      cents: (d['cents'] as num?)?.toInt(),
    );
  }

  String get money => kind == PaymentRequestKind.settleAll && amount <= 0
      ? 'everything'
      : Fmt.money(amount, currencyCode: currencyCode);

  /// Short "where" line: the group's name, or "Shared expenses".
  String get where => switch (kind) {
        PaymentRequestKind.group => tripTitle ?? 'Group',
        PaymentRequestKind.settleAll => 'All shared expenses',
        PaymentRequestKind.friend => 'Shared expenses',
      };
}

class PaymentRequestException implements Exception {
  final String message;
  PaymentRequestException(this.message);
  @override
  String toString() => message;
}

/// Two-sided settle up.
///
/// The rule: **whoever receives the money is trusted; whoever sends it needs
/// the receiver's OK.**
/// - The payer taps "I paid" → a pending request; nothing changes in the
///   balances until the receiver confirms it.
/// - The receiver taps "They paid me" → recorded at once, and the payer is
///   told the receiver settled it from their side.
/// - People without the app can't confirm, so their payments are recorded
///   directly (see the callers).
class PaymentRequestController extends GetxController {
  static PaymentRequestController get to => Get.find();

  final _fs = FirebaseFirestore.instance;
  CollectionReference<Map<String, dynamic>> get _col =>
      _fs.collection('paymentRequests');

  /// Requests waiting for *me* to confirm money I received.
  final incoming = <PaymentRequest>[].obs;

  /// Requests *I* sent that are still waiting.
  final outgoing = <PaymentRequest>[].obs;

  final busy = <String>{}.obs;

  StreamSubscription? _inSub;
  StreamSubscription? _outSub;
  StreamSubscription<User?>? _authSub;

  String? get _uid => FirebaseAuth.instance.currentUser?.uid;

  @override
  void onInit() {
    super.onInit();
    _authSub = FirebaseAuth.instance.authStateChanges().listen((_) => listen());
  }

  @override
  void onClose() {
    _inSub?.cancel();
    _outSub?.cancel();
    _authSub?.cancel();
    super.onClose();
  }

  /// (Re)starts the two live queries for the signed-in user.
  void listen() {
    _inSub?.cancel();
    _outSub?.cancel();
    incoming.clear();
    outgoing.clear();
    final uid = _uid;
    if (uid == null) return;
    List<PaymentRequest> parse(QuerySnapshot<Map<String, dynamic>> s) => s.docs
        .map((d) => PaymentRequest.fromDoc(d.id, d.data()))
        .toList()
      ..sort((a, b) => (b.createdAt ?? DateTime.now())
          .compareTo(a.createdAt ?? DateTime.now()));
    _inSub = _col
        .where('toUid', isEqualTo: uid)
        .where('status', isEqualTo: 'pending')
        .snapshots()
        .listen((s) => incoming.assignAll(parse(s)),
            onError: (e) => debugPrint('incoming requests: $e'));
    _outSub = _col
        .where('fromUid', isEqualTo: uid)
        .where('status', isEqualTo: 'pending')
        .snapshots()
        .listen((s) => outgoing.assignAll(parse(s)),
            onError: (e) => debugPrint('outgoing requests: $e'));
  }

  String _myName() {
    final p = Get.isRegistered<ProfileController>() ? ProfileController.to : null;
    final n = p?.name.value.trim() ?? '';
    return n.isEmpty ? 'Someone' : n;
  }

  // ---------------------------------------------------------------------------
  // Lookups for the UI
  // ---------------------------------------------------------------------------

  /// My pending request for this group pay-back, if any.
  PaymentRequest? pendingFor(String tripId, String fromId, String toId) =>
      outgoing.firstWhereOrNull((r) =>
          r.kind == PaymentRequestKind.group &&
          r.tripId == tripId &&
          r.fromPersonId == fromId &&
          r.toPersonId == toId);

  /// Pending requests between me and [otherUid], both directions.
  List<PaymentRequest> pendingWith(String otherUid) => [
        ...incoming.where((r) => r.fromUid == otherUid),
        ...outgoing.where((r) => r.toUid == otherUid),
      ];

  // ---------------------------------------------------------------------------
  // Sending (payer side)
  // ---------------------------------------------------------------------------

  Future<void> _create(Map<String, dynamic> data) async {
    final uid = _uid;
    if (uid == null) throw PaymentRequestException('Please sign in again.');
    final toUid = data['toUid'] as String;
    if (toUid.isEmpty || toUid == uid) {
      throw PaymentRequestException("That person can't confirm payments.");
    }
    await _col.add({
      ...data,
      'fromUid': uid,
      'fromName': _myName(),
      'participants': [uid, toUid],
      'status': 'pending',
      'createdAt': FieldValue.serverTimestamp(),
    }).timeout(const Duration(seconds: 20));
    final money = data['kind'] == 'settleAll'
        ? 'everything between you'
        : Fmt.money((data['amount'] as num).toDouble(),
            currencyCode: data['currencyCode'] as String);
    unawaited(NotificationController.createNotification(
      targetUid: toUid,
      title: 'Did you get this payment?',
      message: '${_myName()} says they paid you $money. '
          'Open SplitShare to confirm.',
      type: 'payment_request',
      iconName: 'payment',
      iconColor: 0xFFE39B17,
      data: {'fromUid': uid},
    ));
  }

  /// "I paid [friendName] [amount]" for shared expenses.
  Future<void> requestFriendPayment({
    required String friendUid,
    required String friendName,
    required double amount,
    required String currencyCode,
    String note = '',
  }) {
    if (amount <= 0) {
      throw PaymentRequestException('Enter an amount above zero.');
    }
    return _create({
      'kind': PaymentRequestKind.friend.name,
      'toUid': friendUid,
      'toName': friendName,
      'amount': double.parse(amount.toStringAsFixed(2)),
      'currencyCode': currencyCode,
      'note': note.trim(),
    });
  }

  /// "I settled everything with [friendName]" for shared expenses.
  Future<void> requestSettleAll({
    required String friendUid,
    required String friendName,
    required double amount,
    required String currencyCode,
  }) =>
      _create({
        'kind': PaymentRequestKind.settleAll.name,
        'toUid': friendUid,
        'toName': friendName,
        'amount': double.parse(amount.toStringAsFixed(2)),
        'currencyCode': currencyCode,
        'note': '',
      });

  /// A group pay-back that the receiver (an app user) must confirm.
  Future<void> requestGroupPayment(Trip trip, TripTransfer t) {
    final to = trip.person(t.toId);
    if (to?.uid == null) {
      throw PaymentRequestException("${trip.nameOf(t.toId)} isn't on SplitShare.");
    }
    if (pendingFor(trip.id, t.fromId, t.toId) != null) {
      throw PaymentRequestException(
          'Already waiting for ${Fmt.firstName(to!.name)} to confirm this.');
    }
    return _create({
      'kind': PaymentRequestKind.group.name,
      'toUid': to!.uid,
      'toName': to.name,
      'amount': t.cents / 100,
      'cents': t.cents,
      'currencyCode': trip.currencyCode,
      'note': '',
      'tripId': trip.id,
      'tripTitle': trip.title,
      'fromPersonId': t.fromId,
      'toPersonId': t.toId,
    });
  }

  /// Withdraws one of my pending requests.
  Future<void> cancel(PaymentRequest r) async {
    await _col.doc(r.id).update({
      'status': 'cancelled',
      'decidedAt': FieldValue.serverTimestamp(),
    });
  }

  // ---------------------------------------------------------------------------
  // Deciding (receiver side)
  // ---------------------------------------------------------------------------

  /// The receiver confirms the money arrived: the payment is recorded and the
  /// payer is told.
  Future<void> approve(PaymentRequest r) async {
    if (busy.contains(r.id)) return;
    busy.add(r.id);
    try {
      // Claim it first so a double tap (or two phones) can't record twice.
      await _col.doc(r.id).update({
        'status': 'approved',
        'decidedAt': FieldValue.serverTimestamp(),
      });
      try {
        await _record(r);
      } catch (e) {
        // Put it back so it can be tried again.
        await _col.doc(r.id).update({'status': 'pending'});
        rethrow;
      }
      unawaited(NotificationController.createNotification(
        targetUid: r.fromUid,
        title: 'Payment confirmed',
        message: '${_myName()} confirmed your payment of ${r.money}'
            '${r.kind == PaymentRequestKind.group ? ' in ${r.where}' : ''}.',
        type: 'payment',
        iconName: 'check_circle',
        iconColor: 0xFF3C6B22,
        data: {'fromUid': _uid},
      ));
    } finally {
      busy.remove(r.id);
    }
  }

  /// The receiver says the money didn't arrive; nothing is recorded.
  Future<void> decline(PaymentRequest r) async {
    if (busy.contains(r.id)) return;
    busy.add(r.id);
    try {
      await _col.doc(r.id).update({
        'status': 'declined',
        'decidedAt': FieldValue.serverTimestamp(),
      });
      unawaited(NotificationController.createNotification(
        targetUid: r.fromUid,
        title: 'Payment not received',
        message: "${_myName()} hasn't received your payment of ${r.money} yet"
            '${r.kind == PaymentRequestKind.group ? ' in ${r.where}' : ''}. '
            'Check with them and send it again.',
        type: 'payment',
        iconName: 'warning_amber_rounded',
        iconColor: 0xFFB3263E,
        data: {'fromUid': _uid},
      ));
    } finally {
      busy.remove(r.id);
    }
  }

  Future<void> _record(PaymentRequest r) async {
    switch (r.kind) {
      case PaymentRequestKind.friend:
        // Recorded by me (the receiver) as "they paid me"; this also tells
        // the payer it was confirmed.
        await ExpenseController.to.recordPayment(
          friendUid: r.fromUid,
          friendName: r.fromName,
          amount: r.amount,
          currencyCode: r.currencyCode,
          iPaid: false,
          note: r.note,
        );
      case PaymentRequestKind.settleAll:
        await ExpenseController.to.settleUpWithFriend(r.fromUid);
      case PaymentRequestKind.group:
        final tripId = r.tripId;
        final from = r.fromPersonId;
        final to = r.toPersonId;
        final cents = r.cents ?? (r.amount * 100).round();
        if (tripId == null || from == null || to == null || cents <= 0) {
          throw PaymentRequestException('This request is missing details.');
        }
        await TripController.to.markTransferPaid(
            tripId, TripTransfer(from, to, cents));
    }
  }

  // ---------------------------------------------------------------------------
  // Receiver records directly ("they paid me") — group helper
  // ---------------------------------------------------------------------------

  /// Records a group pay-back and, when the payer has the app, tells them
  /// the receiver settled it from their side.
  Future<void> recordGroupReceived(Trip trip, TripTransfer t) async {
    await TripController.to.markTransferPaid(trip.id, t);
    final payerUid = trip.person(t.fromId)?.uid;
    if (payerUid != null && payerUid != _uid) {
      unawaited(NotificationController.createNotification(
        targetUid: payerUid,
        title: 'Settled up',
        message: '${_myName()} marked your payment of '
            '${Fmt.money(t.cents / 100, currencyCode: trip.currencyCode)} '
            'in ${trip.title} as received.',
        type: 'payment',
        iconName: 'check_circle',
        iconColor: 0xFF3C6B22,
        data: {'fromUid': _uid},
      ));
    }
  }
}

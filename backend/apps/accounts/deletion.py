def get_account_deletion_obligations(user):
    """Return current booking and financial blockers before an account is closed."""
    from apps.bookings.models import Booking, BookingAssignment
    from apps.payments.models import Payment, PaymentRefund
    from apps.workers.models import WorkerProfile
    from apps.wallet.models import Wallet

    active_statuses = (
        Booking.Status.PENDING,
        Booking.Status.CONFIRMED,
        Booking.Status.ASSIGNED,
        Booking.Status.IN_PROGRESS,
        Booking.Status.DISPUTED,
    )
    active_booking_ids = set(
        user.bookings.filter(status__in=active_statuses).values_list("id", flat=True)
    )

    try:
        worker_profile = user.worker_profile
    except WorkerProfile.DoesNotExist:
        worker_profile = None
    if worker_profile is not None:
        active_booking_ids.update(
            BookingAssignment.objects.filter(
                worker=worker_profile,
                booking__status__in=active_statuses,
            ).values_list("booking_id", flat=True)
        )

    # Query afresh: request.user may carry a cached reverse OneToOne wallet
    # instance whose balance predates a payment/refund update in this request.
    wallet = Wallet.objects.filter(user_id=user.pk).first()
    has_financial_obligations = bool(
        wallet and (
            wallet.balance > 0
            or wallet.pending_balance > 0
            or wallet.reservations.filter(status="reserved").exists()
        )
    )
    has_financial_obligations = has_financial_obligations or Payment.objects.filter(
        customer=user,
        status=Payment.Status.PENDING,
    ).exists() or PaymentRefund.objects.filter(
        payment__customer=user,
        status__in=(PaymentRefund.Status.PROCESSING, PaymentRefund.Status.PENDING),
    ).exists()

    if worker_profile is not None:
        from apps.finance.services import get_worker_cod_remittance_due, get_worker_recovery_due
        from apps.workers.models import (
            WorkerEarning, WorkerRewardWallet, WorkerRewardWithdrawal, WorkerWithdrawalRequest,
        )

        has_financial_obligations = has_financial_obligations or (
            WorkerEarning.objects.filter(worker=worker_profile, status__in=(
                WorkerEarning.Status.PENDING, WorkerEarning.Status.ON_HOLD,
                WorkerEarning.Status.RESERVED, WorkerEarning.Status.AVAILABLE,
            )).exists()
            or WorkerWithdrawalRequest.objects.filter(
                worker=worker_profile, status=WorkerWithdrawalRequest.Status.PENDING,
            ).exists()
            or WorkerRewardWallet.objects.filter(worker=worker_profile, balance__gt=0).exists()
            or WorkerRewardWithdrawal.objects.filter(worker=worker_profile, status__in=(
                WorkerRewardWithdrawal.Status.PENDING, WorkerRewardWithdrawal.Status.APPROVED,
            )).exists()
            or get_worker_cod_remittance_due(worker_id=worker_profile.pk) > 0
            or get_worker_recovery_due(worker_id=worker_profile.pk) > 0
        )

    from apps.bookings.models import RecurringWashPlan, RecurringWashVisit
    prepaid = RecurringWashPlan.objects.filter(customer=user)
    has_financial_obligations = has_financial_obligations or prepaid.filter(
        status=RecurringWashPlan.Status.PAID_PENDING_SETUP,
    ).exists() or prepaid.filter(
        status=RecurringWashPlan.Status.ACTIVE,
        visits__status__in=(RecurringWashVisit.Status.PENDING_SETUP,
                            RecurringWashVisit.Status.BOOKED, RecurringWashVisit.Status.IN_PROGRESS),
    ).exists()

    return {
        "has_active_bookings": bool(active_booking_ids),
        "active_booking_count": len(active_booking_ids),
        "has_financial_obligations": has_financial_obligations,
    }

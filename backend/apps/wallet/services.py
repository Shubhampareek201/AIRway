from decimal import Decimal, InvalidOperation

from django.db import transaction
from django.utils import timezone

from apps.payments.models import Payment

from .models import Wallet, WalletReservation, WalletTransaction


CENT = Decimal("0.01")


def wallet_amount_for_stage(stage, amount):
    """Only the final balance can consume wallet funds. Refund credits are independent."""
    try:
        raw = Decimal(str(amount))
        if not raw.is_finite() or not 0 <= raw <= Decimal("99999999.99") or raw.quantize(CENT) != raw:
            raise ValueError("Wallet amount must be non-negative with at most two decimal places.")
    except (InvalidOperation, TypeError) as exc:
        raise ValueError("Provide a valid wallet amount.") from exc
    if raw and stage != Payment.Stage.BALANCE:
        raise ValueError("AIRway wallet can only be used for the final balance. Pay this stage online.")
    return raw.quantize(CENT)


def _validate_wallet_payment(payment, amount):
    if not payment.order_id or payment.extra_work_id or payment.stage != Payment.Stage.BALANCE:
        raise ValueError("Only a final order or appointment balance can use the wallet.")
    if payment.wallet_amount != amount or amount <= 0:
        raise ValueError("The wallet amount no longer matches the balance payment.")


def reserve_wallet_amount(payment, amount):
    """Hold wallet funds for a balance payment exactly once."""
    amount = wallet_amount_for_stage(payment.stage, amount)
    if amount == 0:
        return None

    with transaction.atomic():
        locked_payment = payment.__class__.objects.select_for_update().get(pk=payment.pk)
        _validate_wallet_payment(locked_payment, amount)
        existing = WalletReservation.objects.select_for_update().filter(
            payment=locked_payment,
            status=WalletReservation.Status.RESERVED,
        ).order_by("-created_at").first()
        if existing:
            if existing.amount != amount:
                raise ValueError("A different wallet amount is already reserved for this order.")
            return existing

        latest = WalletReservation.objects.filter(payment=locked_payment).order_by("-created_at").first()
        if latest and latest.status == WalletReservation.Status.CAPTURED:
            raise ValueError("Wallet funds for this payment have already been captured.")
        if latest and latest.status == WalletReservation.Status.RESERVED:
            raise ValueError("An active wallet reservation already exists.")

        wallet, _ = Wallet.objects.get_or_create(user=locked_payment.customer)
        wallet = Wallet.objects.select_for_update().get(pk=wallet.pk)
        if amount > wallet.balance:
            raise ValueError("Insufficient wallet balance.")

        wallet.balance -= amount
        wallet.pending_balance += amount
        wallet.save(update_fields=["balance", "pending_balance", "updated_at"])

        WalletTransaction.objects.create(
            wallet=wallet,
            type=WalletTransaction.Type.DEBIT,
            amount=amount,
            description=f"Wallet amount reserved for AIRway order #{locked_payment.order_id}",
            status=WalletTransaction.Status.PENDING,
            reference_id=f"payment:{locked_payment.pk}",
        )
        reservation = WalletReservation.objects.create(
            wallet=wallet,
            payment=locked_payment,
            amount=amount,
            status=WalletReservation.Status.RESERVED,
        )
        return reservation


def capture_wallet_reservation(payment, razorpay_payment_id=""):
    """Finalize a held wallet debit after the order payment succeeds."""
    with transaction.atomic():
        payment = Payment.objects.select_for_update().get(pk=payment.pk)
        _validate_wallet_payment(payment, payment.wallet_amount)
        reservation = WalletReservation.objects.select_for_update().filter(
            payment=payment,
            status=WalletReservation.Status.RESERVED,
        ).order_by("-created_at").first()
        if reservation is not None and reservation.amount != payment.wallet_amount:
            raise ValueError("The held amount does not match the balance payment.")
        if reservation is None:
            latest = WalletReservation.objects.select_for_update().filter(
                payment=payment
            ).order_by("-created_at").first()
            if latest is None or latest.status == WalletReservation.Status.CAPTURED:
                return latest
            if latest.status == WalletReservation.Status.RELEASED:
                if latest.amount != payment.wallet_amount:
                    raise ValueError("The released amount does not match the balance payment.")
                wallet = Wallet.objects.select_for_update().get(pk=latest.wallet_id)
                if wallet.balance < latest.amount:
                    raise ValueError(
                        "Wallet funds were released and are no longer available; payment must be reconciled."
                    )
                wallet.balance -= latest.amount
                wallet.pending_balance += latest.amount
                wallet.save(update_fields=["balance", "pending_balance", "updated_at"])
                WalletTransaction.objects.create(
                    wallet=wallet,
                    type=WalletTransaction.Type.DEBIT,
                    amount=latest.amount,
                    description=f"Wallet amount re-reserved for late capture of AIRway order #{payment.order_id}",
                    status=WalletTransaction.Status.PENDING,
                    reference_id=f"payment:{payment.pk}",
                )
                reservation = WalletReservation.objects.create(
                    wallet=wallet,
                    payment=payment,
                    amount=latest.amount,
                    status=WalletReservation.Status.RESERVED,
                )

        wallet = Wallet.objects.select_for_update().get(pk=reservation.wallet_id)
        if wallet.pending_balance < reservation.amount:
            raise ValueError("Wallet pending balance is inconsistent with its reservation.")
        wallet.pending_balance -= reservation.amount
        wallet.save(update_fields=["pending_balance", "updated_at"])

        WalletTransaction.objects.filter(
            wallet=wallet,
            reference_id=f"payment:{payment.pk}",
            type=WalletTransaction.Type.DEBIT,
            status=WalletTransaction.Status.PENDING,
        ).update(
            status=WalletTransaction.Status.COMPLETED,
            razorpay_payment_id=razorpay_payment_id,
        )
        reservation.status = WalletReservation.Status.CAPTURED
        reservation.captured_at = timezone.now()
        reservation.save(update_fields=["status", "captured_at", "updated_at"])
        return reservation


def release_wallet_reservation(payment, reason="Payment attempt expired"):
    """Release held funds once when the parent-order payment is abandoned."""
    with transaction.atomic():
        reservation = WalletReservation.objects.select_for_update().filter(
            payment=payment,
            status=WalletReservation.Status.RESERVED,
        ).order_by("-created_at").first()
        if reservation is None:
            return WalletReservation.objects.filter(payment=payment).order_by("-created_at").first()

        wallet = Wallet.objects.select_for_update().get(pk=reservation.wallet_id)
        wallet.balance += reservation.amount
        if wallet.pending_balance < reservation.amount:
            raise ValueError("Wallet pending balance is inconsistent with its reservation.")
        wallet.pending_balance -= reservation.amount
        wallet.save(update_fields=["balance", "pending_balance", "updated_at"])

        WalletTransaction.objects.filter(
            wallet=wallet,
            reference_id=f"payment:{payment.pk}",
            type=WalletTransaction.Type.DEBIT,
            status=WalletTransaction.Status.PENDING,
        ).update(
            status=WalletTransaction.Status.FAILED,
            description=reason[:255],
        )
        reservation.status = WalletReservation.Status.RELEASED
        reservation.released_at = timezone.now()
        reservation.save(update_fields=["status", "released_at", "updated_at"])
        return reservation

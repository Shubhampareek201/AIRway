import hashlib
import hmac
import logging
from decimal import Decimal

import razorpay
from django.conf import settings
from django.db import transaction
from django.db.models import Sum
from django.utils import timezone
from rest_framework import status, permissions, viewsets
from rest_framework.views import APIView
from rest_framework.response import Response

from .models import Wallet, WalletTransaction
from .serializers import WalletSerializer, WalletTransactionSerializer, parse_amount

logger = logging.getLogger(__name__)
razorpay_client = razorpay.Client(auth=(settings.RAZORPAY_KEY_ID, settings.RAZORPAY_KEY_SECRET))


def get_or_create_wallet(user):
    wallet, _ = Wallet.objects.get_or_create(user=user)
    return wallet


class IsAdminUser(permissions.BasePermission):
    """Require an active staff account with explicit wallet posting access."""

    def has_permission(self, request, view):
        user = request.user
        return bool(user and user.is_authenticated and user.is_active and user.is_staff
                    and user.has_perm("wallet.add_wallettransaction"))


def _audit_wallet_post(actor, entry, before, after):
    from django.contrib.admin.models import ADDITION, LogEntry
    from django.contrib.contenttypes.models import ContentType

    LogEntry.objects.create(
        user=actor, content_type=ContentType.objects.get_for_model(entry),
        object_id=str(entry.pk), object_repr=f"Wallet transaction {entry.pk}",
        action_flag=ADDITION,
        change_message=(
            f"Wallet {entry.wallet_id} · {entry.type} {entry.amount} · balance {before} → {after} · "
            f"reference {entry.reference_id} · {entry.description}"
        ),
    )


def complete_top_up_transaction(
    transaction_id,
    razorpay_payment_id=None,
    user=None,
    razorpay_order_id=None,
):
    """
    Atomically credit a pending top-up once. Customer-initiated completion is
    scoped to the authenticated wallet owner and the server-stored Razorpay
    order ID. Webhooks may omit user because their signature is verified first.
    """
    with transaction.atomic():
        queryset = WalletTransaction.objects.select_for_update().filter(
            id=transaction_id,
            type=WalletTransaction.Type.CREDIT,
            status=WalletTransaction.Status.PENDING,
        )
        if user is not None:
            queryset = queryset.filter(wallet__user=user)
        if razorpay_order_id:
            queryset = queryset.filter(reference_id=razorpay_order_id)

        wallet_tx = queryset.first()
        if wallet_tx is None:
            return None

        wallet = Wallet.objects.select_for_update().get(pk=wallet_tx.wallet_id)
        wallet_tx.status = WalletTransaction.Status.COMPLETED
        wallet_tx.description = "Wallet top-up"
        if razorpay_payment_id:
            wallet_tx.razorpay_payment_id = razorpay_payment_id
        wallet_tx.save(update_fields=[
            "status", "description", "razorpay_payment_id", "updated_at"
        ])

        wallet.balance += wallet_tx.amount
        wallet.save(update_fields=["balance", "updated_at"])
        return wallet_tx


class WalletViewSet(viewsets.ViewSet):
    permission_classes = [permissions.IsAuthenticated]

    def get_queryset(self):
        return Wallet.objects.filter(user=self.request.user)

    def list(self, request):
        wallet, _ = Wallet.objects.get_or_create(user=request.user)
        serializer = WalletSerializer(wallet, context={"request": request})
        return Response(serializer.data)

    def retrieve(self, request, pk=None):
        try:
            wallet = Wallet.objects.get(pk=pk, user=request.user)
        except Wallet.DoesNotExist:
            return Response(
                {"detail": "Wallet not found."},
                status=status.HTTP_404_NOT_FOUND,
            )
        serializer = WalletSerializer(wallet, context={"request": request})
        return Response(serializer.data)


class WalletTransactionViewSet(viewsets.ViewSet):
    permission_classes = [permissions.IsAuthenticated]

    def list(self, request):
        wallet, _ = Wallet.objects.get_or_create(user=request.user)
        qs = wallet.transactions.all().order_by("-created_at")
        serializer = WalletTransactionSerializer(qs, many=True)
        return Response(serializer.data)


class WalletBalanceView(APIView):
    permission_classes = [permissions.IsAuthenticated]

    def get(self, request):
        wallet, _ = Wallet.objects.get_or_create(user=request.user)
        serializer = WalletSerializer(wallet, context={"request": request})
        return Response(serializer.data)


class WalletTransactionsView(APIView):
    permission_classes = [permissions.IsAuthenticated]

    def get(self, request):
        wallet, _ = Wallet.objects.get_or_create(user=request.user)
        qs = wallet.transactions.all().order_by("-created_at")
        serializer = WalletTransactionSerializer(qs, many=True)
        return Response(serializer.data)


class WalletTopUpView(APIView):
    permission_classes = [permissions.IsAuthenticated]

    def post(self, request):
        amount = parse_amount(request.data.get("amount"))
        if amount is None or not amount.is_finite() or not 0 < amount <= Decimal("9999999999.99"):
            return Response(
                {"detail": "A valid amount greater than zero is required."},
                status=status.HTTP_400_BAD_REQUEST,
            )

        normalized_amount = amount.quantize(Decimal("0.01"))
        if normalized_amount != amount:
            return Response(
                {"detail": "Amount can have at most two decimal places."},
                status=status.HTTP_400_BAD_REQUEST,
            )

        amount_paise = int(normalized_amount * 100)
        resume_id = request.data.get("resume_transaction_id")
        if resume_id is not None:
            if not str(resume_id).isdecimal() or len(str(resume_id)) > 18:
                return Response({"detail": "Invalid top-up reference."}, status=status.HTTP_400_BAD_REQUEST)
            pending = WalletTransaction.objects.filter(
                pk=resume_id, wallet__user=request.user, type=WalletTransaction.Type.CREDIT,
                status=WalletTransaction.Status.PENDING, amount=normalized_amount,
                reference_id__startswith="order_",
            ).first()
            if pending is None:
                return Response({"detail": "Refresh your wallet to see the latest status."},
                                status=status.HTTP_409_CONFLICT)
            return Response({
                **WalletTransactionSerializer(pending).data,
                "order_id": pending.reference_id, "amount_paise": amount_paise,
                "currency": "INR", "key_id": settings.RAZORPAY_KEY_ID,
            })
        try:
            razorpay_order = razorpay_client.order.create(data={
                "amount": amount_paise,
                "currency": "INR",
                "receipt": f"wallet_{request.user.id}_{timezone.now().strftime('%Y%m%d%H%M%S%f')}",
                "notes": {"customer_id": str(request.user.id), "purpose": "wallet_top_up"},
            })
        except Exception:
            logger.exception("Razorpay wallet top-up order creation failed for user %s", request.user.id)
            return Response(
                {"detail": "Unable to start wallet top-up. Please try again."},
                status=status.HTTP_502_BAD_GATEWAY,
            )

        wallet, _ = Wallet.objects.get_or_create(user=request.user)
        transaction_obj = WalletTransaction.objects.create(
            wallet=wallet,
            type=WalletTransaction.Type.CREDIT,
            amount=normalized_amount,
            description="Wallet top-up (awaiting Razorpay confirmation)",
            status=WalletTransaction.Status.PENDING,
            reference_id=razorpay_order["id"],
        )
        return Response({
            **WalletTransactionSerializer(transaction_obj).data,
            "order_id": razorpay_order["id"],
            # Keep amount in rupees to match WalletTransactionSerializer;
            # expose the gateway's smallest currency unit separately for checkout.
            "amount_paise": amount_paise,
            "currency": "INR",
            "key_id": settings.RAZORPAY_KEY_ID,
        }, status=status.HTTP_201_CREATED)


class WalletTopUpConfirmView(APIView):
    """Verify Razorpay checkout signature before crediting the customer's wallet."""
    permission_classes = [permissions.IsAuthenticated]

    def post(self, request, transaction_id):
        razorpay_order_id = request.data.get("razorpay_order_id")
        razorpay_payment_id = request.data.get("razorpay_payment_id")
        razorpay_signature = request.data.get("razorpay_signature")
        if not all(isinstance(field, str) and field for field in (
            razorpay_order_id, razorpay_payment_id, razorpay_signature,
        )):
            return Response(
                {"detail": "razorpay_order_id, razorpay_payment_id and razorpay_signature are required."},
                status=status.HTTP_400_BAD_REQUEST,
            )

        wallet_tx = WalletTransaction.objects.filter(
            id=transaction_id,
            wallet__user=request.user,
            type=WalletTransaction.Type.CREDIT,
            reference_id=razorpay_order_id,
        ).first()
        if wallet_tx is None:
            return Response(
                {"detail": "Top-up not found for this account and Razorpay order."},
                status=status.HTTP_404_NOT_FOUND,
            )

        message = f"{razorpay_order_id}|{razorpay_payment_id}"
        expected_signature = hmac.new(
            settings.RAZORPAY_KEY_SECRET.encode(),
            message.encode(),
            hashlib.sha256,
        ).hexdigest()
        if not hmac.compare_digest(expected_signature, razorpay_signature):
            return Response(
                {"detail": "Wallet top-up payment signature verification failed."},
                status=status.HTTP_400_BAD_REQUEST,
            )

        # The capture webhook can arrive before the checkout callback. Treat
        # the matching already-completed transaction as a successful retry.
        if wallet_tx.status == WalletTransaction.Status.COMPLETED:
            # A completed CREDIT without a Razorpay payment ID is an internal
            # credit/refund transaction, not a top-up that can be confirmed.
            if not wallet_tx.razorpay_payment_id:
                return Response(
                    {"detail": "Top-up not found."},
                    status=status.HTTP_404_NOT_FOUND,
                )
            if wallet_tx.razorpay_payment_id == razorpay_payment_id:
                # Safe retry: webhook may have settled the same payment first,
                # or the checkout callback may have been retried.
                return Response(WalletTransactionSerializer(wallet_tx).data)
            return Response(
                {"detail": "Top-up was already completed with a different payment reference."},
                status=status.HTTP_409_CONFLICT,
            )
        if wallet_tx.status != WalletTransaction.Status.PENDING:
            return Response(
                {"detail": "Top-up is no longer pending."},
                status=status.HTTP_409_CONFLICT,
            )

        # A signed checkout can return at authorization. Only a matching capture
        # or a verified payment.captured webhook may make the credit spendable.
        try:
            captured = razorpay_client.payment.fetch(razorpay_payment_id)
        except Exception:
            logger.exception("Could not verify wallet top-up %s", transaction_id)
            return Response({"detail": "Top-up verification is pending. Refresh your wallet before retrying."},
                            status=status.HTTP_502_BAD_GATEWAY)
        if (
            not isinstance(captured, dict) or captured.get("id") != razorpay_payment_id
            or captured.get("order_id") != wallet_tx.reference_id
            or captured.get("currency") != "INR"
            or captured.get("amount") != int(wallet_tx.amount * 100)
            or captured.get("amount_refunded", 0) != 0
        ):
            return Response({"detail": "Top-up details do not match this wallet entry."},
                            status=status.HTTP_409_CONFLICT)
        if captured.get("status") != "captured":
            return Response({"detail": "Top-up is awaiting capture. Check wallet history before paying again."},
                            status=status.HTTP_409_CONFLICT)

        transaction_obj = complete_top_up_transaction(
            transaction_id,
            razorpay_payment_id=razorpay_payment_id,
            user=request.user,
            razorpay_order_id=razorpay_order_id,
        )
        if transaction_obj is None:
            latest = WalletTransaction.objects.filter(
                pk=transaction_id,
                wallet__user=request.user,
                reference_id=razorpay_order_id,
                type=WalletTransaction.Type.CREDIT,
                status=WalletTransaction.Status.COMPLETED,
                razorpay_payment_id=razorpay_payment_id,
            ).first()
            if latest is not None:
                return Response(WalletTransactionSerializer(latest).data)
            return Response(
                {"detail": "Top-up is already completed or no longer available."},
                status=status.HTTP_409_CONFLICT,
            )
        return Response(WalletTransactionSerializer(transaction_obj).data)


class WalletRefundView(APIView):
    """Admin-reviewed refund to the customer wallet for a paid, cancelled booking."""
    permission_classes = [IsAdminUser]

    def post(self, request):
        booking_id = request.data.get("booking_id")
        amount = parse_amount(request.data.get("amount"))
        reason = request.data.get("reason", "Refund for cancelled booking")
        if not isinstance(reason, str) or not reason.strip() or len(reason) > 255:
            return Response({"detail": "Provide a refund reason within 255 characters."}, status=400)

        if not booking_id or amount is None:
            return Response(
                {"detail": "booking_id and a valid amount are required."},
                status=status.HTTP_400_BAD_REQUEST,
            )
        if not amount.is_finite() or not 0 < amount <= Decimal("9999999999.99") or amount.quantize(Decimal("0.01")) != amount:
            return Response(
                {"detail": "Refund amount must be positive and have at most two decimal places."},
                status=status.HTTP_400_BAD_REQUEST,
            )

        from apps.bookings.models import Booking, OrderItem
        from apps.payments.models import Payment

        with transaction.atomic():
            try:
                booking = Booking.objects.select_for_update().get(pk=booking_id)
            except Booking.DoesNotExist:
                return Response({"detail": "Booking not found."}, status=status.HTTP_404_NOT_FOUND)

            if booking.status != Booking.Status.CANCELLED:
                return Response(
                    {"detail": "Only cancelled bookings can be refunded."},
                    status=status.HTTP_400_BAD_REQUEST,
                )

            # Order payments already have a refund ledger and original-source split.
            # A second direct wallet credit would bypass that ledger and any retained fee.
            if OrderItem.objects.filter(booking=booking).exists():
                return Response(
                    {"detail": "Use the payment refund action for order bookings to preserve the original payment split."},
                    status=status.HTTP_409_CONFLICT,
                )
            paid_booking_payment = Payment.objects.select_for_update().filter(
                booking=booking, customer=booking.customer, status=Payment.Status.PAID,
            ).first()
            if paid_booking_payment and paid_booking_payment.refunds.exists():
                return Response(
                    {"detail": "Refunds are already tracked on this payment. Continue from its refund record."},
                    status=status.HTTP_409_CONFLICT,
                )
            collected_for_booking = Decimal("0.00")
            if paid_booking_payment:
                collected_for_booking = min(
                    Decimal(str(booking.total_amount)),
                    paid_booking_payment.amount + paid_booking_payment.wallet_amount,
                )

            if collected_for_booking <= 0:
                return Response(
                    {"detail": "No collected payment amount is allocated to this booking."},
                    status=status.HTTP_400_BAD_REQUEST,
                )

            already_refunded = WalletTransaction.objects.filter(
                wallet__user=booking.customer,
                type=WalletTransaction.Type.REFUND,
                reference_id=str(booking.id),
                status=WalletTransaction.Status.COMPLETED,
            ).aggregate(total=Sum("amount"))["total"] or Decimal("0.00")
            refundable = max(collected_for_booking - already_refunded, Decimal("0.00"))
            if amount > refundable:
                return Response(
                    {"detail": f"Refund exceeds the remaining refundable amount of ₹{refundable}."},
                    status=status.HTTP_400_BAD_REQUEST,
                )

            wallet, _ = Wallet.objects.get_or_create(user=booking.customer)
            wallet = Wallet.objects.select_for_update().get(pk=wallet.pk)
            if wallet.balance + amount > Decimal("9999999999.99"):
                return Response({"detail": "This refund would exceed the wallet limit."}, status=409)
            transaction_obj = WalletTransaction.objects.create(
                wallet=wallet,
                type=WalletTransaction.Type.REFUND,
                amount=amount,
                description=reason,
                status=WalletTransaction.Status.COMPLETED,
                reference_id=str(booking.id),
            )
            wallet.balance += amount
            wallet.save(update_fields=["balance", "updated_at"])
            _audit_wallet_post(request.user, transaction_obj, wallet.balance - amount, wallet.balance)

        serializer = WalletTransactionSerializer(transaction_obj)
        return Response(serializer.data, status=status.HTTP_201_CREATED)


class WalletCreditView(APIView):
    """Internal endpoint used by worker earnings / incentives services. Admin-only access."""
    permission_classes = [IsAdminUser]

    def post(self, request):
        user_id = request.data.get("user_id")
        amount = parse_amount(request.data.get("amount"))
        description = request.data.get("description")
        ref = request.data.get("reference_id")
        if not isinstance(ref, str) or not ref.strip() or len(ref.strip()) > 93:
            return Response({"detail": "Provide a unique credit reference within 93 characters."}, status=400)
        if not isinstance(description, str) or not description.strip() or len(description.strip()) > 255:
            return Response({"detail": "Provide a credit reason within 255 characters."}, status=400)
        description = description.strip()
        # Isolate manual credits from top-up order references.
        reference_id = f"manual:{ref.strip()}"

        if not user_id or amount is None:
            return Response(
                {"detail": "user_id and a valid amount are required."},
                status=status.HTTP_400_BAD_REQUEST,
            )
        if (not amount.is_finite() or not 0 < amount <= Decimal("9999999999.99")
                or amount.quantize(Decimal("0.01")) != amount):
            return Response(
                {"detail": "Enter a positive credit with up to two decimal places."},
                status=status.HTTP_400_BAD_REQUEST,
            )

        from django.contrib.auth import get_user_model
        User = get_user_model()
        try:
            user = User.objects.get(pk=user_id)
        except (User.DoesNotExist, ValueError, TypeError):
            return Response(
                {"detail": "User not found."},
                status=status.HTTP_404_NOT_FOUND,
            )

        with transaction.atomic():
            wallet, _ = Wallet.objects.get_or_create(user=user)
            wallet = Wallet.objects.select_for_update().get(pk=wallet.pk)
            existing = wallet.transactions.filter(
                reference_id__in=[reference_id, ref.strip()], type=WalletTransaction.Type.CREDIT,
            ).first()
            if existing:
                if (existing.status == WalletTransaction.Status.COMPLETED
                        and not existing.razorpay_payment_id and existing.amount == amount
                        and existing.description == description):
                    return Response(WalletTransactionSerializer(existing).data, status=200)
                return Response({"detail": "This reference is already used for a different credit."}, status=409)
            if wallet.balance + amount > Decimal("9999999999.99"):
                return Response({"detail": "This credit would exceed the wallet limit."}, status=409)
            transaction_obj = WalletTransaction.objects.create(
                wallet=wallet,
                type=WalletTransaction.Type.CREDIT,
                amount=amount,
                description=description,
                status=WalletTransaction.Status.COMPLETED,
                reference_id=reference_id,
            )
            wallet.balance += amount
            wallet.save(update_fields=["balance", "updated_at"])
            _audit_wallet_post(request.user, transaction_obj, wallet.balance - amount, wallet.balance)
        serializer = WalletTransactionSerializer(transaction_obj)
        return Response(serializer.data, status=status.HTTP_201_CREATED)
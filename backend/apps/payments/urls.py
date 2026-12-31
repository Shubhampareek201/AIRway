from django.urls import path
from .views import CreateOrderView, CreateExtraWorkPaymentView
from .verify_view import VerifyPaymentView, PaymentWebhookView
from .cash_receipts import CustomerCashReceiptView
from .recovery import CheckPaymentView
from .refund_tracking import ConfirmRefundReceipt

urlpatterns = [
    path("refunds/<int:refund_id>/received/", ConfirmRefundReceipt.as_view(), name="refund-received"),
    path("<int:payment_id>/check/", CheckPaymentView.as_view(), name="payment-check"),
    path("orders/<int:order_id>/cash/<uuid:receipt_id>/", CustomerCashReceiptView.as_view(), name="cash-receipt"),
    path("create-order/", CreateOrderView.as_view(), name="create-order"),
    path("extra-work/<int:extra_work_id>/create-order/", CreateExtraWorkPaymentView.as_view(), name="extra-work-create-order"),
    path("verify/", VerifyPaymentView.as_view(), name="payment-verify"),
    path("webhook/", PaymentWebhookView.as_view(), name="payment-webhook"),
]
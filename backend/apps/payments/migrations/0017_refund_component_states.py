from django.db import migrations, models
from django.utils import timezone


def backfill_refund_components(apps, schema_editor):
    PaymentRefund = apps.get_model("payments", "PaymentRefund")
    WalletTransaction = apps.get_model("wallet", "WalletTransaction")
    db = schema_editor.connection.alias
    for refund in PaymentRefund.objects.using(db).all().iterator():
        if refund.wallet_amount <= 0:
            wallet_status = "not_applicable"
        else:
            credited = WalletTransaction.objects.using(db).filter(
                reference_id=f"payment-refund:{refund.pk}:wallet",
                type="refund",
                status="completed",
            ).exists()
            wallet_status = "credited" if credited else "pending"

        if refund.gateway_amount <= 0:
            gateway_status = "not_applicable"
        elif refund.status == "processed":
            gateway_status = "processed"
        elif refund.status == "failed":
            gateway_status = "failed"
        elif refund.gateway_refund_id:
            gateway_status = "submitted"
        elif refund.status == "processing":
            gateway_status = "uncertain"
        else:
            gateway_status = "pending"

        PaymentRefund.objects.using(db).filter(pk=refund.pk).update(
            wallet_component_status=wallet_status,
            gateway_component_status=gateway_status,
            wallet_credited_at=(
                refund.updated_at if wallet_status == "credited" else None
            ),
            gateway_processed_at=(
                refund.processed_at if gateway_status == "processed" else None
            ),
        )


class Migration(migrations.Migration):
    dependencies = [
        ("payments", "0016_refund_finance_review_queue"),
        ("wallet", "0001_initial"),
    ]

    operations = [
        migrations.AddField(
            model_name="paymentrefund",
            name="wallet_component_status",
            field=models.CharField(
                choices=[
                    ("not_applicable", "Not applicable"),
                    ("pending", "Pending"),
                    ("credited", "Credited to wallet"),
                    ("submitted", "Submitted to gateway"),
                    ("processed", "Processed by gateway"),
                    ("failed", "Failed"),
                    ("uncertain", "Outcome uncertain"),
                ],
                db_index=True,
                default="not_applicable",
                max_length=16,
            ),
        ),
        migrations.AddField(
            model_name="paymentrefund",
            name="gateway_component_status",
            field=models.CharField(
                choices=[
                    ("not_applicable", "Not applicable"),
                    ("pending", "Pending"),
                    ("credited", "Credited to wallet"),
                    ("submitted", "Submitted to gateway"),
                    ("processed", "Processed by gateway"),
                    ("failed", "Failed"),
                    ("uncertain", "Outcome uncertain"),
                ],
                db_index=True,
                default="not_applicable",
                max_length=16,
            ),
        ),
        migrations.AddField(
            model_name="paymentrefund",
            name="wallet_credited_at",
            field=models.DateTimeField(blank=True, null=True),
        ),
        migrations.AddField(
            model_name="paymentrefund",
            name="gateway_processed_at",
            field=models.DateTimeField(blank=True, null=True),
        ),
        migrations.RunPython(backfill_refund_components, migrations.RunPython.noop),
    ]

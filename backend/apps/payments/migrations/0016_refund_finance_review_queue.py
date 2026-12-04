import django.db.models.deletion
from django.conf import settings
from django.db import migrations, models


class Migration(migrations.Migration):
    dependencies = [
        ("payments", "0015_alter_historicalpayment_gateway_fee_amount_and_more"),
        ("finance", "0005_cod_cash_remittance_records"),
        migrations.swappable_dependency(settings.AUTH_USER_MODEL),
    ]

    operations = [
        migrations.CreateModel(
            name="RefundFinanceReview",
            fields=[
                ("id", models.BigAutoField(auto_created=True, primary_key=True, serialize=False, verbose_name="ID")),
                ("created_at", models.DateTimeField(auto_now_add=True)),
                ("updated_at", models.DateTimeField(auto_now=True)),
                ("status", models.CharField(
                    choices=[("open", "Open"), ("in_review", "In review"), ("resolved", "Resolved")],
                    db_index=True, default="open", max_length=16,
                )),
                ("reason", models.CharField(max_length=500)),
                ("context_snapshot", models.JSONField(blank=True, default=dict)),
                ("review_note", models.TextField(blank=True)),
                ("resolved_at", models.DateTimeField(blank=True, null=True)),
                ("refund", models.OneToOneField(
                    on_delete=django.db.models.deletion.PROTECT,
                    related_name="finance_review", to="payments.paymentrefund",
                )),
                ("resolution_journal", models.ForeignKey(
                    blank=True, null=True, on_delete=django.db.models.deletion.PROTECT,
                    related_name="refund_finance_reviews", to="finance.financejournal",
                )),
                ("reviewed_by", models.ForeignKey(
                    blank=True, null=True, on_delete=django.db.models.deletion.PROTECT,
                    related_name="reviewed_refund_finance_cases", to=settings.AUTH_USER_MODEL,
                )),
            ],
            options={"ordering": ["status", "-created_at"]},
        ),
        migrations.AddConstraint(
            model_name="refundfinancereview",
            constraint=models.CheckConstraint(
                condition=(
                    models.Q(("status", "resolved"), ("resolution_journal__isnull", False), ("resolved_at__isnull", False))
                    | models.Q(("status__in", ("open", "in_review")), ("resolution_journal__isnull", True), ("resolved_at__isnull", True))
                ),
                name="refund_finance_review_resolution_consistent",
            ),
        ),
    ]

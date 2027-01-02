from django.conf import settings
from django.db import migrations, models
import django.db.models.deletion
import uuid


class Migration(migrations.Migration):
    dependencies = [("workers", "0030_worker_protection"), migrations.swappable_dependency(settings.AUTH_USER_MODEL)]
    operations = [
        migrations.AddConstraint(model_name="workerpayoutbank", constraint=models.UniqueConstraint(
            fields=("reference",), condition=models.Q(provider="razorpayx"), name="unique_live_bank_beneficiary")),
        migrations.AddField(model_name="workerbankreview", name="provider_fund_account",
                            field=models.CharField(blank=True, max_length=100, help_text="Optional saved RazorpayX fund account ID; reference must be the validation ID.")),
        migrations.AddField(model_name="workerbankreview", name="provider_account_fingerprint",
                            field=models.CharField(blank=True, editable=False, max_length=64)),
        migrations.CreateModel(
            name="LivePayoutAttempt",
            fields=[
                ("id", models.BigAutoField(auto_created=True, primary_key=True, serialize=False, verbose_name="ID")),
                ("created_at", models.DateTimeField(auto_now_add=True)),
                ("updated_at", models.DateTimeField(auto_now=True)),
                ("kind", models.CharField(choices=[("earnings", "Job earnings"), ("reward", "Reward"), ("weekly", "Weekly batch")], max_length=12)),
                ("target_id", models.PositiveBigIntegerField()),
                ("amount", models.DecimalField(decimal_places=2, max_digits=12)),
                ("bank_version", models.UUIDField()),
                ("fund_account", models.CharField(max_length=100)),
                ("source_fingerprint", models.CharField(max_length=64)),
                ("reference", models.UUIDField(default=uuid.uuid4, editable=False, unique=True)),
                ("provider_id", models.CharField(blank=True, max_length=100, null=True, unique=True)),
                ("provider_status", models.CharField(blank=True, max_length=32)),
                ("utr", models.CharField(blank=True, max_length=100)),
                ("state", models.CharField(choices=[("draft", "Awaiting independent approval"), ("approved", "Approved to submit"), ("sending", "Submitting"), ("pending", "Provider processing"), ("review", "Finance reconciliation"), ("paid", "Ledger settled"), ("cancelled", "Cancelled before submission")], db_index=True, default="draft", max_length=12)),
                ("last_error", models.CharField(blank=True, max_length=255)),
                ("worker", models.ForeignKey(on_delete=django.db.models.deletion.PROTECT, to="workers.workerprofile")),
                ("submitted_by", models.ForeignKey(on_delete=django.db.models.deletion.PROTECT, related_name="submitted_live_payouts", to=settings.AUTH_USER_MODEL)),
                ("approved_by", models.ForeignKey(blank=True, null=True, on_delete=django.db.models.deletion.PROTECT, related_name="approved_live_payouts", to=settings.AUTH_USER_MODEL)),
            ],
            options={"constraints": [
                models.UniqueConstraint(fields=("kind", "target_id"), name="one_live_payout_per_target"),
                models.CheckConstraint(condition=models.Q(amount__gt=0), name="positive_live_payout_amount"),
            ]},
        ),
    ]

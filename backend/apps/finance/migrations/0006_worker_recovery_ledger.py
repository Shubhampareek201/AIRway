from django.db import migrations, models
import django.db.models.deletion
from django.conf import settings
from django.db.models import Q
import django.utils.timezone


def add_worker_recovery_account(apps, schema_editor):
    Account = apps.get_model("finance", "FinanceAccount")
    Account.objects.get_or_create(
        code="1040",
        defaults={
            "name": "Worker Refund Recovery Receivable",
            "account_type": "asset",
            "normal_balance": "debit",
        },
    )


class Migration(migrations.Migration):
    dependencies = [
        ("finance", "0005_cod_cash_remittance_records"),
        ("payments", "0017_refund_component_states"),
        ("workers", "0023_one_pending_worker_withdrawal"),
        migrations.swappable_dependency(settings.AUTH_USER_MODEL),
    ]

    operations = [
        migrations.CreateModel(
            name="WorkerRecoveryCase",
            fields=[
                ("id", models.BigAutoField(auto_created=True, primary_key=True, serialize=False, verbose_name="ID")),
                ("created_at", models.DateTimeField(auto_now_add=True)),
                ("updated_at", models.DateTimeField(auto_now=True)),
                ("note", models.TextField()),
                ("total_amount", models.DecimalField(decimal_places=2, max_digits=12)),
                ("created_by", models.ForeignKey(on_delete=django.db.models.deletion.PROTECT, related_name="created_worker_recovery_cases", to=settings.AUTH_USER_MODEL)),
                ("created_journal", models.OneToOneField(on_delete=django.db.models.deletion.PROTECT, related_name="worker_recovery_case", to="finance.financejournal")),
                ("refund_review", models.OneToOneField(on_delete=django.db.models.deletion.PROTECT, related_name="worker_recovery_case", to="payments.refundfinancereview")),
                ("worker", models.ForeignKey(on_delete=django.db.models.deletion.PROTECT, related_name="recovery_cases", to="workers.workerprofile")),
            ],
            options={"ordering": ["-created_at", "-pk"]},
        ),
        migrations.CreateModel(
            name="WorkerRecoveryItem",
            fields=[
                ("id", models.BigAutoField(auto_created=True, primary_key=True, serialize=False, verbose_name="ID")),
                ("created_at", models.DateTimeField(auto_now_add=True)),
                ("updated_at", models.DateTimeField(auto_now=True)),
                ("amount", models.DecimalField(decimal_places=2, max_digits=12)),
                ("earning", models.ForeignKey(on_delete=django.db.models.deletion.PROTECT, related_name="recovery_items", to="workers.workerearning")),
                ("journal", models.OneToOneField(on_delete=django.db.models.deletion.PROTECT, related_name="worker_recovery_item", to="finance.financejournal")),
                ("recovery_case", models.ForeignKey(on_delete=django.db.models.deletion.PROTECT, related_name="items", to="finance.workerrecoverycase")),
            ],
            options={"ordering": ["pk"]},
        ),
        migrations.CreateModel(
            name="WorkerRecoveryOffset",
            fields=[
                ("id", models.BigAutoField(auto_created=True, primary_key=True, serialize=False, verbose_name="ID")),
                ("created_at", models.DateTimeField(auto_now_add=True)),
                ("updated_at", models.DateTimeField(auto_now=True)),
                ("amount", models.DecimalField(decimal_places=2, max_digits=12)),
                ("earning", models.ForeignKey(on_delete=django.db.models.deletion.PROTECT, related_name="recovery_offsets", to="workers.workerearning")),
                ("journal", models.OneToOneField(on_delete=django.db.models.deletion.PROTECT, related_name="worker_recovery_offset", to="finance.financejournal")),
                ("recovery_item", models.ForeignKey(on_delete=django.db.models.deletion.PROTECT, related_name="offsets", to="finance.workerrecoveryitem")),
            ],
            options={"ordering": ["created_at", "pk"]},
        ),
        migrations.CreateModel(
            name="WorkerRecoveryRemittance",
            fields=[
                ("id", models.BigAutoField(auto_created=True, primary_key=True, serialize=False, verbose_name="ID")),
                ("created_at", models.DateTimeField(auto_now_add=True)),
                ("updated_at", models.DateTimeField(auto_now=True)),
                ("amount", models.DecimalField(decimal_places=2, max_digits=12)),
                ("reference", models.CharField(max_length=120, unique=True)),
                ("received_at", models.DateTimeField(default=django.utils.timezone.now)),
                ("note", models.TextField(blank=True)),
                ("recorded_by", models.ForeignKey(on_delete=django.db.models.deletion.PROTECT, related_name="recorded_worker_recovery_remittances", to=settings.AUTH_USER_MODEL)),
                ("journal", models.OneToOneField(on_delete=django.db.models.deletion.PROTECT, related_name="worker_recovery_remittance", to="finance.financejournal")),
                ("recovery_item", models.ForeignKey(on_delete=django.db.models.deletion.PROTECT, related_name="remittances", to="finance.workerrecoveryitem")),
            ],
            options={"ordering": ["-received_at", "-pk"]},
        ),
        migrations.AddConstraint(model_name="workerrecoverycase", constraint=models.CheckConstraint(condition=Q(total_amount__gt=0), name="worker_recovery_case_positive")),
        migrations.AddConstraint(model_name="workerrecoveryitem", constraint=models.UniqueConstraint(fields=("recovery_case", "earning"), name="unique_recovery_case_earning")),
        migrations.AddConstraint(model_name="workerrecoveryitem", constraint=models.CheckConstraint(condition=Q(amount__gt=0), name="worker_recovery_item_positive")),
        migrations.AddConstraint(model_name="workerrecoveryoffset", constraint=models.UniqueConstraint(fields=("recovery_item", "earning"), name="unique_recovery_offset_pair")),
        migrations.AddConstraint(model_name="workerrecoveryoffset", constraint=models.CheckConstraint(condition=Q(amount__gt=0), name="worker_recovery_offset_positive")),
        migrations.AddConstraint(model_name="workerrecoveryremittance", constraint=models.CheckConstraint(condition=Q(amount__gt=0), name="worker_recovery_remittance_positive")),
        migrations.RunPython(add_worker_recovery_account, migrations.RunPython.noop),
    ]

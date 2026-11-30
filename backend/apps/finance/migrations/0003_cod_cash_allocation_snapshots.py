# Generated for persistent, auditable COD cash allocation snapshots.
import django.db.models.deletion
from django.db import migrations, models


class Migration(migrations.Migration):
    dependencies = [
        ("finance", "0002_worker_payout_subsidy_account"),
        ("payments", "0015_alter_historicalpayment_gateway_fee_amount_and_more"),
        ("workers", "0023_one_pending_worker_withdrawal"),
    ]

    operations = [
        migrations.CreateModel(
            name="CODCashAllocation",
            fields=[
                ("id", models.BigAutoField(auto_created=True, primary_key=True, serialize=False, verbose_name="ID")),
                ("created_at", models.DateTimeField(auto_now_add=True)),
                ("updated_at", models.DateTimeField(auto_now=True)),
                ("cash_collected", models.DecimalField(decimal_places=2, max_digits=12)),
                ("worker_cash_retained", models.DecimalField(decimal_places=2, max_digits=12)),
                ("airway_remittance_due", models.DecimalField(decimal_places=2, max_digits=12)),
                ("additional_worker_payout_due", models.DecimalField(decimal_places=2, max_digits=12)),
                ("status", models.CharField(choices=[("pending", "Pending reconciliation"), ("partially_remitted", "Partially remitted"), ("remitted", "Remitted to AIRway"), ("reconciled", "Fully reconciled")], db_index=True, default="pending", max_length=20)),
                ("cash_received_at", models.DateTimeField()),
                ("payment", models.OneToOneField(on_delete=django.db.models.deletion.PROTECT, related_name="cod_cash_allocation", to="payments.payment")),
                ("worker", models.ForeignKey(on_delete=django.db.models.deletion.PROTECT, related_name="cod_cash_allocations", to="workers.workerprofile")),
            ],
            options={"ordering": ["-cash_received_at", "-pk"]},
        ),
        migrations.CreateModel(
            name="CODCashAllocationItem",
            fields=[
                ("id", models.BigAutoField(auto_created=True, primary_key=True, serialize=False, verbose_name="ID")),
                ("created_at", models.DateTimeField(auto_now_add=True)),
                ("updated_at", models.DateTimeField(auto_now=True)),
                ("worker_payout", models.DecimalField(decimal_places=2, max_digits=12)),
                ("worker_cash_retained", models.DecimalField(decimal_places=2, max_digits=12)),
                ("additional_worker_payout_due", models.DecimalField(decimal_places=2, max_digits=12)),
                ("allocation", models.ForeignKey(on_delete=django.db.models.deletion.PROTECT, related_name="items", to="finance.codcashallocation")),
                ("earning", models.ForeignKey(on_delete=django.db.models.deletion.PROTECT, related_name="cod_allocations", to="workers.workerearning")),
            ],
            options={"ordering": ["earning_id", "pk"]},
        ),
        migrations.AddConstraint(
            model_name="codcashallocation",
            constraint=models.CheckConstraint(condition=models.Q(("cash_collected__gt", 0)), name="cod_alloc_cash_positive"),
        ),
        migrations.AddConstraint(
            model_name="codcashallocation",
            constraint=models.CheckConstraint(condition=models.Q(("worker_cash_retained__gte", 0), ("airway_remittance_due__gte", 0), ("additional_worker_payout_due__gte", 0)), name="cod_alloc_amounts_nonnegative"),
        ),
        migrations.AddConstraint(
            model_name="codcashallocation",
            constraint=models.CheckConstraint(condition=models.Q(("cash_collected", models.F("worker_cash_retained") + models.F("airway_remittance_due"))), name="cod_alloc_cash_balances"),
        ),
        migrations.AddConstraint(
            model_name="codcashallocationitem",
            constraint=models.UniqueConstraint(fields=("allocation", "earning"), name="unique_cod_allocation_earning"),
        ),
        migrations.AddConstraint(
            model_name="codcashallocationitem",
            constraint=models.CheckConstraint(condition=models.Q(("worker_payout__gte", 0)), name="cod_item_payout_nonnegative"),
        ),
        migrations.AddConstraint(
            model_name="codcashallocationitem",
            constraint=models.CheckConstraint(condition=models.Q(("worker_cash_retained__gte", 0), ("additional_worker_payout_due__gte", 0)), name="cod_item_split_nonnegative"),
        ),
        migrations.AddConstraint(
            model_name="codcashallocationitem",
            constraint=models.CheckConstraint(condition=models.Q(("worker_payout", models.F("worker_cash_retained") + models.F("additional_worker_payout_due"))), name="cod_item_payout_balances"),
        ),
    ]

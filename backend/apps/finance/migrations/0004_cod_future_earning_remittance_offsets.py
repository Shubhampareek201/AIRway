# Generated manually for the COD future-earning remittance offset ledger.
from django.db import migrations, models
import django.db.models.deletion
from decimal import Decimal


class Migration(migrations.Migration):
    dependencies = [
        ("finance", "0003_cod_cash_allocation_snapshots"),
        ("workers", "0023_one_pending_worker_withdrawal"),
    ]

    operations = [
        migrations.CreateModel(
            name="CODCashRemittanceOffset",
            fields=[
                ("id", models.BigAutoField(auto_created=True, primary_key=True, serialize=False, verbose_name="ID")),
                ("created_at", models.DateTimeField(auto_now_add=True)),
                ("updated_at", models.DateTimeField(auto_now=True)),
                ("amount", models.DecimalField(decimal_places=2, max_digits=12)),
                ("allocation", models.ForeignKey(on_delete=django.db.models.deletion.PROTECT, related_name="remittance_offsets", to="finance.codcashallocation")),
                ("earning", models.ForeignKey(on_delete=django.db.models.deletion.PROTECT, related_name="cod_remittance_offsets", to="workers.workerearning")),
                ("journal", models.OneToOneField(on_delete=django.db.models.deletion.PROTECT, related_name="cod_cash_remittance_offset", to="finance.financejournal")),
            ],
            options={"ordering": ["created_at", "pk"]},
        ),
        migrations.AddConstraint(
            model_name="codcashremittanceoffset",
            constraint=models.UniqueConstraint(fields=("allocation", "earning"), name="unique_cod_remittance_offset_pair"),
        ),
        migrations.AddConstraint(
            model_name="codcashremittanceoffset",
            constraint=models.CheckConstraint(condition=models.Q(("amount__gt", 0)), name="cod_remittance_offset_positive"),
        ),
    ]

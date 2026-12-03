from django.conf import settings
import django.db.models.deletion
from django.db import migrations, models
import django.utils.timezone


class Migration(migrations.Migration):
    dependencies = [
        ("finance", "0004_cod_future_earning_remittance_offsets"),
        migrations.swappable_dependency(settings.AUTH_USER_MODEL),
    ]

    operations = [
        migrations.AlterField(
            model_name="codcashallocation",
            name="status",
            field=models.CharField(
                choices=[
                    ("pending", "Pending reconciliation"),
                    ("partially_remitted", "Partially settled"),
                    ("remitted", "Remitted to AIRway"),
                    ("reconciled", "Fully reconciled"),
                ],
                db_index=True,
                default="pending",
                max_length=20,
            ),
        ),
        migrations.CreateModel(
            name="CODCashRemittance",
            fields=[
                ("id", models.BigAutoField(auto_created=True, primary_key=True, serialize=False, verbose_name="ID")),
                ("created_at", models.DateTimeField(auto_now_add=True)),
                ("updated_at", models.DateTimeField(auto_now=True)),
                ("amount", models.DecimalField(decimal_places=2, max_digits=12)),
                ("reference", models.CharField(max_length=120, unique=True)),
                ("received_at", models.DateTimeField(default=django.utils.timezone.now)),
                ("note", models.TextField(blank=True)),
                ("allocation", models.ForeignKey(on_delete=django.db.models.deletion.PROTECT, related_name="remittances", to="finance.codcashallocation")),
                ("recorded_by", models.ForeignKey(on_delete=django.db.models.deletion.PROTECT, related_name="recorded_cod_cash_remittances", to=settings.AUTH_USER_MODEL)),
                ("journal", models.OneToOneField(on_delete=django.db.models.deletion.PROTECT, related_name="cod_cash_remittance", to="finance.financejournal")),
            ],
            options={"ordering": ["-received_at", "-pk"]},
        ),
        migrations.AddConstraint(
            model_name="codcashremittance",
            constraint=models.CheckConstraint(condition=models.Q(("amount__gt", 0)), name="cod_cash_remittance_positive"),
        ),
    ]

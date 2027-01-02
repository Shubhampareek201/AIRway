import django.db.models.deletion
from django.conf import settings
from django.db import migrations, models


class Migration(migrations.Migration):
    dependencies = [
        ("workers", "0027_split_earnings_withdrawals"),
        migrations.swappable_dependency(settings.AUTH_USER_MODEL),
    ]

    operations = [
        migrations.CreateModel(
            name="WorkerBankReview",
            fields=[
                ("id", models.BigAutoField(auto_created=True, primary_key=True, serialize=False, verbose_name="ID")),
                ("created_at", models.DateTimeField(auto_now_add=True)),
                ("updated_at", models.DateTimeField(auto_now=True)),
                ("reference", models.CharField(help_text="Unique external beneficiary verification reference; never an account number.", max_length=100, unique=True)),
                ("holder_name", models.CharField(max_length=100)),
                ("bank_name", models.CharField(max_length=80)),
                ("ifsc", models.CharField(max_length=11)),
                ("last4", models.CharField(max_length=4)),
                ("evidence_note", models.TextField(help_text="External verification source and consent/ownership evidence, without full account numbers or credentials.")),
                ("reviewed_at", models.DateTimeField(blank=True, null=True)),
                ("previous_version", models.UUIDField(blank=True, editable=False, null=True)),
                ("bank_version", models.UUIDField(blank=True, editable=False, null=True)),
                ("state", models.CharField(choices=[("pending", "Awaiting independent review"), ("approved", "Approved"), ("rejected", "Rejected")], default="pending", max_length=12)),
                ("worker", models.ForeignKey(on_delete=django.db.models.deletion.PROTECT, related_name="bank_reviews", to="workers.workerprofile")),
                ("submitted_by", models.ForeignKey(on_delete=django.db.models.deletion.PROTECT, related_name="submitted_bank_reviews", to=settings.AUTH_USER_MODEL)),
                ("reviewed_by", models.ForeignKey(blank=True, null=True, on_delete=django.db.models.deletion.PROTECT, related_name="decided_bank_reviews", to=settings.AUTH_USER_MODEL)),
            ],
            options={"constraints": [models.UniqueConstraint(condition=models.Q(("state", "pending")), fields=("worker",), name="one_pending_bank_review")]},
        ),
    ]

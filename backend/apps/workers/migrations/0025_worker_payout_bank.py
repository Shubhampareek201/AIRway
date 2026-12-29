import uuid

from django.db import migrations, models


class Migration(migrations.Migration):
    dependencies = [("workers", "0024_recovery_settled_earning_status")]

    operations = [
        migrations.CreateModel(
            name="WorkerPayoutBank",
            fields=[
                ("id", models.BigAutoField(auto_created=True, primary_key=True, serialize=False, verbose_name="ID")),
                ("version", models.UUIDField(default=uuid.uuid4, editable=False)),
                ("provider", models.CharField(max_length=24)),
                ("reference", models.CharField(max_length=100)),
                ("holder_name", models.CharField(max_length=100)),
                ("bank_name", models.CharField(max_length=80)),
                ("ifsc", models.CharField(max_length=11)),
                ("last4", models.CharField(max_length=4)),
                ("confirmed_at", models.DateTimeField(auto_now=True)),
                ("worker", models.OneToOneField(on_delete=models.CASCADE, related_name="payout_bank", to="workers.workerprofile")),
            ],
        ),
        migrations.AlterField(
            model_name="workerwithdrawalrequest", name="payout_destination",
            field=models.CharField(blank=True, max_length=255, help_text="Destination at request time. Legacy requests may show a UPI ID."),
        ),
        migrations.AlterField(
            model_name="workerrewardwithdrawal", name="payout_upi_id",
            field=models.CharField(blank=True, max_length=100),
        ),
        migrations.AddField(
            model_name="workerrewardwithdrawal", name="payout_destination",
            field=models.CharField(blank=True, max_length=255),
        ),
    ]

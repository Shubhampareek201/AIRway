from django.db import migrations, models


class Migration(migrations.Migration):
    dependencies = [
        ("workers", "0023_one_pending_worker_withdrawal"),
    ]

    operations = [
        migrations.AlterField(
            model_name="workerearning",
            name="status",
            field=models.CharField(
                choices=[
                    ("pending", "Pending settlement"),
                    ("on_hold", "On hold"),
                    ("available", "Available for payout"),
                    ("reserved", "Reserved for withdrawal"),
                    ("paid", "Paid"),
                    ("recovered", "Settled through recovery offset"),
                ],
                db_index=True,
                default="pending",
                max_length=12,
            ),
        ),
    ]

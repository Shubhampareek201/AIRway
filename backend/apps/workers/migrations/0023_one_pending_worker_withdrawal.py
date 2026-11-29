from django.db import migrations, models


class Migration(migrations.Migration):
    dependencies = [
        ("workers", "0022_worker_withdrawal_request_items"),
    ]

    operations = [
        migrations.AddConstraint(
            model_name="workerwithdrawalrequest",
            constraint=models.UniqueConstraint(
                condition=models.Q(("status", "pending")),
                fields=("worker",),
                name="one_pending_worker_withdrawal",
            ),
        ),
    ]

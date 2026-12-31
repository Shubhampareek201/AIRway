from django.db import migrations, models


class Migration(migrations.Migration):
    dependencies = [("payments", "0018_payment_webhook_event_inbox")]

    operations = [
        migrations.AddField(
            model_name="paymentrefund",
            name="gateway_submitted_at",
            field=models.DateTimeField(null=True, blank=True, editable=False),
        ),
        migrations.AddField(
            model_name="paymentrefund",
            name="customer_received_at",
            field=models.DateTimeField(null=True, blank=True, editable=False),
        ),
    ]

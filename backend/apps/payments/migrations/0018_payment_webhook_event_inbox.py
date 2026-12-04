from django.db import migrations, models


class Migration(migrations.Migration):
    dependencies = [
        ("payments", "0017_refund_component_states"),
    ]

    operations = [
        migrations.CreateModel(
            name="PaymentWebhookEvent",
            fields=[
                ("id", models.BigAutoField(auto_created=True, primary_key=True, serialize=False, verbose_name="ID")),
                ("created_at", models.DateTimeField(auto_now_add=True)),
                ("updated_at", models.DateTimeField(auto_now=True)),
                ("event_id", models.CharField(max_length=128, unique=True)),
                ("event_type", models.CharField(db_index=True, max_length=64)),
                ("gateway_payment_id", models.CharField(blank=True, db_index=True, max_length=100)),
                ("gateway_order_id", models.CharField(blank=True, db_index=True, max_length=100)),
                ("gateway_refund_id", models.CharField(blank=True, db_index=True, max_length=100)),
                ("payload", models.JSONField(blank=True, default=dict)),
                ("signature_verified", models.BooleanField(default=False)),
                ("status", models.CharField(
                    choices=[
                        ("received", "Received"),
                        ("processing", "Processing"),
                        ("processed", "Processed"),
                        ("failed", "Failed"),
                        ("ignored", "Ignored"),
                    ],
                    db_index=True,
                    default="received",
                    max_length=16,
                )),
                ("attempt_count", models.PositiveIntegerField(default=0)),
                ("last_attempt_at", models.DateTimeField(blank=True, null=True)),
                ("processed_at", models.DateTimeField(blank=True, null=True)),
                ("last_error", models.TextField(blank=True)),
            ],
            options={
                "ordering": ["-created_at", "-pk"],
                "indexes": [
                    models.Index(fields=["status", "last_attempt_at"], name="payment_webhook_recovery_idx"),
                ],
            },
        ),
    ]

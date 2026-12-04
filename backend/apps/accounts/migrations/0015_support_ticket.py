from django.conf import settings
from django.db import migrations, models


class Migration(migrations.Migration):
    dependencies = [("accounts", "0014_merge_referral_type_and_customer_eligibility")]
    operations = [
        migrations.CreateModel(
            name="SupportTicket",
            fields=[
                ("id", models.BigAutoField(auto_created=True, primary_key=True, serialize=False, verbose_name="ID")),
                ("request_id", models.UUIDField()),
                ("message", models.CharField(max_length=2000)),
                ("response", models.TextField(blank=True)),
                ("status", models.CharField(max_length=12, default="open", choices=[
                    ("open", "Open"), ("in_review", "In review"), ("resolved", "Resolved"),
                ])),
                ("created_at", models.DateTimeField(auto_now_add=True)),
                ("user", models.ForeignKey(on_delete=models.CASCADE, to=settings.AUTH_USER_MODEL)),
            ],
            options={"constraints": [
                models.UniqueConstraint(fields=["user", "request_id"], name="unique_user_support_request"),
            ]},
        ),
    ]

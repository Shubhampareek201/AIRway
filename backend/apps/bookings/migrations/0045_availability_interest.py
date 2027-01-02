import django.db.models.deletion
import django.utils.timezone
from django.conf import settings
from django.db import migrations, models


class Migration(migrations.Migration):
    dependencies = [
        ("bookings", "0044_market_follow_ups"),
        migrations.swappable_dependency(settings.AUTH_USER_MODEL),
    ]

    operations = [
        migrations.CreateModel(
            name="AvailabilityInterest",
            fields=[
                ("id", models.BigAutoField(auto_created=True, primary_key=True, serialize=False, verbose_name="ID")),
                ("created_at", models.DateTimeField(auto_now_add=True)),
                ("updated_at", models.DateTimeField(auto_now=True)),
                ("scheduled_at", models.DateTimeField()),
                ("drop_scheduled_at", models.DateTimeField(blank=True, null=True)),
                ("quantity", models.PositiveIntegerField(default=1)),
                ("required_gender", models.CharField(blank=True, max_length=16)),
                ("signature", models.CharField(max_length=64)),
                ("state", models.CharField(max_length=12, choices=[("waiting", "Waiting"), ("notified", "Notified"), ("cancelled", "Cancelled"), ("expired", "Expired")], default="waiting")),
                ("next_check_at", models.DateTimeField(default=django.utils.timezone.now)),
                ("customer", models.ForeignKey(on_delete=django.db.models.deletion.CASCADE, related_name="availability_interests", to=settings.AUTH_USER_MODEL)),
                ("service", models.ForeignKey(on_delete=django.db.models.deletion.CASCADE, to="catalog.service")),
                ("variant", models.ForeignKey(blank=True, null=True, on_delete=django.db.models.deletion.CASCADE, to="catalog.servicevariant")),
                ("address", models.ForeignKey(on_delete=django.db.models.deletion.CASCADE, to="accounts.address")),
            ],
            options={
                "indexes": [models.Index(fields=["state", "next_check_at"], name="availability_interest_due_idx")],
                "constraints": [models.UniqueConstraint(fields=("customer", "signature"), name="unique_availability_interest")],
            },
        ),
    ]

import django.db.models.deletion
import django.utils.timezone
from django.db import migrations, models


class Migration(migrations.Migration):
    dependencies = [("bookings", "0040_booking_start_otp_exception")]
    operations = [
        migrations.CreateModel(
            name="BookingFollowUp",
            fields=[
                ("id", models.BigAutoField(auto_created=True, primary_key=True, serialize=False, verbose_name="ID")),
                ("kind", models.CharField(choices=[("dispatch", "Professional needed"), ("refund", "Cancellation refund")], max_length=16)),
                ("state", models.CharField(choices=[("open", "Open"), ("working", "In progress"), ("review", "Review required"), ("done", "Closed")], default="open", max_length=16)),
                ("reason", models.CharField(max_length=40)),
                ("customer_requested_at", models.DateTimeField(blank=True, null=True)),
                ("attempts", models.PositiveIntegerField(default=0)),
                ("next_attempt_at", models.DateTimeField(default=django.utils.timezone.now)),
                ("note", models.CharField(blank=True, max_length=240)),
                ("created_at", models.DateTimeField(auto_now_add=True)),
                ("updated_at", models.DateTimeField(auto_now=True)),
                ("booking", models.ForeignKey(on_delete=django.db.models.deletion.PROTECT, related_name="follow_ups", to="bookings.booking")),
            ],
            options={
                "ordering": ["state", "created_at"],
                "constraints": [models.UniqueConstraint(fields=("booking", "kind"), name="one_followup_per_booking_kind")],
                "indexes": [models.Index(fields=["kind", "state", "next_attempt_at"], name="booking_followup_due_idx")],
            },
        ),
    ]

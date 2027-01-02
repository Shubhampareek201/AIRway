from django.conf import settings
from django.db import migrations, models
import django.db.models.deletion


class Migration(migrations.Migration):
    dependencies = [
        ("bookings", "0045_availability_interest"),
        ("workers", "0028_worker_bank_review"),
        migrations.swappable_dependency(settings.AUTH_USER_MODEL),
    ]
    operations = [
        migrations.CreateModel(
            name="EmergencyReplacement",
            fields=[
                ("id", models.BigAutoField(auto_created=True, primary_key=True, serialize=False, verbose_name="ID")),
                ("created_at", models.DateTimeField(auto_now_add=True)),
                ("updated_at", models.DateTimeField(auto_now=True)),
                ("original_assignment_id", models.PositiveBigIntegerField(editable=False, unique=True)),
                ("reason", models.CharField(max_length=40)),
                ("state", models.CharField(choices=[("requested", "Requested"), ("review", "Operations review"), ("reopened", "Reopened for matching"), ("declined", "Declined")], db_index=True, default="requested", max_length=12)),
                ("review_note", models.CharField(blank=True, max_length=255)),
                ("assignment_snapshot", models.JSONField(blank=True, default=list, editable=False)),
                ("booking", models.ForeignKey(on_delete=django.db.models.deletion.PROTECT, related_name="emergency_replacements", to="bookings.booking")),
                ("appointment_group", models.ForeignKey(blank=True, null=True, on_delete=django.db.models.deletion.PROTECT, to="bookings.appointmentgroup")),
                ("former_worker", models.ForeignKey(on_delete=django.db.models.deletion.PROTECT, to="workers.workerprofile")),
                ("requested_by", models.ForeignKey(blank=True, null=True, on_delete=django.db.models.deletion.SET_NULL, related_name="requested_emergency_replacements", to=settings.AUTH_USER_MODEL)),
                ("reviewed_by", models.ForeignKey(blank=True, null=True, on_delete=django.db.models.deletion.SET_NULL, related_name="reviewed_emergency_replacements", to=settings.AUTH_USER_MODEL)),
            ],
        ),
        migrations.CreateModel(
            name="ServiceRepeatReminder",
            fields=[
                ("id", models.BigAutoField(auto_created=True, primary_key=True, serialize=False, verbose_name="ID")),
                ("created_at", models.DateTimeField(auto_now_add=True)),
                ("updated_at", models.DateTimeField(auto_now=True)),
                ("due_at", models.DateTimeField(db_index=True)),
                ("state", models.CharField(choices=[("waiting", "Waiting"), ("sent", "Sent"), ("cancelled", "Cancelled")], db_index=True, default="waiting", max_length=12)),
                ("booking", models.OneToOneField(on_delete=django.db.models.deletion.CASCADE, related_name="repeat_reminder", to="bookings.booking")),
            ],
        ),
    ]
